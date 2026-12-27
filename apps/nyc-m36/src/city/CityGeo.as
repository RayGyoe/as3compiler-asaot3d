// CityGeo -- the vertex accumulator behind every merged city mesh.
//
// The kit has no InstancedMesh, and a Stage3D index buffer is 16-bit, so a city
// of 3,384 buildings cannot be one geometry and must not be 3,384 draw calls.
// This class is the answer to both: it appends quads/triangles into flat
// position/normal/uv/index arrays and hands back a LIST of BufferGeometries,
// each kept under the 65,535-vertex limit.
//
// WINDING (the one thing that is easy to get wrong): three.js winds CCW when
// seen from the front, and the kit's culling table (AGALRenderer.cullingFor,
// D119) is built on that. So every triangle here is emitted CCW as seen from the
// SIDE IT SHOULD BE VISIBLE FROM -- a wall quad is CCW from outside the
// footprint, a roof fan is CCW from above. Get it backwards and the building
// disappears while the roof stays, which looks like a "walls are black" bug.
//
// UVs are in TEXTURE PERIODS, not metres: a wall run of 7 m with a facade tile
// that is 7 m wide covers u 0..1. That is what makes windows the same size on a
// 20 m walk-up and a 300 m tower (three.js gets the same result from its
// per-face uv scaling in the facade shader).
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;

    public class CityGeo
    {
        public var chunkVertexCap:int;

        private var _pos:Vector.<Number> = new Vector.<Number>();
        private var _nrm:Vector.<Number> = new Vector.<Number>();
        private var _uv:Vector.<Number> = new Vector.<Number>();
        private var _idx:Vector.<Number> = new Vector.<Number>();
        private var _chunks:Vector.<BufferGeometry> = new Vector.<BufferGeometry>();
        // Running totals across sealed chunks: the arrays are emptied by
        // sealChunk(), so a caller cannot read the count off the live buffers.
        private var _totalVerts:int = 0;
        private var _totalTris:int = 0;

        // Scratch for the ring normalised once per footprint (see ringArea).
        public function CityGeo(vertexCap:int = 60000)
        {
            this.chunkVertexCap = vertexCap;
        }

        public function get vertexCount():int
        {
            return _totalVerts + _pos.length / 3;
        }

        public function get triangleCount():int
        {
            return _totalTris + _idx.length / 3;
        }

        public function get isEmpty():Boolean
        {
            return _pos.length == 0;
        }

        // ---------------------------------------------------------------- walls

        // One wall quad: (ax,az) -> (bx,bz) extruded from baseY to topY, with the
        // outward normal of the footprint edge and a run of `uSpan` texture
        // periods along it.
        // `offset` pushes the quad along its own outward normal. The storefront
        // strip uses it to sit 8 cm proud of the facade it belongs to: coplanar
        // quads would z-fight over hundreds of metres of wall.
        public function addWall(ax:Number, az:Number, bx:Number, bz:Number,
                                baseY:Number, topY:Number, u0:Number, uSpan:Number,
                                vPeriod:Number, offset:Number = 0):void
        {
            if (topY - baseY < 0.05) return;
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 0.05) return;
            // Outward normal for a CCW (x,z) ring: rotate the edge -90 deg about
            // +Y, i.e. (dz, -dx). Verified against addRoofCap's fan winding.
            var nx:Number = dz / len;
            var nz:Number = -dx / len;
            if (offset != 0)
            {
                ax += nx * offset; az += nz * offset;
                bx += nx * offset; bz += nz * offset;
            }
            var u1:Number = u0 + uSpan;
            var v0:Number = baseY / vPeriod;
            var v1:Number = topY / vPeriod;

            this._ensure(4);
            var b:int = this._pos.length / 3;
            // Emitted CCW seen from outside: bottom-a, top-b, bottom-b then
            // bottom-a, top-a, top-b.
            this._push(ax, baseY, az, nx, 0, nz, u0, v0);
            this._push(bx, topY, bz, nx, 0, nz, u1, v1);
            this._push(bx, baseY, bz, nx, 0, nz, u1, v0);
            this._push(ax, topY, az, nx, 0, nz, u0, v1);
            this._idx.push(b, b + 1, b + 2, b, b + 3, b + 1);
        }

        // ---------------------------------------------------------------- roofs

        // Flat cap over a ring, facing +Y (CCW from above). uvScale maps world
        // metres onto texture periods, the same convention as addFlatRing; 0
        // keeps the degenerate (0,0) uv a caller without a roof map expects.
        // Why it exists: the roof tile (CityTextures.roof) is 24 m a period, and
        // with uv 0,0 every cap sampled a single texel of it.
        public function addRoofCap(ring:Array, y:Number, uvScale:Number = 0):void
        {
            var n:int = ring.length / 2;
            if (n < 3) return;
            this._ensure(n);
            var base:int = this._pos.length / 3;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var rx:Number = Number(ring[i * 2]);
                var rz:Number = Number(ring[i * 2 + 1]);
                this._push(rx, y, rz, 0, 1, 0, uvScale > 0 ? rx * uvScale : 0, uvScale > 0 ? rz * uvScale : 0);
            }
            this._fan(ring, base, n);
        }

        // Flat polygon at height y (sidewalk / park / road bed). `uvScale` maps
        // world metres onto texture periods; 0 emits degenerate uvs for
        // untextured materials.
        public function addFlatRing(ring:Array, y:Number, uvScale:Number):void
        {
            var n:int = ring.length / 2;
            if (n < 3) return;
            this._ensure(n);
            var base:int = this._pos.length / 3;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var x:Number = Number(ring[i * 2]);
                var z:Number = Number(ring[i * 2 + 1]);
                this._push(x, y, z, 0, 1, 0, uvScale > 0 ? x * uvScale : 0, uvScale > 0 ? z * uvScale : 0);
            }
            this._fan(ring, base, n);
        }

        // Fan-triangulate a flat polygon lying in the XZ plane. The winding has to
        // be decided from the ring's own orientation, not assumed: `addRect`'s
        // canonical order (x0,z0)->(x1,z0)->(x1,z1)->(x0,z1) has POSITIVE signed
        // area and emits (0,i+1,i), while the fixture's block and park rings come
        // from GeoJSON outer rings, which are CCW in lon/lat and therefore
        // NEGATIVE in this +x-east / +z-south frame. Emitting (0,i+1,i) for those
        // back-faces the whole surface and the backend culls it -- every sidewalk
        // and every park lawn was invisible, and the street read as one grey plane
        // of asphalt (measured: 99,102,104 on the "sidewalk" under a pedestrian
        // against 93,96,98 on the road next to it, i.e. no sidewalk at all).
        private function _fan(ring:Array, base:int, n:int):void
        {
            var area2:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                area2 += Number(ring[i * 2]) * Number(ring[j * 2 + 1])
                       - Number(ring[j * 2]) * Number(ring[i * 2 + 1]);
            }
            if (area2 >= 0)
            {
                for (i = 1; i < n - 1; i++) this._idx.push(base, base + i + 1, base + i);
            }
            else
            {
                for (i = 1; i < n - 1; i++) this._idx.push(base, base + i, base + i + 1);
            }
        }

        // Axis-aligned rectangle at height y, used for road paint and slabs whose
        // outline is a box (no ring needed).
        public function addRect(x0:Number, z0:Number, x1:Number, z1:Number, y:Number):void
        {
            this._ensure(4);
            var b:int = this._pos.length / 3;
            this._push(x0, y, z0, 0, 1, 0, 0, 0);
            this._push(x1, y, z0, 0, 1, 0, 1, 0);
            this._push(x1, y, z1, 0, 1, 0, 1, 1);
            this._push(x0, y, z1, 0, 1, 0, 0, 1);
            this._idx.push(b, b + 2, b + 1, b, b + 3, b + 2);
        }

        // Flat n-gon disc at height y: a manhole cover, or any round ground decal.
        // One triangle per wedge (centre + two rim points), normal straight up;
        // the winding is (centre, rim i+1, rim i) so the triangle is CCW seen
        // from +y -- the rim runs clockwise in x/z, which is what fixes it.
        public function addDisc(x:Number, z:Number, radius:Number, y:Number, sides:int = 16):void
        {
            if (sides < 3 || radius <= 0) return;
            this._ensure(sides * 3);
            var base:int = this._pos.length / 3;
            var i:int;
            var invR:Number = 0.5 / radius;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var cx:Number = Math.cos(a0) * radius;
                var cz:Number = Math.sin(a0) * radius;
                var dx:Number = Math.cos(a1) * radius;
                var dz:Number = Math.sin(a1) * radius;
                var b:int = base + i * 3;
                this._push(x, y, z, 0, 1, 0, 0.5, 0.5);
                this._push(x + dx, y, z + dz, 0, 1, 0, 0.5 + dx * invR, 0.5 + dz * invR);
                this._push(x + cx, y, z + cz, 0, 1, 0, 0.5 + cx * invR, 0.5 + cz * invR);
                this._idx.push(b, b + 1, b + 2);
            }
        }

        // ----------------------------------------------------------------- boxes

        // A yaw-rotated box: the workhorse for cars, pedestrians, lamp posts and
        // subway railings. Callers pass a centre, size and rotation so the same
        // buffered geometry can be rewritten every frame without allocating.
        // One free-orientation quad with a unit uv square, for things whose plane
        // is neither horizontal (addRect) nor vertical along a footprint edge
        // (addWall): billboard screens, the spire crown, the subway stair mouth.
        // Corners are given CCW seen from the face that should be visible; the
        // winding is then checked against the supplied normal and flipped if the
        // caller got it the other way round (same rule as _quad).
        public function addQuad(a:Vector.<Number>, b:Vector.<Number>, c:Vector.<Number>,
                                d:Vector.<Number>, nx:Number, ny:Number, nz:Number):void
        {
            _quad(Number(a[0]), Number(a[1]), Number(a[2]),
                  Number(b[0]), Number(b[1]), Number(b[2]),
                  Number(c[0]), Number(c[1]), Number(c[2]),
                  Number(d[0]), Number(d[1]), Number(d[2]),
                  nx, ny, nz);
        }

        // Same quad, but with the caller supplying the four uv pairs. `addQuad`
        // hard-codes 0..1, which is right for a wall and wrong for anything that
        // has to sample a gradient: the contact-shadow strip needs v = 0 at the
        // building and v = 1 at its feather edge.
        public function addQuadUV(a:Vector.<Number>, b:Vector.<Number>, c:Vector.<Number>,
                                  d:Vector.<Number>, nx:Number, ny:Number, nz:Number,
                                  u0:Number, v0:Number, u1:Number, v1:Number,
                                  u2:Number, v2:Number, u3:Number, v3:Number):void
        {
            this._ensure(4);
            var base:int = this._pos.length / 3;
            this._push(Number(a[0]), Number(a[1]), Number(a[2]), nx, ny, nz, u0, v0);
            this._push(Number(b[0]), Number(b[1]), Number(b[2]), nx, ny, nz, u1, v1);
            this._push(Number(c[0]), Number(c[1]), Number(c[2]), nx, ny, nz, u2, v2);
            this._push(Number(d[0]), Number(d[1]), Number(d[2]), nx, ny, nz, u3, v3);
            this._idx.push(base, base + 1, base + 2, base, base + 2, base + 3);
        }

        public function addBox(cx:Number, cy:Number, cz:Number,
                               sx:Number, sy:Number, sz:Number, yaw:Number,
                               out:CityGeo = null):void
        {
            var target:CityGeo = (out != null) ? out : this;
            var hx:Number = sx * 0.5;
            var hy:Number = sy * 0.5;
            var hz:Number = sz * 0.5;
            var c:Number = Math.cos(yaw);
            var s:Number = Math.sin(yaw);
            // Local +X -> (c, 0, -s), local +Z -> (s, 0, c).
            target._boxFaces(cx, cy, cz, hx, hy, hz, c, s);
        }

        private function _boxFaces(cx:Number, cy:Number, cz:Number,
                                   hx:Number, hy:Number, hz:Number, c:Number, s:Number):void
        {
            // Four side normals in world space.
            var ax:Number;
            var az:Number;
            var bx:Number;
            var bz:Number;

            // +X face
            ax = c * hx; az = -s * hx;
            bx = s * hz; bz = c * hz;
            this._quad(cx + ax - bx, cy - hy, cz + az - bz,
                       cx + ax + bx, cy - hy, cz + az + bz,
                       cx + ax + bx, cy + hy, cz + az + bz,
                       cx + ax - bx, cy + hy, cz + az - bz, c, 0, -s);
            // -X face
            this._quad(cx - ax + bx, cy - hy, cz - az + bz,
                       cx - ax - bx, cy - hy, cz - az - bz,
                       cx - ax - bx, cy + hy, cz - az - bz,
                       cx - ax + bx, cy + hy, cz - az + bz, -c, 0, s);
            // +Z face
            ax = s * hx; az = c * hx;
            bx = c * hz; bz = -s * hz;
            this._quad(cx + ax + bx, cy - hy, cz + az + bz,
                       cx + ax - bx, cy - hy, cz + az - bz,
                       cx + ax - bx, cy + hy, cz + az - bz,
                       cx + ax + bx, cy + hy, cz + az + bz, s, 0, c);
            // -Z face
            this._quad(cx - ax - bx, cy - hy, cz - az - bz,
                       cx - ax + bx, cy - hy, cz - az + bz,
                       cx - ax + bx, cy + hy, cz - az + bz,
                       cx - ax - bx, cy + hy, cz - az - bz, -s, 0, -c);

            // Top / bottom (yaw-irrelevant).
            this._ensure(8);
            var b0:int = this._pos.length / 3;
            this._push(cx - hx, cy + hy, cz - hz, 0, 1, 0, 0, 0);
            this._push(cx + hx, cy + hy, cz - hz, 0, 1, 0, 1, 0);
            this._push(cx + hx, cy + hy, cz + hz, 0, 1, 0, 1, 1);
            this._push(cx - hx, cy + hy, cz + hz, 0, 1, 0, 0, 1);
            this._idx.push(b0, b0 + 2, b0 + 1, b0, b0 + 3, b0 + 2);
            this._push(cx - hx, cy - hy, cz + hz, 0, -1, 0, 0, 0);
            this._push(cx + hx, cy - hy, cz + hz, 0, -1, 0, 1, 0);
            this._push(cx + hx, cy - hy, cz - hz, 0, -1, 0, 1, 1);
            this._push(cx - hx, cy - hy, cz - hz, 0, -1, 0, 0, 1);
            this._idx.push(b0 + 4, b0 + 6, b0 + 5, b0 + 4, b0 + 7, b0 + 6);
        }

        // Quad (a,b,c,d) wound CCW as seen from +n. Reversed automatically if the
        // caller's corner order is the other way round, so callers above can stay
        // readable.
        private function _quad(ax:Number, ay:Number, az:Number,
                               bx:Number, by:Number, bz:Number,
                               cx:Number, cy:Number, cz:Number,
                               dx:Number, dy:Number, dz:Number,
                               nx:Number, ny:Number, nz:Number):void
        {
            this._ensure(4);
            var b:int = this._pos.length / 3;
            this._push(ax, ay, az, nx, ny, nz, 0, 0);
            this._push(bx, by, bz, nx, ny, nz, 1, 0);
            this._push(cx, cy, cz, nx, ny, nz, 1, 1);
            this._push(dx, dy, dz, nx, ny, nz, 0, 1);
            // (a,b,c) + (a,c,d) is CCW when the quad's own geometric normal
            // agrees with n; check with the first triangle and flip if not.
            var ux:Number = bx - ax;
            var uy:Number = by - ay;
            var uz:Number = bz - az;
            var vx:Number = cx - ax;
            var vy:Number = cy - ay;
            var vz:Number = cz - az;
            var gx:Number = uy * vz - uz * vy;
            var gy:Number = uz * vx - ux * vz;
            var gz:Number = ux * vy - uy * vx;
            if (gx * nx + gy * ny + gz * nz >= 0)
            {
                this._idx.push(b, b + 1, b + 2, b, b + 2, b + 3);
            }
            else
            {
                this._idx.push(b, b + 2, b + 1, b, b + 3, b + 2);
            }
        }

        // ------------------------------------------------------------ trees (prisms)

        // Open-ended n-gon prism: a tree trunk, a lamp base, anything round enough
        // at street distance. Caps are omitted on purpose (nothing looks up a trunk
        // or down a post).
        public function addPrism(x:Number, z:Number, y0:Number, y1:Number,
                                 radius:Number, sides:int):void
        {
            if (sides < 3 || y1 - y0 < 0.02) return;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var x0:Number = x + Math.cos(a0) * radius;
                var z0:Number = z + Math.sin(a0) * radius;
                var x1:Number = x + Math.cos(a1) * radius;
                var z1:Number = z + Math.sin(a1) * radius;
                var nx:Number = Math.cos((a0 + a1) * 0.5);
                var nz:Number = Math.sin((a0 + a1) * 0.5);
                this._ensure(4);
                var b:int = this._pos.length / 3;
                this._push(x0, y0, z0, nx, 0, nz, 0, 0);
                this._push(x1, y1, z1, nx, 0, nz, 1, 1);
                this._push(x1, y0, z1, nx, 0, nz, 1, 0);
                this._push(x0, y1, z0, nx, 0, nz, 0, 1);
                this._idx.push(b, b + 1, b + 2, b, b + 3, b + 1);
            }
        }

        // Cone with an open bottom: a tree canopy layer. Two overlapping cones make
        // a lollipop read as a broadleaf street tree at 30-200 m.
        public function addCone(x:Number, z:Number, y0:Number, y1:Number,
                                radius:Number, sides:int):void
        {
            if (sides < 3 || y1 - y0 < 0.02) return;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var x0:Number = x + Math.cos(a0) * radius;
                var z0:Number = z + Math.sin(a0) * radius;
                var x1:Number = x + Math.cos(a1) * radius;
                var z1:Number = z + Math.sin(a1) * radius;
                var nx:Number = Math.cos((a0 + a1) * 0.5) * 0.7;
                var nz:Number = Math.sin((a0 + a1) * 0.5) * 0.7;
                var ny:Number = 0.7;
                this._ensure(3);
                var b:int = this._pos.length / 3;
                this._push(x0, y0, z0, nx, ny, nz, 0, 0);
                this._push(x1, y0, z1, nx, ny, nz, 1, 0);
                this._push(x, y1, z, nx, ny, nz, 0.5, 1);
                this._idx.push(b, b + 2, b + 1);
            }
        }

        // ----------------------------------------------------------------- chunks

        // Close the current chunk and start a new one. Called by _ensure when the
        // vertex budget is reached, and by the builder between layers so one
        // material's geometry never straddles two chunks it does not own.
        public function sealChunk():void
        {
            if (_pos.length == 0) return;
            _totalVerts += _pos.length / 3;
            _totalTris += _idx.length / 3;
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(_pos, 3));
            g.setAttribute("normal", new BufferAttribute(_nrm, 3));
            g.setAttribute("uv", new BufferAttribute(_uv, 2));
            g.setIndex(new BufferAttribute(_idx, 1));
            g.computeBoundingSphere();
            _chunks.push(g);
            _pos = new Vector.<Number>();
            _nrm = new Vector.<Number>();
            _uv = new Vector.<Number>();
            _idx = new Vector.<Number>();
        }

        public function takeGeometries():Vector.<BufferGeometry>
        {
            sealChunk();
            return _chunks;
        }

        private function _ensure(verts:int):void
        {
            if ((_pos.length / 3) + verts > chunkVertexCap) sealChunk();
        }

        private function _push(x:Number, y:Number, z:Number,
                               nx:Number, ny:Number, nz:Number, u:Number, v:Number):void
        {
            _pos.push(x, y, z);
            _nrm.push(nx, ny, nz);
            _uv.push(u, v);
        }
    }
}