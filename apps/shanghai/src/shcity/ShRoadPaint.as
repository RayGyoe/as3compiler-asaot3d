// ShRoadPaint.as -- static merged lane markings on Shanghai arterials (white dashed
// lane dividers + double yellow centre lines), so streets read as real marked roads
// instead of bare grey asphalt slabs under our streamed traffic.
//
// Output: exactly TWO static meshes (white paint / yellow paint, ~120k triangles
// total across core districts), shared by main pass and CityNative mirror -- 2 draw
// calls, zero per-frame CPU work.

package shcity
{
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.BufferAttribute;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.objects.Group;

    public class ShRoadPaint
    {
        public var root:Group = new Group();

        private static const MAX_QUADS:int = 34000;

        public function ShRoadPaint(d:ShData)
        {
            root.name = "shanghai-road-paint";
            var wPos:Vector.<Number> = new Vector.<Number>();
            var yPos:Vector.<Number> = new Vector.<Number>();

            for (var r:int = 0; r < d.nR; r++) {
                if ((d.rFlags[r] & (2 | 16)) != 0) continue; // tunnel or pedestrian-only street (no car markings)
                var lanes:int = int(d.rLanes[r]);
                if (lanes < 2 || lanes > 8) continue;
                var width:Number = d.rW[r];
                if (width < 7.5) continue;
                var cnt:int = d.rCnt[r];
                if (cnt < 2) continue;
                var start:int = d.rStart[r] * 3;

                // Core districts around Bund/Lujiazui/Suzhou Creek plus Jing'an-Wukang corridor
                for (var i:int = 0; i < cnt - 1; i++) {
                    var i0:int = start + i * 3, i1:int = i0 + 3;
                    var x0:Number = d.rXYZ[i0], y0:Number = d.rXYZ[i0 + 1] + 0.066, z0:Number = d.rXYZ[i0 + 2];
                    var x1:Number = d.rXYZ[i1], y1:Number = d.rXYZ[i1 + 1] + 0.066, z1:Number = d.rXYZ[i1 + 2];
                    var mx:Number = (x0 + x1) * 0.5, mz:Number = (z0 + z1) * 0.5;
                    var inCore:Boolean = (mx > -1700 && mx < 1600 && mz > -1200 && mz < 1400) ||
                                         (mx > -5750 && mx < -4500 && mz > 1200 && mz < 3800);
                    if (!inCore) continue;
                    if (y0 < 0.08) y0 = 0.08;
                    if (y1 < 0.08) y1 = 0.08;
                    var dx:Number = x1 - x0, dz:Number = z1 - z0;
                    var len:Number = Math.sqrt(dx * dx + dz * dz);
                    if (len < 3.0) continue;
                    var tx:Number = dx / len, tz:Number = dz / len;
                    var nx:Number = tz, nz:Number = -tx; // right normal

                    // Double yellow centre line (two thin ribbons +-0.16m), pulled back from
                    // junctions by 7 m and omitted on short links so crossings never grid.
                    if (len >= 20.0) {
                        emitLine(yPos, x0, y0, z0, x1, y1, z1, tx, tz, nx, nz, -0.16, 0.11, len, true);
                        emitLine(yPos, x0, y0, z0, x1, y1, z1, tx, tz, nx, nz, 0.16, 0.11, len, true);
                    }

                    // White dashed lane dividers (4.5 m dash, 6.5 m gap) between lanes
                    var nDiv:int = lanes > 4 ? 4 : lanes;
                    // Divide usable width (0.78 factor matches lane-graph lateral spread)
                    for (var k:int = 1; k < lanes && k < 4; k++) {
                        var off:Number = ((k / lanes) - 0.5) * width * 0.78;
                        if (off * off < 1.0) continue; // don't clash with yellow centre
                        emitLine(wPos, x0, y0, z0, x1, y1, z1, tx, tz, nx, nz, off, 0.13, len, false);
                    }
                }
            }

            addPaintMesh(wPos, 0xdfe2e4, "road-paint-white");
            addPaintMesh(yPos, 0xe8b22c, "road-paint-yellow");
        }

        private function emitLine(arr:Vector.<Number>, x0:Number, y0:Number, z0:Number,
                                  x1:Number, y1:Number, z1:Number,
                                  tx:Number, tz:Number, nx:Number, nz:Number,
                                  off:Number, halfW:Number, len:Number, solid:Boolean):void
        {
            var dash:Number = 4.5, period:Number = 11.0;
            var margin:Number = solid ? 7.0 : 5.5;
            if (len <= margin * 2.0) return;
            var s:Number = margin;
            while (s < len - margin) {
                var e:Number = solid ? Math.min(len - margin, s + 2.0) : Math.min(len - margin, s + dash);
                if (e - s > 0.8) {
                    var u0:Number = s / len, u1:Number = e / len;
                    var cx0:Number = x0 + (x1 - x0) * u0 + nx * off;
                    var cz0:Number = z0 + (z1 - z0) * u0 + nz * off;
                    var cy0:Number = y0 + (y1 - y0) * u0;
                    var cx1:Number = x0 + (x1 - x0) * u1 + nx * off;
                    var cz1:Number = z0 + (z1 - z0) * u1 + nz * off;
                    var cy1:Number = y0 + (y1 - y0) * u1;
                    // p0(start,-n), p1(end,-n), p2(end,+n), p3(start,+n) -> normal +Y
                    arr.push(cx0 - nx * halfW, cy0, cz0 - nz * halfW);
                    arr.push(cx1 - nx * halfW, cy1, cz1 - nz * halfW);
                    arr.push(cx1 + nx * halfW, cy1, cz1 + nz * halfW);
                    arr.push(cx0 + nx * halfW, cy0, cz0 + nz * halfW);
                    if (arr.length >= MAX_QUADS * 12) return;
                }
                s += solid ? 2.0 : period;
            }
        }

        private function addPaintMesh(posArr:Vector.<Number>, hex:uint, nm:String):void
        {
            var vCount:int = posArr.length / 3;
            if (vCount < 4) return;
            var idx:Vector.<Number> = new Vector.<Number>();
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            for (var v:int = 0; v < vCount; v += 4) {
                idx.push(v, v + 1, v + 2, v, v + 2, v + 3);
                for (var k:int = 0; k < 4; k++) {
                    var base:int = (v + k) * 3;
                    nrm[base] = 0; nrm[base + 1] = 1; nrm[base + 2] = 0;
                }
            }
            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(posArr, 3));
            geo.setAttribute("normal", new BufferAttribute(nrm, 3));
            geo.setIndex(new BufferAttribute(idx, 1));

            var mat:MeshBasicMaterial = new MeshBasicMaterial();
            mat.name = "sh-paint-" + nm;
            mat.color.setHex(hex);
            mat.fog = true;

            var m:Mesh = new Mesh(geo, mat);
            m.name = nm;
            m.castShadow = false;
            m.receiveShadow = false;
            m.frustumCulled = false;
            root.add(m);
        }
    }
}
