// ShDrones.as -- 500-drone night formation show over the Huangpu River.
//
// Four Shanghai signature formations crossfaded smoothly with organic per-drone stagger:
//   0 double helix light column   1 five-petal white magnolia bloom (Shanghai city flower)
//   2 Oriental Pearl phantom      3 Lujiazui skyline & five-pointed star
//
// Rendered as ONE DynMesh (instanced boxes, per-instance HDR color iColor via colorAt) -> 1 draw call,
// mirrored through CityNative instanced unlit channel (never touches AGAL).

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.objects.Group;

    public class ShDrones
    {
        public static const COUNT:int = 500;
        public var root:Group = new Group();

        // Formation anchor above Huangpu River (north-west of Oriental Pearl, in view 0/1 sightlines)
        public var centerX:Number = 420.0;
        public var centerY:Number = 392.0;
        public var centerZ:Number = 40.0;

        private var _mesh:DynMesh = null;
        private var _formations:Array = [];   // Array of Vector.<Number> (COUNT*3 local xyz)
        private var _colors:Array = [];       // Array of Vector.<Number> (COUNT*3 linear HDR rgb)
        private var _px:Vector.<Number> = new Vector.<Number>(COUNT, true);
        private var _py:Vector.<Number> = new Vector.<Number>(COUNT, true);
        private var _pz:Vector.<Number> = new Vector.<Number>(COUNT, true);
        private var _phase:Vector.<Number> = new Vector.<Number>(COUNT, true);
        private var _speedK:Vector.<Number> = new Vector.<Number>(COUNT, true);
        private var _on:Boolean = true;
        private var _blend:Number = 1.0;      // 0 = landed/hidden, 1 = full show
        private var _formTime:Number = 0.0;
        private var _elapsed:Number = 0.0;

        public function ShDrones()
        {
            root.name = "shanghai-drones";
            var m:MeshBasicMaterial = new MeshBasicMaterial();
            m.name = "drone-led";
            m.color.setHex(0xffffff);
            m.fog = false;
            m.map = CityTextures.glowOrb();
            m.transparent = true;
            m.blending = Material.AdditiveBlending;
            m.depthWrite = false;
            m.side = Material.DoubleSide;
            _mesh = new DynMesh(COUNT, m, "drone-points", DynMesh.SHAPE_QUAD);
            _mesh.mesh.renderOrder = 6;
            _mesh.mesh.castShadow = false;
            _mesh.mesh.receiveShadow = false;
            _mesh.mesh.frustumCulled = false;
            root.add(_mesh.mesh);

            buildFormations();
            for (var i:int = 0; i < COUNT; i++) {
                _phase[i] = (i * 0.6180339) % 1.0 * 6.28318;
                _speedK[i] = 1.6 + ((i * 37) % 100) * 0.014;
                // Start positions already at formation 0
                var f:Vector.<Number> = _formations[0] as Vector.<Number>;
                _px[i] = centerX + f[i * 3];
                _py[i] = centerY + f[i * 3 + 1];
                _pz[i] = centerZ + f[i * 3 + 2];
            }
        }

        public function get isOn():Boolean { return _on; }
        public function currentFormation():int { return int(_formTime / 15.0) % 4; }

        public function setOn(v:Boolean):void
        {
            _on = v;
            // Immediate show/hide: never leave hundreds of bright cubes hovering over the river
            // during a multi-second river-takeoff blend (also keeps preset 3 rain river clean).
            _blend = v ? 1.0 : 0.0;
            root.visible = v;
        }

        private static function pushP(arr:Vector.<Number>, x:Number, y:Number, z:Number):void
        {
            arr.push(x, y, z);
        }

        private static function pushC(arr:Vector.<Number>, r:Number, g:Number, b:Number):void
        {
            arr.push(r, g, b);
        }

        // Place point on Fibonacci sphere surface (unit sphere direction from k/n)
        private static function fibDir(k:int, n:int, out:Array):void
        {
            var ga:Number = 2.39996323;
            var y:Number = 1.0 - (2.0 * (k + 0.5) / n);
            var r:Number = Math.sqrt(Math.max(0.0, 1.0 - y * y));
            var th:Number = ga * k;
            out[0] = r * Math.cos(th);
            out[1] = y;
            out[2] = r * Math.sin(th);
        }

        private function buildFormations():void
        {
            // ---- F0: Double helix + base ring (cyan / sapphire / gold)
            var p0:Vector.<Number> = new Vector.<Number>();
            var c0:Vector.<Number> = new Vector.<Number>();
            for (var i:int = 0; i < 220; i++) {
                var t:Number = i / 219.0;
                var a:Number = t * 6.28318 * 2.2;
                pushP(p0, Math.cos(a) * 54.0, -64.0 + t * 128.0, Math.sin(a) * 54.0);
                pushC(c0, 0.2 + t * 1.2, 1.5 - t * 0.6, 2.8);
            }
            for (var j:int = 0; j < 220; j++) {
                var t2:Number = j / 219.0;
                var a2:Number = t2 * 6.28318 * 2.2 + Math.PI;
                pushP(p0, Math.cos(a2) * 54.0, -64.0 + t2 * 128.0, Math.sin(a2) * 54.0);
                pushC(c0, 2.6, 1.2 + t2 * 1.1, 0.25);
            }
            for (var r0:int = 0; r0 < 60; r0++) {
                var ar:Number = r0 / 60.0 * 6.28318;
                pushP(p0, Math.cos(ar) * 74.0, -66.0, Math.sin(ar) * 74.0);
                pushC(c0, 2.4, 0.4, 1.8);
            }
            _formations.push(p0); _colors.push(c0);

            // ---- F1: Five-petal white magnolia bloom, tilted 38 deg toward viewers
            var p1:Vector.<Number> = new Vector.<Number>();
            var c1:Vector.<Number> = new Vector.<Number>();
            var tilt:Number = 0.62; // rad around X -> flower face tilts toward ground viewers
            var ct:Number = Math.cos(tilt), st:Number = Math.sin(tilt);
            for (var petal:int = 0; petal < 5; petal++) {
                var pa:Number = petal / 5.0 * 6.28318 - Math.PI * 0.5;
                for (var q:int = 0; q < 88; q++) {
                    // Map q to (u along petal [0..1], v across petal [-1..1]) on a golden-ish grid
                    var u:Number = ((q * 13) % 88) / 87.0;
                    var v:Number = ((q * 29 + petal * 7) % 88) / 87.0 * 2.0 - 1.0;
                    var rr:Number = 18.0 + u * 96.0;
                    var spread:Number = (0.14 + u * 0.34) * (1.0 - u * 0.45);
                    var ang:Number = pa + v * spread;
                    var lx:Number = Math.cos(ang) * rr;
                    var lz0:Number = Math.sin(ang) * rr;
                    var ly:Number = Math.sin(u * Math.PI) * 20.0 + u * u * 12.0 - v * v * 7.0 * u;
                    // Rotate around X by tilt
                    var ry:Number = ly * ct - lz0 * st;
                    var rz:Number = ly * st + lz0 * ct;
                    pushP(p1, lx, ry, rz);
                    // Cream-white petals with soft pink-magenta tips
                    pushC(c1, 2.4 - u * 0.2, 1.9 - u * 0.9, 2.0 + u * 0.7);
                }
            }
            for (var stam:int = 0; stam < 60; stam++) {
                var sa:Number = stam / 60.0 * 6.28318;
                var sr:Number = 5.0 + (stam % 4) * 4.5;
                var sh:Number = 14.0 + (stam % 6) * 6.5;
                var sx0:Number = Math.cos(sa) * sr, sy0:Number = sh, sz0:Number = Math.sin(sa) * sr;
                pushP(p1, sx0, sy0 * ct - sz0 * st, sy0 * st + sz0 * ct);
                pushC(c1, 3.0, 2.0, 0.4);
            }
            _formations.push(p1); _colors.push(c1);

            // ---- F2: Oriental Pearl phantom (3 spheres + columns + tripod legs)
            var p2:Vector.<Number> = new Vector.<Number>();
            var c2:Vector.<Number> = new Vector.<Number>();
            var tmp:Array = [0, 0, 0];
            var k:int = 0;
            for (k = 0; k < 120; k++) {
                fibDir(k, 120, tmp);
                pushP(p2, tmp[0] * 30.0, -38.0 + tmp[1] * 30.0, tmp[2] * 30.0);
                pushC(c2, 2.8, 0.25, 1.1);
            }
            for (k = 0; k < 150; k++) {
                fibDir(k, 150, tmp);
                pushP(p2, tmp[0] * 36.0, 46.0 + tmp[1] * 36.0, tmp[2] * 36.0);
                pushC(c2, 2.8, 0.3, 1.2);
            }
            for (k = 0; k < 50; k++) {
                fibDir(k, 50, tmp);
                pushP(p2, tmp[0] * 15.0, 108.0 + tmp[1] * 15.0, tmp[2] * 15.0);
                pushC(c2, 3.0, 0.5, 0.5);
            }
            for (k = 0; k < 180; k++) {
                var seg:int = k % 3;
                var t3:Number = (k / 3) / 59.0;
                if (t3 > 1.0) t3 = 1.0;
                var ang3:Number = seg * 2.0944;
                if (k < 108) {
                    // Central shaft & legs
                    var radL:Number = (k % 2 == 0) ? (18.0 * (1.0 - t3) + 5.0) : 4.5;
                    pushP(p2, Math.cos(ang3) * radL, -92.0 + t3 * 104.0, Math.sin(ang3) * radL);
                } else {
                    // Upper spire
                    pushP(p2, Math.cos(ang3) * 2.0, 122.0 + ((k - 108) / 72.0) * 32.0, Math.sin(ang3) * 2.0);
                }
                pushC(c2, 2.4, 1.9, 0.5);
            }
            _formations.push(p2); _colors.push(c2);

            // ---- F3: Lujiazui skyline silhouette + five-pointed star above (China red + gold)
            var p3:Vector.<Number> = new Vector.<Number>();
            var c3:Vector.<Number> = new Vector.<Number>();
            var bldHs:Array = [38, 56, 72, 95, 132, 108, 86, 62, 78, 50, 34];
            for (var bi:int = 0; bi < 11; bi++) {
                var bx:Number = (bi - 5) * 28.0;
                var bh:Number = bldHs[bi];
                for (var e:int = 0; e < 32; e++) {
                    // 16 points per vertical edge + cross floors
                    var tt:Number = (e % 16) / 15.0;
                    var ox:Number = (e < 16) ? -12.0 : 12.0;
                    pushP(p3, bx + ox, -78.0 + tt * bh, (bi % 3 - 1) * 10.0);
                    pushC(c3, 2.6, 0.35 + tt * 0.25, 0.12);
                }
            }
            // 140 points on 5-point star perimeter (10-vertex star polygon subdivided 14x)
            var verts:Array = [];
            for (var sv:int = 0; sv < 10; sv++) {
                var va:Number = -Math.PI * 0.5 + sv * Math.PI / 5.0;
                var vr:Number = (sv % 2 == 0) ? 44.0 : 18.0;
                verts.push([Math.cos(va) * vr, Math.sin(va) * vr]);
            }
            for (var sp:int = 0; sp < 140; sp++) {
                var seg10:int = int(sp / 14);
                var edge:int = seg10 % 10;
                var ft:Number = (sp % 14) / 14.0;
                var v0:Array = verts[edge], v1:Array = verts[(edge + 1) % 10];
                pushP(p3, v0[0] + (v1[0] - v0[0]) * ft, 104.0 + v0[1] + (v1[1] - v0[1]) * ft, 0.0);
                pushC(c3, 3.2, 2.2, 0.35);
            }
            // 8 bright core points -> exact 352 + 140 + 8 = 500 = COUNT (was 492 -> Vector OOB at t >= 45 s)
            for (var sc:int = 0; sc < 8; sc++) {
                var sa0:Number = sc * 0.78539816;
                pushP(p3, Math.cos(sa0) * 7.0, 104.0 + Math.sin(sa0) * 7.0, 0.0);
                pushC(c3, 3.4, 2.5, 0.5);
            }
            _formations.push(p3); _colors.push(c3);
        }

        private function lerpAngle(a:Number, b:Number, k:Number):Number
        {
            var d:Number = b - a;
            while (d > Math.PI) d -= 6.283185307;
            while (d < -Math.PI) d += 6.283185307;
            return a + d * k;
        }

        public function update(dt:Number, nightFactor:Number, camX:Number = 0, camY:Number = 300, camZ:Number = 0):void
        {
            _elapsed += dt;
            if (_on) {
                _blend += (1.0 - _blend) * Math.min(1.0, dt * 0.55) + dt * 0.06;
                if (_blend > 1.0) _blend = 1.0;
                _formTime += dt;
            } else {
                _blend *= Math.max(0.0, 1.0 - dt * 1.1);
                if (_blend < 0.002) _blend = 0.0;
            }
            root.visible = _blend > 0.002;
            if (!root.visible) return;

            var fi:int = currentFormation();
            var tf:Vector.<Number> = _formations[fi] as Vector.<Number>;
            var tc:Vector.<Number> = _colors[fi] as Vector.<Number>;

            // Slow gentle formation sway (not full spin so formations stay legible from Bund)
            var rot:Number = Math.sin(_elapsed * 0.10) * 0.28;
            var cr:Number = Math.cos(rot), sr:Number = Math.sin(rot);
            var cx:Number = centerX + Math.sin(_elapsed * 0.06) * 12.0;
            var cy:Number = centerY + Math.sin(_elapsed * 0.22) * 5.0;
            var cz:Number = centerZ + Math.cos(_elapsed * 0.06) * 10.0;

            var nPts:int = int(tf.length / 3);
            if (nPts < 1) { _mesh.commit(); return; }
            var eb:Number = _blend * _blend * (3.0 - 2.0 * _blend);
            for (var i:int = 0; i < COUNT; i++) {
                var srcIdx:int = (i < nPts) ? i : (i % nPts);
                var ix:int = srcIdx * 3;
                var lx:Number = tf[ix], lz0:Number = tf[ix + 2];
                var tx:Number = cx + lx * cr + lz0 * sr;
                var ty:Number = cy + tf[ix + 1] + Math.sin(_elapsed * 1.6 + _phase[i]) * 1.1;
                var tz:Number = cz - lx * sr + lz0 * cr;

                var k:Number = Math.min(1.0, dt * _speedK[i]);
                _px[i] += (tx - _px[i]) * k;
                _py[i] += (ty - _py[i]) * k;
                _pz[i] += (tz - _pz[i]) * k;

                // Blend from river-surface takeoff positions when activating
                var gx:Number = cx + lx * 1.4;
                var gy:Number = 3.0 + (i % 7) * 2.0;
                var gz:Number = cz + lz0 * 1.4;
                var wx:Number = gx + (_px[i] - gx) * eb;
                var wy:Number = gy + (_py[i] - gy) * eb;
                var wz:Number = gz + (_pz[i] - gz) * eb;

                // Camera-facing soft LED halo sprite (glowOrb has hot core + radial halo)
                var vx:Number = camX - wx, vy:Number = camY - wy, vz:Number = camZ - wz;
                var dHoriz:Number = Math.sqrt(vx * vx + vz * vz);
                var dAll:Number = Math.sqrt(dHoriz * dHoriz + vy * vy);
                if (dAll < 1.0) dAll = 1.0;
                var billYaw:Number = Math.atan2(vx, vz);
                var billPitch:Number = -Math.asin(Math.max(-1.0, Math.min(1.0, vy / dAll)));
                // Additive halo size/fill discipline: an 8m additive sprite seen from a few
                // metres away covers the whole frame; hundreds overlapping caused both
                // milky-white additive washout and GPU overdraw TDR at close altitude.
                // Compact 3.8m halo + smooth near fade (RGB -> 0 by 22m so zero fill is added).
                var nearF:Number = Math.max(0.0, Math.min(1.0, (dAll - 22.0) / 45.0));
                var halo:Number = (3.8 + Math.sin(_elapsed * 5.0 + _phase[i]) * 0.28) * (0.55 + 0.45 * eb) * (0.2 + 0.8 * nearF);
                var hy2:Number = billYaw * 0.5, hp2:Number = billPitch * 0.5;
                var cyq:Number = Math.cos(hy2), syq:Number = Math.sin(hy2), cpq:Number = Math.cos(hp2), spq:Number = Math.sin(hp2);
                _mesh.partAt(i, wx, wy, wz, halo, halo, 1.0, cyq * spq, syq * cpq, -syq * spq, cyq * cpq);
                var glow:Number = (0.55 + 0.45 * nightFactor) * (0.35 + 0.65 * eb) * (0.78 + 0.22 * Math.sin(_elapsed * 4.0 + _phase[i])) * nearF;
                _mesh.colorAt(i, tc[ix] * glow * 1.05, tc[ix + 1] * glow * 1.05, tc[ix + 2] * glow * 1.05);
            }
            _mesh.commit();
        }
    }
}
