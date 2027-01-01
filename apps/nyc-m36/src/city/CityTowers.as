// CityTowers -- batch 44: TOWERS slabs + roofs and surveyed facade shells.
//
// Source fidelity: towers-v2's 613 TOWERS records are merged into surveyedBuckets by
// the reference's own buildings.js:375-435 towerRecords() path (exact polygon overhang
// offsets, party walls and footprint boxes, facade style 0..5 and seeds). Rather than
// re-implementing earcut + polygon offset in AS3 (and drifting from towerRecords), we
// bake the resulting createBuildingFootprints meshes directly from the pinned
// slop-newyork@3c90d3d scene into sbStyles[0..5] (attributes box + facadeWall mapped
// 1:1 to批 42 aBox/aWall and material facadeStyleMaterial) and TowerRoofs PBR buckets
// (all 8 roof shapes minus skillion handled per reference buildTowerRoofs). This also
// carries LANDMARK_RESERVE / landmarkColliders / PARK_MODELS exclusions already applied.
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.geometries.BoxGeometry;

    public class CityTowers
    {
        // mode 0: surveyed walls (position, normal, aBox, aWall)
        // mode 1: surf PBR (position, normal, uv, aSurfC, aSurfM)
        // mode 2: simple (position, normal, uv if present)
        // mode 3: shop storefront (position, normal, aShopWall, aShop)
        public static function makeChunkGeo(c:Object, mode:int):BufferGeometry
        {
            var p:Vector.<Number> = c.p as Vector.<Number>;
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(p, 3));
            g.setAttribute("normal", new BufferAttribute(c.n as Vector.<Number>, 3));
            if (mode == 0) {
                g.setAttribute("aBox", new BufferAttribute(c.w1 as Vector.<Number>, 4));
                g.setAttribute("aWall", new BufferAttribute(c.w2 as Vector.<Number>, 4));
                if (g.getAttribute("uv") == null) {
                    var nArr:Vector.<Number> = c.n as Vector.<Number>;
                    var nv0:int = int(p.length / 3);
                    var uv0:Vector.<Number> = new Vector.<Number>(nv0 * 2, true);
                    for (var vi:int = 0; vi < nv0; vi++) {
                        var nx:Number = Math.abs(Number(nArr[vi * 3]));
                        uv0[vi * 2] = (nx > 0.6 ? Number(p[vi * 3 + 2]) : Number(p[vi * 3])) * 0.25;
                        uv0[vi * 2 + 1] = Number(p[vi * 3 + 1]) * 0.25;
                    }
                    g.setAttribute("uv", new BufferAttribute(uv0, 2));
                }
            } else if (mode == 1) {
                if (c.uv != null) g.setAttribute("uv", new BufferAttribute(c.uv as Vector.<Number>, 2));
                g.setAttribute("aSurfC", new BufferAttribute(c.c as Vector.<Number>, 4));
                g.setAttribute("aSurfM", new BufferAttribute(c.m as Vector.<Number>, 4));
            } else if (mode == 4) {
                // position + normal + index only (material PBR params ride as uniforms).
            } else if (mode == 2) {
                var nv:int = int(p.length / 3);
                g.setAttribute("uv", new BufferAttribute(c.uv != null ? c.uv as Vector.<Number> : new Vector.<Number>(nv * 2, true), 2));
            } else if (mode == 3) {
                g.setAttribute("aShopWall", new BufferAttribute(c.w1 as Vector.<Number>, 4));
                g.setAttribute("aShop", new BufferAttribute(c.w2 as Vector.<Number>, 4));
                if (g.getAttribute("uv") == null) {
                    var nA:Vector.<Number> = c.n as Vector.<Number>;
                    var nv3:int = int(p.length / 3);
                    var uv3:Vector.<Number> = new Vector.<Number>(nv3 * 2, true);
                    for (var vi3:int = 0; vi3 < nv3; vi3++) {
                        var nx3:Number = Math.abs(Number(nA[vi3 * 3]));
                        uv3[vi3 * 2] = (nx3 > 0.6 ? Number(p[vi3 * 3 + 2]) : Number(p[vi3 * 3])) * 0.25;
                        uv3[vi3 * 2 + 1] = Number(p[vi3 * 3 + 1]) * 0.25;
                    }
                    g.setAttribute("uv", new BufferAttribute(uv3, 2));
                }
            }
            g.setIndex(new BufferAttribute(c.i as Vector.<Number>, 1));
            g.computeBoundingSphere();
            return g;
        }

        public static function buildWalls(parent:Group, bdf:Object, cull:Array):String
        {
            var sbStyles:Array = bdf["sbStyles"] as Array;
            var chunkCount:int = 0, vertTotal:int = 0, triTotal:int = 0;
            for (var s:int = 0; s < 6; s++) {
                var list:Array = sbStyles[s] as Array;
                var mat:Material = NycFacadeMaterials.facadeStyleMaterial(s);
                for (var i:int = 0; i < list.length; i++) {
                    var c:Object = list[i];
                    var g:BufferGeometry = makeChunkGeo(c, 0);
                    var mesh:Mesh = new Mesh(g, mat);
                    mesh.name = "b44-tower-wall-s" + s + "#" + i;
                    mesh.castShadow = true;
                    mesh.receiveShadow = true;
                    mesh.frustumCulled = false;
                    parent.add(mesh);
                    pushCull(cull, mesh, c.bb as Array, 16000.0);
                    chunkCount++;
                    vertTotal += int((c.p as Vector.<Number>).length / 3);
                    triTotal += int((c.i as Vector.<Number>).length / 3);
                    releaseChunk(c);
                }
            }
            // TowerRoofs: 8 shape materials baked into spatial PBR buckets.
            var tr:Array = bdf["towerRoofs"] as Array;
            for (var t:int = 0; t < tr.length; t++) {
                var tc:Object = tr[t];
                var trMat:Material = NycB44Shaders.staticPbrUniformMat(tc.c as Array, tc.m as Array);
                var tg:BufferGeometry = makeChunkGeo(tc, 4);
                var tm:Mesh = new Mesh(tg, trMat);
                tm.name = "b44-tower-roof#" + t;
                tm.castShadow = false;
                tm.receiveShadow = true;
                tm.frustumCulled = false;
                parent.add(tm);
                pushCull(cull, tm, tc.bb as Array, 16000.0);
                chunkCount++;
                triTotal += int((tc.i as Vector.<Number>).length / 3);
                releaseChunk(tc);
            }
            return "tower/surveyed wall chunks " + chunkCount + " (" + vertTotal + " wall verts, " + triTotal + " tris incl roofs)";
        }

        // Reference boxLocal twins (landmarks.js:105-108, 641): 2 surviving axis-aligned boxes.
        public static function buildLandmarkBoxes(parent:Group, bdf:Object, cull:Array):void
        {
            var xfs:Array = bdf["lmBoxXf"] as Array;
            var attrs:Array = bdf["lmBoxAttr"] as Array;
            // marble -> style 5 limestone, silver curtain -> style 2 glass curtain, bronze -> style 4 bronze-ish.
            var styleMap:Array = [5, 2, 4];
            for (var k:int = 0; k < 3; k++) {
                var xf:Vector.<Number> = xfs[k] as Vector.<Number>;
                var at:Vector.<Number> = attrs[k] as Vector.<Number>;
                if (xf == null || at == null) continue;
                var n:int = int(xf.length / 4);
                if (n <= 0) continue;
                var mat:Material = NycFacadeMaterials.facadeBoxMaterial(int(styleMap[k]));
                for (var i:int = 0; i < n; i++) {
                    var px:Number = xf[i * 4], py:Number = xf[i * 4 + 1], pz:Number = xf[i * 4 + 2];
                    var w:Number = at[i * 4], h:Number = at[i * 4 + 1], d:Number = at[i * 4 + 2], seedB:Number = at[i * 4 + 3];
                    var boxG:BoxGeometry = new BoxGeometry(1, 1, 1);
                    var posBA:BufferAttribute = boxG.getAttribute("position") as BufferAttribute;
                    var cnt:int = posBA.count;
                    var wpArr:Vector.<Number> = new Vector.<Number>(cnt * 3, true);
                    var boxArr:Vector.<Number> = new Vector.<Number>(cnt * 4, true);
                    for (var v:int = 0; v < cnt; v++) {
                        // boxLocal shader needs localPos in [-0.5, 0.5] and aBox = (w, h, d, seed);
                        // world placement comes from mesh position/scale (unrotated facade boxes).
                        wpArr[v * 3] = posBA.getX(v);
                        wpArr[v * 3 + 1] = posBA.getY(v);
                        wpArr[v * 3 + 2] = posBA.getZ(v);
                        boxArr[v * 4] = w; boxArr[v * 4 + 1] = h; boxArr[v * 4 + 2] = d; boxArr[v * 4 + 3] = seedB;
                    }
                    var g:BufferGeometry = new BufferGeometry();
                    g.setAttribute("position", new BufferAttribute(wpArr, 3));
                    g.setAttribute("normal", new BufferAttribute((posBA.array as Vector.<Number>).slice(), 3));
                    g.setAttribute("uv", boxG.getAttribute("uv"));
                    g.setAttribute("aBox", new BufferAttribute(boxArr, 4));
                    g.setAttribute("aWall", new BufferAttribute(new Vector.<Number>(cnt * 4, true), 4));
                    g.setIndex(boxG.getIndex() as BufferAttribute);
                    g.computeBoundingSphere();
                    var m:Mesh = new Mesh(g, mat);
                    m.position.set(px, py, pz);
                    m.scale.set(w, h, d);
                    m.updateMatrix();
                    m.name = "b44-lm-box-" + k + "#" + i;
                    m.castShadow = true;
                    m.frustumCulled = false;
                    parent.add(m);
                    pushCull(cull, m, [px - w, py - h, pz - d, px + w, py + h, pz + d], 20000.0);
                }
            }
        }

        public static function pushCull(cull:Array, m:Mesh, bb:Array, lim:Number):void
        {
            if (bb == null || bb.length < 6) { cull.push({ m: m, x0: -1e5, y0: -100, z0: -1e5, x1: 1e5, y1: 500, z1: 1e5, lim: lim }); return; }
            cull.push({ m: m, x0: Number(bb[0]), y0: Number(bb[1]), z0: Number(bb[2]),
                        x1: Number(bb[3]), y1: Number(bb[4]), z1: Number(bb[5]), lim: lim });
        }

        public static function releaseChunk(c:Object):void
        {
            // BufferAttribute retains the Vector references; dropping Object properties
            // lets BDF array wrappers be GC'd and avoids a second owner holding chunks alive.
            c.p = null; c.n = null; c.i = null; c.uv = null;
            c.w1 = null; c.w2 = null; c.c = null; c.m = null; c.mode = null; c.bb = null;
        }
    }
}
