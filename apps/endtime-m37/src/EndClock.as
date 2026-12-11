// EndClock -- the broken gold clock ring that orbits the black hole.
//
// Ported from the reference's section 4/5: seven gilded torus arcs, 60 hour
// ticks, 12 Roman numerals (holographic, camera-facing), a frozen second hand
// that tries to advance every 2.4 s and falls back, and 130 tumbling tetrahedral
// shards. The reference draws ticks and shards with InstancedMesh; Stage3D has
// no instancing, so each swarm is ONE merged mesh whose vertices are rewritten
// on the CPU every frame (the nyc-m36 DynMesh pattern). 60 boxes + 130 tetra is
// ~3000 vertices -- negligible next to the 30k particle billboards.
//
// NORMALS UNDER NON-UNIFORM SCALE. The channel has no normalMatrix uniform, so
// the relic vertex shader runs normals through mat3(modelMatrix). That is only
// correct for uniform scale, so per-instance rotation is baked into the merged
// normal buffer on the CPU (rotation-only matrix), and the only scale left in
// modelMatrix is the clock group's uniform collapse shrink.
package
{
    import flash.display.BitmapData;
    import flash.geom.Rectangle;

    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.geometries.BoxGeometry;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.geometries.TorusGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Euler;
    import asaot.three.math.Matrix4;
    import asaot.three.math.Quaternion;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class EndClock
    {
        public var group:Group;          // arcs + ticks + numerals + hand
        public var shards:Mesh;          // tumbling debris (scene root)

        private var _arcs:Array = [];
        private var _arcPhase:Array = [];
        private var _numerals:Array = [];
        private var _numBaseA:Array = [];
        private var _numPhase:Array = [];
        private var _numMesh:Array = [];
        private var _handPivot:Group;

        // merged swarms
        private var _tickMesh:Mesh;
        private var _tickPos:BufferAttribute;
        private var _tickNrm:BufferAttribute;
        private var _tickBaseP:Vector.<Number>;
        private var _tickBaseN:Vector.<Number>;
        private var _tickBaseI:Vector.<Number>;
        private var _tickData:Array = [];

        private var _shardPos:BufferAttribute;
        private var _shardNrm:BufferAttribute;
        private var _shardBaseP:Vector.<Number>;
        private var _shardBaseN:Vector.<Number>;
        private var _shardData:Array = [];

        private static const TICKS:int = 60;
        private static const SHARDS:int = 130;
        private static const TAU:Number = Math.PI * 2;

        // scratch math (allocated once; the per-frame loop must not allocate)
        private var _m:Matrix4 = new Matrix4();
        private var _mr:Matrix4 = new Matrix4();
        private var _q:Quaternion = new Quaternion();
        private var _e:Euler = new Euler();
        private var _p:Vector3 = new Vector3();
        private var _s:Vector3 = new Vector3();
        private var _v:Vector3 = new Vector3();
        private var _one:Vector3 = new Vector3(1, 1, 1);

        public function EndClock(U:Object)
        {
            var relic:ShaderMaterial = this.relicMat(U, 1.0);
            var shardMat:ShaderMaterial = this.relicMat(U, 0.38);

            this.group = new Group();
            this.group.rotation.x = 0.12;
            this.group.rotation.z = -0.08;

            // --- seven broken arcs -----------------------------------------
            var arcDef:Array = [[30, 0.15, 1.5], [30, 1.95, 1.05], [30, 3.35, 1.65],
                                [30, 5.35, 0.75], [28.4, 0.8, 1.9], [28.4, 3.9, 1.4],
                                [31.6, 2.4, 2.2]];
            for (var i:int = 0; i < arcDef.length; i++)
            {
                var r:Number = arcDef[i][0], start:Number = arcDef[i][1], len:Number = arcDef[i][2];
                var am:Mesh = new Mesh(new TorusGeometry(r, 0.07, 10, 180, len), relic);
                am.rotation.x = -Math.PI / 2;
                am.rotation.z = start;
                this.group.add(am);
                _arcs.push(am);
                _arcPhase.push(i * 1.7);
            }

            // --- 60 ticks (merged) -----------------------------------------
            var box:BoxGeometry = new BoxGeometry(1, 1, 1);
            _tickBaseP = Vector.<Number>(box.getAttribute("position").array);
            _tickBaseN = Vector.<Number>(box.getAttribute("normal").array);
            _tickBaseI = Vector.<Number>(box.getIndex().array);
            var tv:int = _tickBaseP.length / 3;
            var tp:Vector.<Number> = new Vector.<Number>(TICKS * tv * 3, true);
            var tn:Vector.<Number> = new Vector.<Number>(TICKS * tv * 3, true);
            var ti:Vector.<Number> = new Vector.<Number>(TICKS * _tickBaseI.length, true);
            for (i = 0; i < TICKS; i++)
            {
                var major:Boolean = (i % 5 == 0);
                _tickData.push({ a: i / 60 * TAU, major: major, phase: Math.random() * TAU, h: Math.random() });
                for (var k:int = 0; k < _tickBaseI.length; k++)
                    ti[i * _tickBaseI.length + k] = _tickBaseI[k] + i * tv;
            }
            var tg:BufferGeometry = new BufferGeometry();
            _tickPos = new BufferAttribute(tp, 3);
            _tickNrm = new BufferAttribute(tn, 3);
            tg.setAttribute("position", _tickPos);
            tg.setAttribute("normal", _tickNrm);
            tg.setIndex(new BufferAttribute(ti, 1));
            _tickMesh = new Mesh(tg, relic);
            _tickMesh.frustumCulled = false;
            this.group.add(_tickMesh);

            // --- 12 Roman numerals -----------------------------------------
            var roman:Array = ["XII", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI"];
            for (i = 0; i < 12; i++)
            {
                var a:Number = Math.PI / 2 - i / 12 * TAU;
                var holder:Group = new Group();
                holder.rotation.y = a;
                var nm:ShaderMaterial = new ShaderMaterial();
                nm.vertexShader = EndShaders.WORLD_VS;
                nm.fragmentShader = EndShaders.NUMERAL_FS;
                nm.transparent = true;
                nm.depthWrite = false;
                nm.side = Material.DoubleSide;
                nm.toneMapped = false;
                nm.uniforms = { uMap: { value: new Texture(numeralTile(roman[i])) },
                                uCollapse: U.uCollapse };
                var plane:Mesh = new Mesh(new PlaneGeometry(2.7, 2.7), nm);
                plane.position.set(26.6, 0, 0);
                plane.renderOrder = 5;
                holder.add(plane);
                this.group.add(holder);
                _numerals.push(holder);
                _numBaseA.push(a);
                _numPhase.push(i * 0.9);
                _numMesh.push(plane);
            }

            // --- frozen second hand ----------------------------------------
            var handMat:ShaderMaterial = new ShaderMaterial();
            handMat.vertexShader = EndShaders.WORLD_VS;
            handMat.fragmentShader = EndShaders.HAND_FS;
            handMat.transparent = true;
            handMat.depthWrite = false;
            handMat.side = Material.DoubleSide;
            handMat.toneMapped = false;
            handMat.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse };
            _handPivot = new Group();
            var hand:Mesh = new Mesh(new PlaneGeometry(0.72, 28, 1, 24), handMat);
            hand.position.y = 14;
            hand.rotation.x = -Math.PI / 2;
            hand.renderOrder = 5;
            _handPivot.add(hand);
            this.group.add(_handPivot);

            // --- 130 tumbling shards (merged, scene root) ------------------
            this.buildShardBase();
            var sv:int = _shardBaseP.length / 3;
            var sp:Vector.<Number> = new Vector.<Number>(SHARDS * sv * 3, true);
            var sn:Vector.<Number> = new Vector.<Number>(SHARDS * sv * 3, true);
            var si:Vector.<Number> = new Vector.<Number>(SHARDS * 12, true);
            for (i = 0; i < SHARDS; i++)
            {
                var rr:Number = 36 + Math.random() * 26;
                _shardData.push({ r: rr, a: Math.random() * TAU, incl: (Math.random() - 0.5) * 0.35,
                    speed: 9 / Math.pow(rr, 1.5), s: 0.22 + Math.random() * 0.85,
                    tx: Math.random() * TAU, ty: Math.random() * TAU,
                    ts: (Math.random() - 0.5) * 0.8, phase: Math.random() * TAU });
                // tetra base index is 0..11 sequential
                for (k = 0; k < 12; k++) si[i * 12 + k] = k + i * sv;
            }
            var sg:BufferGeometry = new BufferGeometry();
            _shardPos = new BufferAttribute(sp, 3);
            _shardNrm = new BufferAttribute(sn, 3);
            sg.setAttribute("position", _shardPos);
            sg.setAttribute("normal", _shardNrm);
            sg.setIndex(new BufferAttribute(si, 1));
            this.shards = new Mesh(sg, shardMat);
            this.shards.frustumCulled = false;

            this.updateInstances(0, 0);
        }

        private function relicMat(U:Object, boost:Number):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.vertexShader = EndShaders.WORLD_VS;
            m.fragmentShader = EndShaders.RELIC_FS;
            m.toneMapped = false;
            m.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse, uBoost: { value: boost } };
            return m;
        }

        // A tetrahedron with flat face normals (12 verts, 12 indices), jittered
        // like the reference's TetrahedronGeometry(1,0) vertex scramble.
        private function buildShardBase():void
        {
            var v:Array = [[1, 1, 1], [-1, -1, 1], [-1, 1, -1], [1, -1, -1]];
            var faces:Array = [[0, 1, 2], [0, 3, 1], [0, 2, 3], [1, 3, 2]];
            var p:Vector.<Number> = new Vector.<Number>(36, true);
            var n:Vector.<Number> = new Vector.<Number>(36, true);
            var vi:int = 0;
            for (var f:int = 0; f < 4; f++)
            {
                var a:Array = v[faces[f][0]], b:Array = v[faces[f][1]], c:Array = v[faces[f][2]];
                var ux:Number = b[0] - a[0], uy:Number = b[1] - a[1], uz:Number = b[2] - a[2];
                var wx:Number = c[0] - a[0], wy:Number = c[1] - a[1], wz:Number = c[2] - a[2];
                var nx:Number = uy * wz - uz * wy, ny:Number = uz * wx - ux * wz, nz:Number = ux * wy - uy * wx;
                var il:Number = 1 / Math.sqrt(nx * nx + ny * ny + nz * nz);
                nx *= il; ny *= il; nz *= il;
                var tri:Array = [a, b, c];
                for (var t:int = 0; t < 3; t++)
                {
                    var jt:Number = 0.7 + Math.random() * 0.6;
                    p[vi * 3] = tri[t][0] * jt; p[vi * 3 + 1] = tri[t][1] * jt; p[vi * 3 + 2] = tri[t][2] * jt;
                    n[vi * 3] = nx; n[vi * 3 + 1] = ny; n[vi * 3 + 2] = nz;
                    vi++;
                }
            }
            _shardBaseP = p;
            _shardBaseN = n;
        }

        // Roman numerals are only I / V / X, so they are drawn as gilded line
        // strokes (font-independent -- no CJK/serif font dependency, and the
        // bloom pass supplies the glow the reference fakes with shadowBlur).
        private function numeralTile(text:String):BitmapData
        {
            var bmp:BitmapData = new BitmapData(256, 256, true, 0x00000000);
            var n:int = text.length;
            var cw:Number = 64;                       // per-character cell
            var x0:Number = 128 - n * cw / 2;
            for (var i:int = 0; i < n; i++)
            {
                var ch:String = text.charAt(i);
                var cx:Number = x0 + i * cw + cw / 2;
                var top:Number = 70, bot:Number = 186, half:Number = 22;
                if (ch == "I")
                {
                    stroke(bmp, cx, top, cx, bot, 12);
                    stroke(bmp, cx - 14, top, cx + 14, top, 8);
                    stroke(bmp, cx - 14, bot, cx + 14, bot, 8);
                }
                else if (ch == "V")
                {
                    stroke(bmp, cx - half, top, cx, bot, 12);
                    stroke(bmp, cx + half, top, cx, bot, 12);
                }
                else if (ch == "X")
                {
                    stroke(bmp, cx - half, top, cx + half, bot, 12);
                    stroke(bmp, cx + half, top, cx - half, bot, 12);
                }
            }
            return bmp;
        }

        // Thick line by stepping squares along the segment; a faint wide pass
        // first reads as a glow halo under the crisp gold core.
        private function stroke(bmp:BitmapData, x0:Number, y0:Number, x1:Number, y1:Number, w:Number):void
        {
            var dx:Number = x1 - x0, dy:Number = y1 - y0;
            var len:Number = Math.sqrt(dx * dx + dy * dy);
            var steps:int = int(len / 2) + 1;
            var glow:int = w + 8;
            for (var s:int = 0; s <= steps; s++)
            {
                var t:Number = s / steps;
                var x:Number = x0 + dx * t, y:Number = y0 + dy * t;
                bmp.fillRect(new Rectangle(x - glow / 2, y - glow / 2, glow, glow), 0x33ffb347);
            }
            for (s = 0; s <= steps; s++)
            {
                t = s / steps;
                x = x0 + dx * t; y = y0 + dy * t;
                bmp.fillRect(new Rectangle(x - w / 2, y - w / 2, w, w), 0xffffd9a0);
            }
        }

        // Per-frame CPU rewrite of both merged swarms (local space for ticks --
        // they ride the clock group; world space for shards).
        public function updateInstances(t:Number, collapse:Number):void
        {
            var i:int, j:int, d:Object;
            var tv:int = _tickBaseP.length / 3;
            var tp:Vector.<Number> = _tickPos.array;
            var tn:Vector.<Number> = _tickNrm.array;
            for (i = 0; i < TICKS; i++)
            {
                d = _tickData[i];
                var drift:Number = Math.sin(t * 0.3 + d.phase) * 0.25;
                var fall:Number = collapse * collapse * (4 + d.h * 10);
                var r:Number = 30 + drift - fall;
                _p.set(Math.cos(d.a) * r, Math.sin(t * 0.4 + d.phase) * 0.15 + collapse * (d.h - 0.5) * 6, Math.sin(d.a) * r);
                _e.set(collapse * d.h * 2.0, -d.a, collapse * (d.h - 0.5) * 1.5);
                var L:Number = d.major ? 1.7 : 0.9, W:Number = d.major ? 0.18 : 0.10, H:Number = d.major ? 0.09 : 0.06;
                _s.set(L, H, W);
                _q.setFromEuler(_e);
                _m.compose(_p, _q, _s);
                _mr.makeRotationFromEuler(_e);
                var ob:int = i * tv * 3;
                for (j = 0; j < tv; j++)
                {
                    _v.set(_tickBaseP[j * 3], _tickBaseP[j * 3 + 1], _tickBaseP[j * 3 + 2]).applyMatrix4(_m);
                    tp[ob + j * 3] = _v.x; tp[ob + j * 3 + 1] = _v.y; tp[ob + j * 3 + 2] = _v.z;
                    _v.set(_tickBaseN[j * 3], _tickBaseN[j * 3 + 1], _tickBaseN[j * 3 + 2]).transformDirection(_mr);
                    tn[ob + j * 3] = _v.x; tn[ob + j * 3 + 1] = _v.y; tn[ob + j * 3 + 2] = _v.z;
                }
            }
            _tickPos.needsUpdate = true;
            _tickNrm.needsUpdate = true;

            var sv:int = _shardBaseP.length / 3;
            var sp:Vector.<Number> = _shardPos.array;
            var sn:Vector.<Number> = _shardNrm.array;
            for (i = 0; i < SHARDS; i++)
            {
                d = _shardData[i];
                var a2:Number = d.a + t * d.speed * (1 + collapse * 5);
                var rr:Number = d.r - collapse * collapse * (d.r - 12);
                _p.set(Math.cos(a2) * rr, Math.sin(a2 * 2 + d.phase) * rr * 0.06 + d.incl * 8 * (1 - collapse), Math.sin(a2) * rr);
                _e.set(d.tx + t * d.ts, d.ty + t * d.ts * 0.7, d.phase);
                var sc:Number = d.s * (1 - collapse * 0.4);
                _s.set(sc, sc, sc);
                _q.setFromEuler(_e);
                _m.compose(_p, _q, _s);
                _mr.makeRotationFromEuler(_e);
                ob = i * sv * 3;
                for (j = 0; j < sv; j++)
                {
                    _v.set(_shardBaseP[j * 3], _shardBaseP[j * 3 + 1], _shardBaseP[j * 3 + 2]).applyMatrix4(_m);
                    sp[ob + j * 3] = _v.x; sp[ob + j * 3 + 1] = _v.y; sp[ob + j * 3 + 2] = _v.z;
                    _v.set(_shardBaseN[j * 3], _shardBaseN[j * 3 + 1], _shardBaseN[j * 3 + 2]).transformDirection(_mr);
                    sn[ob + j * 3] = _v.x; sn[ob + j * 3 + 1] = _v.y; sn[ob + j * 3 + 2] = _v.z;
                }
            }
            _shardPos.needsUpdate = true;
            _shardNrm.needsUpdate = true;
        }

        // clockGroup spin/shrink, arc bob, numeral billboard, frozen hand.
        public function update(t:Number, dt:Number, collapse:Number, handSpasm:Number,
                               camX:Number, camY:Number, camZ:Number):void
        {
            this.group.rotation.y += dt * (0.02 + collapse * 1.3);
            var cs:Number = 1 - collapse * 0.42;
            this.group.scale.set(cs, cs, cs);

            for (var i:int = 0; i < _arcs.length; i++)
            {
                var am:Mesh = _arcs[i];
                am.rotation.z += dt * 0.004 * (i % 2 ? 1 : -1);
                am.position.y = Math.sin(t * 0.25 + _arcPhase[i]) * 0.3 + collapse * Math.sin(t * 2 + i) * 1.5;
            }
            for (i = 0; i < _numerals.length; i++)
            {
                var holder:Group = _numerals[i];
                holder.rotation.y = _numBaseA[i] + Math.sin(t * 0.2 + _numPhase[i]) * 0.015 + collapse * Math.sin(t * 1.5 + i) * 0.3;
                holder.position.y = Math.sin(t * 0.3 + _numPhase[i]) * 0.2 + collapse * (Math.sin(i * 2.3) * 4);
                _numMesh[i].lookAt(camX, camY, camZ);
            }

            // frozen second hand: net displacement ~0 over each 2.4 s period
            var period:Number = 2.4;
            var ph:Number = (t % period) / period;
            var rise:Number = smoothstep(0, 0.14, ph);
            var fall:Number = smoothstep(0.16, 0.55, ph);
            var attempt:Number = rise * 0.062 - fall * 0.058 + handSpasm * Math.sin(t * 40) * 0.02;
            if (collapse > 0.5) _handPivot.rotation.y += dt * collapse * collapse * 14;
            else _handPivot.rotation.y = 0.9 + attempt + Math.floor(t / period) * 0.004;

            this.updateInstances(t, collapse);
        }

        private static function smoothstep(a:Number, b:Number, x:Number):Number
        {
            var t:Number = (x - a) / (b - a);
            if (t < 0) t = 0; else if (t > 1) t = 1;
            return t * t * (3 - 2 * t);
        }
    }
}