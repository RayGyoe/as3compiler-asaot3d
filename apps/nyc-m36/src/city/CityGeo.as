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
        // Batch 42: per-vertex facade box/wall attributes (only allocated on CityGeo
        // instances that receive addFacadeWall calls; all other callers unchanged).
        private var _box:Vector.<Number> = null;
        private var _wall:Vector.<Number> = null;
        private var _shopWall:Vector.<Number> = null;
        private var _shopInfo:Vector.<Number> = null;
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


        // Batch 42: enable aBox/aWall emission for this CityGeo (call before first wall).
        public function enableBoxWall():void
        {
            if (_box == null)
            {
                _box = new Vector.<Number>();
                _wall = new Vector.<Number>();
            }
        }

        // Batch 42: one surveyed wall quad carrying the reference's per-wall box & wall
        // attributes (building-footprints.js:101-107). Vertex order & winding match
        // addWall verbatim (bottom-a, top-b, bottom-b / top-a) so outward normal is
        // unchanged. aBox = (wallWidth, boxY, exposedHeight, seed + tone); boxY is set
        // by the caller to (topY - 0.22) so nycFacadeCell's footprintLocal vCoord
        // (aBox.y + 0.22 - aWall.y) equals world y despite SIDEWALK_Y != 0.22.
        public function addFacadeWall(ax:Number, az:Number, bx:Number, bz:Number,
                                      baseY:Number, topY:Number,
                                      width:Number, boxY:Number, exposedH:Number, seedVal:Number,
                                      alongA:Number, alongB:Number, kind:int):void
        {
            if (_box == null) enableBoxWall();
            var dx:Number = bx - ax, dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 0.05) return;
            var nx:Number = dz / len;
            var nz:Number = -dx / len;
            var below:Number = topY - baseY;
            this._ensure(4);
            var b:int = this._pos.length / 3;
            this._push(ax, baseY, az, nx, 0, nz, 0, baseY);
            this._push(bx, topY, bz, nx, 0, nz, 1, topY);
            this._push(bx, baseY, bz, nx, 0, nz, 1, baseY);
            this._push(ax, topY, az, nx, 0, nz, 0, topY);
            this._idx.push(b, b + 1, b + 2, b, b + 3, b + 1);
            // v0 (a, bottom), v1 (b, top), v2 (b, bottom), v3 (a, top)
            this._pushBox(width, boxY, exposedH, seedVal);
            this._pushWall(alongA, below, kind);
            this._pushBox(width, boxY, exposedH, seedVal);
            this._pushWall(alongB, 0, kind);
            this._pushBox(width, boxY, exposedH, seedVal);
            this._pushWall(alongB, below, kind);
            this._pushBox(width, boxY, exposedH, seedVal);
            this._pushWall(alongA, 0, kind);
        }

        // Batch 43 storefront ground-floor quad (shop-interiors.js / building-footprints).
        // Vertex order matches addFacadeWall so outward normal is (dz, 0, -dx)/len.
        // aShopWall = (localX across shop, shopWidth, wallTop, 0)
        // aShop     = (shopSeed, namePick, lit 0/1, hasAwning 0/1)
        public function enableShopAttrs():void
        {
            if (_shopWall == null) {
                _shopWall = new Vector.<Number>();
                _shopInfo = new Vector.<Number>();
            }
        }

        public function addShopQuad(ax:Number, az:Number, bx:Number, bz:Number,
                                    bottomY:Number, topY:Number, shopWidth:Number,
                                    shopSeed:Number, namePick:Number, lit:Number, hasAwning:Number):void
        {
            if (_shopWall == null) enableShopAttrs();
            if (topY - bottomY < 0.05) return;
            var dx:Number = bx - ax, dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 0.05) return;
            var nx:Number = dz / len;
            var nz:Number = -dx / len;
            this._ensure(4);
            var b:int = this._pos.length / 3;
            this._push(ax, bottomY, az, nx, 0, nz, 0, 0);
            this._push(bx, topY, bz, nx, 0, nz, 1, 1);
            this._push(bx, bottomY, bz, nx, 0, nz, 1, 0);
            this._push(ax, topY, az, nx, 0, nz, 0, 1);
            this._idx.push(b, b + 1, b + 2, b, b + 3, b + 1);
            // Viewer screen-right for outward normal (dz,-dx) is (-dx,-dz), i.e. b->a;
            // match b43Storefront ray tangent (n.z, -n.x) so localX=0 is street-left.
            var lxs:Array = [shopWidth, 0.0, 0.0, shopWidth];
            for (var i:int = 0; i < 4; i++) {
                this._shopWall.push(Number(lxs[i]), shopWidth, topY, 0.0);
                this._shopInfo.push(shopSeed, namePick, lit, hasAwning);
            }
        }

        private function _pushBox(x:Number, y:Number, z:Number, w:Number):void
        {
            _box.push(x, y, z, w);
        }

        private function _pushWall(along:Number, below:Number, kind:int):void
        {
            _wall.push(along, below, kind, 0);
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

        // Flat polygon for an arbitrary simple ring (island / shoreline / park /
        // Central Park water): addFlatRing fans from vertex 0, which is only right
        // for convex rings, so concave shorelines get overlapping / outside
        // triangles. Batch 28: ear clipping over a doubly-linked vertex order,
        // with the same front-face convention as _fan (positive shoelace ->
        // (0, i+1, i)). One shared vertex per corner is not emitted -- triangles
        // are standalone like addTri, which is plenty for a flat layer drawn once.
        public function addFlatPoly(ring:Array, y:Number, uvScale:Number):void
        {
            var n:int = ring.length / 2;
            if (n < 3) return;
            var area2:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                area2 += Number(ring[i * 2]) * Number(ring[j * 2 + 1])
                       - Number(ring[j * 2]) * Number(ring[i * 2 + 1]);
            }
            // Normalise to positive shoelace so both ear convexity and emission
            // assume the same orientation.
            var order:Array = new Array(n);
            for (i = 0; i < n; i++) order[i] = (area2 >= 0) ? i : (n - 1 - i);
            var prev:Array = new Array(n);
            var next:Array = new Array(n);
            for (i = 0; i < n; i++)
            {
                prev[i] = (i + n - 1) % n;
                next[i] = (i + 1) % n;
            }
            var remaining:int = n;
            var cur:int = 0;
            var guard:int = 0;
            var maxGuard:int = n * 4 + 32;
            var stall:int = 0;
            while (remaining > 3 && guard < maxGuard)
            {
                guard++;
                var pa:int = int(prev[cur]);
                var na:int = int(next[cur]);
                var oa:int = int(order[pa]);
                var ob:int = int(order[cur]);
                var oc:int = int(order[na]);
                var ax:Number = Number(ring[oa * 2]), az:Number = Number(ring[oa * 2 + 1]);
                var bx:Number = Number(ring[ob * 2]), bz:Number = Number(ring[ob * 2 + 1]);
                var cx:Number = Number(ring[oc * 2]), cz:Number = Number(ring[oc * 2 + 1]);
                var cross:Number = (bx - ax) * (cz - az) - (bz - az) * (cx - ax);
                var ear:Boolean = cross > 1e-9;
                if (ear)
                {
                    var scan:int = next[na];
                    while (scan != pa)
                    {
                        var os:int = int(order[scan]);
                        var px:Number = Number(ring[os * 2]), pz:Number = Number(ring[os * 2 + 1]);
                        if (_ptInTri(px, pz, ax, az, bx, bz, cx, cz)) { ear = false; break; }
                        scan = int(next[scan]);
                    }
                }
                if (ear)
                {
                    this._flatTri(ax, az, bx, bz, cx, cz, y, uvScale);
                    next[pa] = na;
                    prev[na] = pa;
                    remaining--;
                    stall = 0;
                    cur = na;
                }
                else
                {
                    cur = na;
                    stall++;
                    // Self-touching / doubled vertex: drop one to keep going.
                    if (stall > remaining) { next[pa] = na; prev[na] = pa; remaining--; stall = 0; }
                }
            }
            if (remaining == 3)
            {
                var o0:int = int(order[cur]);
                var o1:int = int(order[next[cur]]);
                var o2:int = int(order[next[next[cur]]]);
                this._flatTri(Number(ring[o0 * 2]), Number(ring[o0 * 2 + 1]),
                              Number(ring[o1 * 2]), Number(ring[o1 * 2 + 1]),
                              Number(ring[o2 * 2]), Number(ring[o2 * 2 + 1]), y, uvScale);
            }
        }

        private function _flatTri(ax:Number, az:Number, bx:Number, bz:Number,
                                  cx:Number, cz:Number, y:Number, uvScale:Number):void
        {
            var s:Number = (bx - ax) * (cz - az) - (bz - az) * (cx - ax);
            if (s > -1e-9 && s < 1e-9) return;
            this._ensure(3);
            var b:int = this._pos.length / 3;
            this._push(ax, y, az, 0, 1, 0, uvScale > 0 ? ax * uvScale : 0, uvScale > 0 ? az * uvScale : 0);
            this._push(bx, y, bz, 0, 1, 0, uvScale > 0 ? bx * uvScale : 0, uvScale > 0 ? bz * uvScale : 0);
            this._push(cx, y, cz, 0, 1, 0, uvScale > 0 ? cx * uvScale : 0, uvScale > 0 ? cz * uvScale : 0);
            if (s > 0) this._idx.push(b, b + 2, b + 1);
            else this._idx.push(b, b + 1, b + 2);
        }

        private static function _ptInTri(px:Number, pz:Number,
                                         ax:Number, az:Number, bx:Number, bz:Number,
                                         cx:Number, cz:Number):Boolean
        {
            var d1:Number = (px - bx) * (az - bz) - (ax - bx) * (pz - bz);
            var d2:Number = (px - cx) * (bz - cz) - (bx - cx) * (pz - cz);
            var d3:Number = (px - ax) * (cz - az) - (cx - ax) * (pz - az);
            return (d1 >= 0 && d2 >= 0 && d3 >= 0) || (d1 <= 0 && d2 <= 0 && d3 <= 0);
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

        // Coordinate form of `addQuad`: the tree builder emits ~600k quads
        // during island load, and packing each corner into a temporary
        // Vector.<Number> cost ~2.4M short-lived GC objects -- enough churn to
        // leave the wasm heap at the 2 GB ceiling before the first frame GC
        // could reclaim it. Callers that already have the 12 numbers stay in
        // registers instead of allocating.
        public function addQuadCoords(ax:Number, ay:Number, az:Number,
                                      bx:Number, by:Number, bz:Number,
                                      cx:Number, cy:Number, cz:Number,
                                      dx:Number, dy:Number, dz:Number,
                                      nx:Number, ny:Number, nz:Number):void
        {
            this._quad(ax, ay, az, bx, by, bz, cx, cy, cz, dx, dy, dz, nx, ny, nz);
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
            // Local horizontal axes: A = local +X = (c, 0, -s), B = local +Z =
            // (s, 0, c). A*hx / B*hx are (ax, az) / (bx, bz); A*hz / B*hz are
            // (dx, dz) / (ex, ez).
            var ax:Number = c * hx, az:Number = -s * hx;
            var bx:Number = s * hx, bz:Number = c * hx;
            var dx:Number = c * hz, dz:Number = -s * hz;
            var ex:Number = s * hz, ez:Number = c * hz;

            // Corners go (u0 bottom, u1 bottom, u1 top, u0 top) with u running
            // LEFT TO RIGHT as the face is seen from OUTSIDE -- three's
            // BoxGeometry convention. Until batch 20 the u axis ran the other way
            // (a mapped face, the street-name blade, would have read mirrored).
            // (v is already right for this renderer: v = 1 is the bitmap's top
            // row, and the top corners carry v = 1.)

            // +X face: normal +A. Seen from +A, right is -B, so u0 is at +B*hz.
            this._quad(cx + ax + ex, cy - hy, cz + az + ez,
                       cx + ax - ex, cy - hy, cz + az - ez,
                       cx + ax - ex, cy + hy, cz + az - ez,
                       cx + ax + ex, cy + hy, cz + az + ez, c, 0, -s);
            // -X face: normal -A. Right is +B, so u0 is at -B*hz.
            this._quad(cx - ax - ex, cy - hy, cz - az - ez,
                       cx - ax + ex, cy - hy, cz - az + ez,
                       cx - ax + ex, cy + hy, cz - az + ez,
                       cx - ax - ex, cy + hy, cz - az - ez, -c, 0, s);
            // +Z face: normal +B, centred one B*hz out and spanning +-A*hx.
            // Seen from +B, right is +A, so u0 is at -A*hx.
            this._quad(cx - ax + ex, cy - hy, cz - az + ez,
                       cx + ax + ex, cy - hy, cz + az + ez,
                       cx + ax + ex, cy + hy, cz + az + ez,
                       cx - ax + ex, cy + hy, cz - az + ez, s, 0, c);
            // -Z face: normal -B. Right is -A, so u0 is at +A*hx.
            this._quad(cx + ax - ex, cy - hy, cz + az - ez,
                       cx - ax - ex, cy - hy, cz - az - ez,
                       cx - ax - ex, cy + hy, cz - az - ez,
                       cx + ax - ex, cy + hy, cz + az - ez, -s, 0, -c);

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
        // Batch 29: an oriented box between two world points -- bridge beams,
        // cables and suspenders, and the landmarks' torus. `w` runs along
        // right = cross(+Y, dir) (horizontal), `h` along cross(dir, right).
        public function addBeam(ax:Number, ay:Number, az:Number,
                                bx:Number, by:Number, bz:Number,
                                w:Number, h:Number):void
        {
            var dx:Number = bx - ax;
            var dy:Number = by - ay;
            var dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (len < 1e-6) return;
            var ux:Number = dx / len, uy:Number = dy / len, uz:Number = dz / len;
            var rx:Number = uz, ry:Number = 0, rz:Number = -ux;
            var rl:Number = Math.sqrt(rx * rx + rz * rz);
            if (rl < 1e-4) { rx = 1; ry = 0; rz = 0; }
            else { rx /= rl; rz /= rl; }
            // up2 = cross(u, right)
            var vx:Number = uy * rz - uz * ry;
            var vy:Number = uz * rx - ux * rz;
            var vz:Number = ux * ry - uy * rx;
            var hw:Number = w * 0.5, hh:Number = h * 0.5;
            var x0:Number = ax - rx * hw - vx * hh;
            var y0:Number = ay - ry * hw - vy * hh;
            var z0:Number = az - rz * hw - vz * hh;
            var x1:Number = ax + rx * hw - vx * hh;
            var y1:Number = ay + ry * hw - vy * hh;
            var z1:Number = az + rz * hw - vz * hh;
            var x2:Number = ax + rx * hw + vx * hh;
            var y2:Number = ay + ry * hw + vy * hh;
            var z2:Number = az + rz * hw + vz * hh;
            var x3:Number = ax - rx * hw + vx * hh;
            var y3:Number = ay - ry * hw + vy * hh;
            var z3:Number = az - rz * hw + vz * hh;
            var x4:Number = x0 + dx, y4:Number = y0 + dy, z4:Number = z0 + dz;
            var x5:Number = x1 + dx, y5:Number = y1 + dy, z5:Number = z1 + dz;
            var x6:Number = x2 + dx, y6:Number = y2 + dy, z6:Number = z2 + dz;
            var x7:Number = x3 + dx, y7:Number = y3 + dy, z7:Number = z3 + dz;
            _quad(x3, y3, z3, x2, y2, z2, x6, y6, z6, x7, y7, z7, vx, vy, vz);
            _quad(x0, y0, z0, x1, y1, z1, x5, y5, z5, x4, y4, z4, -vx, -vy, -vz);
            _quad(x0, y0, z0, x3, y3, z3, x7, y7, z7, x4, y4, z4, -rx, -ry, -rz);
            _quad(x1, y1, z1, x5, y5, z5, x6, y6, z6, x2, y2, z2, rx, ry, rz);
            _quad(x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3, -ux, -uy, -uz);
            _quad(x4, y4, z4, x7, y7, z7, x6, y6, z6, x5, y5, z5, ux, uy, uz);
        }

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

        // Tapered upright cylinder without caps (radius r0 at the base, r1 at the
        // top). addPrism has one radius; the reference's hydrant is
        // CylinderGeometry(0.22, 0.26, 0.85, 8) -- wider at the base -- and the
        // carts' condiment bottles are (0.055, 0.065, 0.21, 6).
        public function addCyl(x:Number, z:Number, y0:Number, y1:Number,
                               r0:Number, r1:Number, sides:int):void
        {
            if (sides < 3 || y1 - y0 < 0.02) return;
            var i:int;
            var slope:Number = (r0 - r1) / (y1 - y0);
            var nl:Number = Math.sqrt(1 + slope * slope);
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var c0:Number = Math.cos(a0), s0:Number = Math.sin(a0);
                var c1:Number = Math.cos(a1), s1:Number = Math.sin(a1);
                var nx:Number = Math.cos((a0 + a1) * 0.5) / nl;
                var ny:Number = slope / nl;
                var nz:Number = Math.sin((a0 + a1) * 0.5) / nl;
                this._ensure(4);
                var b:int = this._pos.length / 3;
                this._push(x + c0 * r0, y0, z + s0 * r0, nx, ny, nz, 0, 0);
                this._push(x + c1 * r1, y1, z + s1 * r1, nx, ny, nz, 1, 1);
                this._push(x + c1 * r0, y0, z + s1 * r0, nx, ny, nz, 1, 0);
                this._push(x + c0 * r1, y1, z + s0 * r1, nx, ny, nz, 0, 1);
                this._idx.push(b, b + 1, b + 2, b, b + 3, b + 1);
            }
        }

        // A short cylinder whose axis runs along world X: the food cart wheel is
        // CylinderGeometry(0.22, 0.22, 0.12, 8).rotateZ(PI/2). Both end caps are
        // emitted because a wheel is read end-on from the kerb.
        public function addWheelX(cx:Number, cy:Number, cz:Number, radius:Number,
                                  length:Number, sides:int):void
        {
            if (sides < 3) return;
            var h:Number = length * 0.5;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var y0:Number = Math.cos(a0) * radius, z0:Number = Math.sin(a0) * radius;
                var y1:Number = Math.cos(a1) * radius, z1:Number = Math.sin(a1) * radius;
                var ny:Number = Math.cos((a0 + a1) * 0.5);
                var nz:Number = Math.sin((a0 + a1) * 0.5);
                this._quad(cx - h, cy + y0, cz + z0,
                           cx - h, cy + y1, cz + z1,
                           cx + h, cy + y1, cz + z1,
                           cx + h, cy + y0, cz + z0,
                           0, ny, nz);
                // end caps: fan, normal straight out of the wheel
                this._ensure(6);
                var c:int = this._pos.length / 3;
                this._push(cx - h, cy, cz, -1, 0, 0, 0.5, 0.5);
                this._push(cx - h, cy + y0, cz + z0, -1, 0, 0, 0, 0);
                this._push(cx - h, cy + y1, cz + z1, -1, 0, 0, 0, 0);
                this._idx.push(c, c + 1, c + 2);
                c = this._pos.length / 3;
                this._push(cx + h, cy, cz, 1, 0, 0, 0.5, 0.5);
                this._push(cx + h, cy + y0, cz + z0, 1, 0, 0, 0, 0);
                this._push(cx + h, cy + y1, cz + z1, 1, 0, 0, 0, 0);
                this._idx.push(c, c + 1, c + 2);
            }
        }

        // Half a sphere: the subway entrance's globe lamp is two hemispheres
        // (SphereGeometry(0.23, 8, 2, 0, 2PI, 0, PI/2) and its mirror) so the green
        // crown and the cream globe can carry different colours.
        public function addDome(cx:Number, cy:Number, cz:Number, radius:Number,
                                sides:int, rings:int, upper:Boolean):void
        {
            if (sides < 3 || rings < 1) return;
            var r:int;
            var i:int;
            var t0:Number = upper ? 0 : Math.PI * 0.5;
            var t1:Number = upper ? Math.PI * 0.5 : Math.PI;
            for (r = 0; r < rings; r++)
            {
                var ta:Number = t0 + (t1 - t0) * r / rings;
                var tb:Number = t0 + (t1 - t0) * (r + 1) / rings;
                var sa:Number = Math.sin(ta), ca:Number = Math.cos(ta);
                var sb:Number = Math.sin(tb), cb:Number = Math.cos(tb);
                for (i = 0; i < sides; i++)
                {
                    var p0:Number = i * Math.PI * 2 / sides;
                    var p1:Number = (i + 1) * Math.PI * 2 / sides;
                    var c0:Number = Math.cos(p0), s0:Number = Math.sin(p0);
                    var c1:Number = Math.cos(p1), s1:Number = Math.sin(p1);
                    var tm:Number = (ta + tb) * 0.5;
                    var pm:Number = (p0 + p1) * 0.5;
                    this._quad(cx + radius * sa * c0, cy + radius * ca, cz + radius * sa * s0,
                               cx + radius * sa * c1, cy + radius * ca, cz + radius * sa * s1,
                               cx + radius * sb * c1, cy + radius * cb, cz + radius * sb * s1,
                               cx + radius * sb * c0, cy + radius * cb, cz + radius * sb * s0,
                               Math.sin(tm) * Math.cos(pm), Math.cos(tm), Math.sin(tm) * Math.sin(pm));
                }
            }
        }

        // Flat annulus facing +Y: the cast-iron tree grate is
        // RingGeometry(0.24, 0.82, 12, 1).rotateX(-PI/2). uv spans the unit square
        // over the outer diameter, so CityTextures.grate's radial slots line up
        // with metres of the same pattern.
        public function addRing(x:Number, z:Number, r0:Number, r1:Number,
                                y:Number, sides:int):void
        {
            if (sides < 3 || r1 <= r0) return;
            var i:int;
            var inv:Number = 0.5 / r1;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var c0:Number = Math.cos(a0), s0:Number = Math.sin(a0);
                var c1:Number = Math.cos(a1), s1:Number = Math.sin(a1);
                this._ensure(4);
                var b:int = this._pos.length / 3;
                this._push(x + c0 * r0, y, z + s0 * r0, 0, 1, 0, 0.5 + c0 * r0 * inv, 0.5 + s0 * r0 * inv);
                this._push(x + c0 * r1, y, z + s0 * r1, 0, 1, 0, 0.5 + c0 * r1 * inv, 0.5 + s0 * r1 * inv);
                this._push(x + c1 * r1, y, z + s1 * r1, 0, 1, 0, 0.5 + c1 * r1 * inv, 0.5 + s1 * r1 * inv);
                this._push(x + c1 * r0, y, z + s1 * r0, 0, 1, 0, 0.5 + c1 * r0 * inv, 0.5 + s1 * r0 * inv);
                // (inner i, outer i+1, outer i) is the CCW order seen from +Y.
                this._idx.push(b, b + 2, b + 1, b, b + 3, b + 2);
            }
        }

        // One free triangle with its own face normal (the food cart's striped
        // canopy is 8 flat fan wedges + valance; the reference uses
        // computeVertexNormals on a non-indexed buffer, which is this).
        public function addTri(ax:Number, ay:Number, az:Number,
                               bx:Number, by:Number, bz:Number,
                               cx:Number, cy:Number, cz:Number):void
        {
            var ux:Number = bx - ax, uy:Number = by - ay, uz:Number = bz - az;
            var vx:Number = cx - ax, vy:Number = cy - ay, vz:Number = cz - az;
            var nx:Number = uy * vz - uz * vy;
            var ny:Number = uz * vx - ux * vz;
            var nz:Number = ux * vy - uy * vx;
            var l:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
            if (l < 1e-9) return;
            nx /= l; ny /= l; nz /= l;
            this._ensure(3);
            var b:int = this._pos.length / 3;
            this._push(ax, ay, az, nx, ny, nz, 0, 0);
            this._push(bx, by, bz, nx, ny, nz, 1, 0);
            this._push(cx, cy, cz, nx, ny, nz, 1, 1);
            this._idx.push(b, b + 1, b + 2);
        }

        // ---- batch 20: signal heads and lamp parts ----------------------

        // Upper half of an axis-aligned ellipsoid. The cobra-head luminaire is
        // SphereGeometry(1, 14, 4, 0, 2PI, 0, PI/2).scale(0.7, 0.2, 0.3): a dome
        // squashed in y and z. The normal is the ellipsoid gradient, not the
        // sphere's.
        public function addEllipsoidTop(cx:Number, cy:Number, cz:Number,
                                        rx:Number, ry:Number, rz:Number,
                                        sides:int, rings:int):void
        {
            if (sides < 3 || rings < 1) return;
            var r:int;
            var i:int;
            for (r = 0; r < rings; r++)
            {
                var ta:Number = Math.PI * 0.5 * r / rings;
                var tb:Number = Math.PI * 0.5 * (r + 1) / rings;
                var sa:Number = Math.sin(ta), ca:Number = Math.cos(ta);
                var sb:Number = Math.sin(tb), cb:Number = Math.cos(tb);
                for (i = 0; i < sides; i++)
                {
                    var p0:Number = i * Math.PI * 2 / sides;
                    var p1:Number = (i + 1) * Math.PI * 2 / sides;
                    var c0:Number = Math.cos(p0), s0:Number = Math.sin(p0);
                    var c1:Number = Math.cos(p1), s1:Number = Math.sin(p1);
                    var tm:Number = (ta + tb) * 0.5;
                    var pm:Number = (p0 + p1) * 0.5;
                    var nx:Number = Math.sin(tm) * Math.cos(pm) / rx;
                    var ny:Number = Math.cos(tm) / ry;
                    var nz:Number = Math.sin(tm) * Math.sin(pm) / rz;
                    var nl:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
                    this._quad(cx + rx * sa * c0, cy + ry * ca, cz + rz * sa * s0,
                               cx + rx * sa * c1, cy + ry * ca, cz + rz * sa * s1,
                               cx + rx * sb * c1, cy + ry * cb, cz + rz * sb * s1,
                               cx + rx * sb * c0, cy + ry * cb, cz + rz * sb * s0,
                               nx / nl, ny / nl, nz / nl);
                }
            }
        }

        // Horizontal ellipse facing DOWN. The cobra luminaire's lens is
        // CircleGeometry(1, 16).rotateX(PI/2).scale(0.6, 1, 0.24): a flat disc
        // seen from underneath.
        public function addEllipseDown(cx:Number, y:Number, cz:Number,
                                       rx:Number, rz:Number, sides:int):void
        {
            if (sides < 3 || rx <= 0 || rz <= 0) return;
            this._ensure(sides * 3);
            var base:int = this._pos.length / 3;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var b:int = base + i * 3;
                this._push(cx, y, cz, 0, -1, 0, 0.5, 0.5);
                this._push(cx + Math.cos(a0) * rx, y, cz + Math.sin(a0) * rz, 0, -1, 0,
                           0.5 + Math.cos(a0) * 0.5, 0.5 + Math.sin(a0) * 0.5);
                this._push(cx + Math.cos(a1) * rx, y, cz + Math.sin(a1) * rz, 0, -1, 0,
                           0.5 + Math.cos(a1) * 0.5, 0.5 + Math.sin(a1) * 0.5);
                // (centre, rim a0, rim a1) has cross product along -Y.
                this._idx.push(b, b + 1, b + 2);
            }
        }

        // Open half-tube shell along the local Z axis, rotated by `yaw` about Y
        // around its centre: the hood over a signal lens is
        // CylinderGeometry(r, r, len, 14, 1, true, PI/2, PI).rotateX(PI/2), whose
        // top half stands above the lens and is open below.
        public function addVisor(cx:Number, cy:Number, cz:Number,
                                 radius:Number, length:Number, yaw:Number, segs:int):void
        {
            if (segs < 2 || radius <= 0 || length <= 0.01) return;
            var c:Number = Math.cos(yaw);
            var s:Number = Math.sin(yaw);
            var hl:Number = length * 0.5;
            var i:int;
            for (i = 0; i < segs; i++)
            {
                var t0:Number = Math.PI * i / segs;
                var t1:Number = Math.PI * (i + 1) / segs;
                var x0:Number = Math.cos(t0) * radius, y0:Number = Math.sin(t0) * radius;
                var x1:Number = Math.cos(t1) * radius, y1:Number = Math.sin(t1) * radius;
                var tm:Number = (t0 + t1) * 0.5;
                var nlx:Number = Math.cos(tm), nly:Number = Math.sin(tm);
                // local (x, y, z) -> world (x*c + z*s, y, -x*s + z*c)
                this._quad(cx + x0 * c - hl * s, cy + y0, cz - x0 * s - hl * c,
                           cx + x1 * c - hl * s, cy + y1, cz - x1 * s - hl * c,
                           cx + x1 * c + hl * s, cy + y1, cz - x1 * s + hl * c,
                           cx + x0 * c + hl * s, cy + y0, cz - x0 * s + hl * c,
                           nlx * c, nly, -nlx * s);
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
            if (_box != null)
            {
                g.setAttribute("aBox", new BufferAttribute(_box, 4));
                g.setAttribute("aWall", new BufferAttribute(_wall, 4));
            }
            if (_shopWall != null)
            {
                g.setAttribute("aShopWall", new BufferAttribute(_shopWall, 4));
                g.setAttribute("aShop", new BufferAttribute(_shopInfo, 4));
            }
            g.setIndex(new BufferAttribute(_idx, 1));
            g.computeBoundingSphere();
            _chunks.push(g);
            _pos = new Vector.<Number>();
            _nrm = new Vector.<Number>();
            _uv = new Vector.<Number>();
            _idx = new Vector.<Number>();
            if (_box != null)
            {
                _box = new Vector.<Number>();
                _wall = new Vector.<Number>();
            }
            if (_shopWall != null)
            {
                _shopWall = new Vector.<Number>();
                _shopInfo = new Vector.<Number>();
            }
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