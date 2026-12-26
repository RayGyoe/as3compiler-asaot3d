// Crowd -- pedestrians walking the sidewalk lines, as five merged dynamic meshes.
//
// Same constraint as Traffic (no instancing, one material per batch), with one
// extra wrinkle: a pedestrian is not one box. It is a torso, a head, two legs
// and two arms, and the limbs have to swing or the crowd reads as a field of
// statues. So each figure writes SIX boxes into five slots of its palette mesh
// plus one slot of the shared head mesh, and the swing is a horizontal offset
// along the walk direction rather than a rotation -- at 20 m the difference
// between that and a real hip joint is not visible, and it costs two multiplies
// instead of a matrix. The arms were the missing half of the gait (README item
// 3): legs alone read as a hopping figure, and the counter-swing is what makes
// the stride legible at street distance.
//
// Walking lines come from the fixture's street/avenue runs, pushed out to
// sidewalk distance from the centreline: the crowd therefore stays on the
// sidewalk the geometry already drew, with no pathfinding and no collision test.
package city
{
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class Crowd
    {
        // Same reasoning as Traffic.CAR_COUNT: 96 pedestrians over ~12 km of
        // sidewalk is nobody. 384 put a few walkers on every line in view; 1260 is
        // what a busy midtown block looks like, and it is still only 4 boxes each in
        // one merged rewrite buffer (no extra draw calls).
        public static const PED_COUNT:int = 1260;
        private static const PALETTE:Array = [0x2c3a4c, 0x6b5647, 0x8d949c, 0xa8443f];
        private static const GROUP_SIZE:int = PED_COUNT / PALETTE.length;
        private static const SKIN:int = 0xc7a184;

        private static const SIDEWALK_OFFSET:Number = 1.7;   // from the road edge
        private static const LEG_H:Number = 0.72;
        private static const BOB:Number = 0.022;

        public var root:Group;

        // 0..1 of the crowd drawn this frame; see Traffic.density for why the
        // count never changes, only how much of it is written.
        public var density:Number = 1;

        // Walking lines: origin, unit direction, length.
        private var _lineX:Vector.<Number> = new Vector.<Number>();
        private var _lineZ:Vector.<Number> = new Vector.<Number>();
        private var _lineDX:Vector.<Number> = new Vector.<Number>();
        private var _lineDZ:Vector.<Number> = new Vector.<Number>();
        private var _lineLen:Vector.<Number> = new Vector.<Number>();

        private var _pedLine:Vector.<int> = new Vector.<int>();
        private var _pedT:Vector.<Number> = new Vector.<Number>();
        private var _pedSpeed:Vector.<Number> = new Vector.<Number>();
        private var _pedDir:Vector.<Number> = new Vector.<Number>();
        private var _pedPhase:Vector.<Number> = new Vector.<Number>();

        private var _pal:Vector.<int> = new Vector.<int>();
        private var _slot:Vector.<int> = new Vector.<int>();

        private var _bodies:Vector.<DynMesh> = new Vector.<DynMesh>();
        private var _heads:DynMesh;

        private var _rnd:uint = 0x51ed270b;

        public function Crowd(data:CityData)
        {
            root = new Group();
            root.name = "crowd";
            buildLines(data);
            buildMeshes();
            spawnPeds();
        }

        // ---------------------------------------------------------------- lines

        private function buildLines(data:CityData):void
        {
            var i:int;
            var j:int;
            // Numbered streets: walk along x at z +/- (halfWidth + offset).
            for (i = 0; i < data.streets.length; i++)
            {
                var street:Object = data.streets[i];
                var sz:Number = Number(street["z"]);
                var runs:Array = street["segs"] as Array;
                for (j = 0; j < runs.length; j++)
                {
                    var run:Array = runs[j] as Array;
                    var x0:Number = Number(run[0]);
                    var x1:Number = Number(run[1]);
                    var w:Number = Number(run[3]);
                    var lo:Number = Math.min(x0, x1);
                    var hi:Number = Math.max(x0, x1);
                    if (hi - lo < 20) continue;
                    addLine(lo + 2, sz - w * 0.5 - SIDEWALK_OFFSET, 1, 0, hi - lo - 4);
                    addLine(lo + 2, sz + w * 0.5 + SIDEWALK_OFFSET, 1, 0, hi - lo - 4);
                }
            }

            // Avenues: walk along z at x +/- (halfWidth + offset).
            for (i = 0; i < data.avenues.length; i++)
            {
                var avenue:Object = data.avenues[i];
                var ax:Number = Number(avenue["x"]);
                if (ax < -1000 || ax > 1000) continue;
                var segs:Array = avenue["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var z0:Number = Number(seg[0]);
                    var z1:Number = Number(seg[1]);
                    var aw:Number = Number(seg[2]);
                    var zlo:Number = Math.min(z0, z1);
                    var zhi:Number = Math.max(z0, z1);
                    if (zhi - zlo < 20) continue;
                    addLine(ax - aw * 0.5 - SIDEWALK_OFFSET, zlo + 2, 0, 1, zhi - zlo - 4);
                    addLine(ax + aw * 0.5 + SIDEWALK_OFFSET, zlo + 2, 0, 1, zhi - zlo - 4);
                }
            }
        }

        private function addLine(x:Number, z:Number, dx:Number, dz:Number, len:Number):void
        {
            _lineX.push(x);
            _lineZ.push(z);
            _lineDX.push(dx);
            _lineDZ.push(dz);
            _lineLen.push(len);
        }

        private function buildMeshes():void
        {
            var i:int;
            for (i = 0; i < PALETTE.length; i++)
            {
                var material:MeshStandardMaterial = new MeshStandardMaterial();
                material.color.setHex(PALETTE[i]);
                material.roughness = 0.85;
                material.metalness = 0;
                // 5 boxes per figure: torso, left leg, right leg, left arm, right arm.
                // 315 * 5 = 1575 slots = 37.8 k vertices, inside the 16-bit index.
                var mesh:DynMesh = new DynMesh(GROUP_SIZE * 5, material, "ped" + i);
                _bodies.push(mesh);
                root.add(mesh.mesh);
            }

            var skin:MeshStandardMaterial = new MeshStandardMaterial();
            skin.color.setHex(SKIN);
            skin.roughness = 0.75;
            skin.metalness = 0;
            _heads = new DynMesh(PED_COUNT, skin, "ped-heads");
            // 96 tiny heads in the shadow pass buy nothing: the shadow map covers
            // hundreds of metres, so they only add draw work.
            _heads.mesh.castShadow = false;
            root.add(_heads.mesh);
        }

        private function nextRandom():Number
        {
            _rnd = (_rnd * 1664525 + 1013904223) >>> 0;
            return _rnd / 4294967296;
        }

        private function spawnPeds():void
        {
            var lineCount:int = _lineLen.length;
            if (lineCount == 0) return;
            var used:Array = [0, 0, 0, 0];
            var i:int;
            for (i = 0; i < PED_COUNT; i++)
            {
                var pal:int = int(nextRandom() * PALETTE.length);
                if (pal >= PALETTE.length) pal = 0;
                if (used[pal] >= GROUP_SIZE) continue;
                _pal.push(pal);
                _slot.push(used[pal]);
                used[pal] = used[pal] + 1;

                var line:int = int(nextRandom() * lineCount);
                if (line >= lineCount) line = lineCount - 1;
                _pedLine.push(line);
                _pedT.push(nextRandom() * _lineLen[line]);
                // 1.15..1.65 m/s: a New Yorker with somewhere to be.
                _pedSpeed.push(1.15 + nextRandom() * 0.5);
                _pedDir.push(nextRandom() < 0.5 ? 1 : -1);
                _pedPhase.push(nextRandom() * 6.2831853);
            }
        }

        // ----------------------------------------------------------------- frame

        public function update(dt:Number):void
        {
            var i:int;
            for (i = 0; i < _bodies.length; i++) _bodies[i].reset();
            _heads.reset();

            var cap:Number = dt > 0.25 ? 0.25 : dt;
            var n:int = int(_pedT.length * (density < 0 ? 0 : (density > 1 ? 1 : density)));
            for (i = 0; i < n; i++)
            {
                var line:int = _pedLine[i];
                var len:Number = _lineLen[line];
                var dir:Number = _pedDir[i];
                var t:Number = _pedT[i] + dir * _pedSpeed[i] * cap;
                if (t > len)
                {
                    t = len;
                    dir = -1;
                    _pedDir[i] = dir;
                }
                else if (t < 0)
                {
                    t = 0;
                    dir = 1;
                    _pedDir[i] = dir;
                }
                _pedT[i] = t;
                var phase:Number = _pedPhase[i] + cap * _pedSpeed[i] * 3.4;
                _pedPhase[i] = phase;

                var x:Number = _lineX[line] + _lineDX[line] * t;
                var z:Number = _lineZ[line] + _lineDZ[line] * t;
                // Walk direction along the line, flipped when the ped turns round.
                var wx:Number = _lineDX[line] * dir;
                var wz:Number = _lineDZ[line] * dir;
                // Local +Z is forward, so yaw = atan2(wx, wz).
                var yaw:Number = Math.atan2(wx, wz);

                var y0:Number = City.SIDEWALK_Y;
                var swing:Number = Math.sin(phase) * 0.19;
                var body:DynMesh = _bodies[_pal[i]];
                var slot:int = _slot[i] * 5;
                var cx:Number = Math.cos(yaw);
                var sx:Number = Math.sin(yaw);

                // torso: stacked directly on the legs (0.72 leg + 0.62 torso)
                body.boxAt(slot, x, y0 + LEG_H + 0.31 + BOB * Math.abs(Math.sin(phase)), z,
                           0.42, 0.62, 0.26, yaw);
                // legs: lateral offset +/-0.11 in local X, fore/aft swing in local Z
                body.boxAt(slot + 1, x + 0.11 * cx + swing * sx, y0 + LEG_H * 0.5, z - 0.11 * sx + swing * cx,
                           0.15, LEG_H, 0.17, yaw);
                body.boxAt(slot + 2, x - 0.11 * cx - swing * sx, y0 + LEG_H * 0.5, z + 0.11 * sx - swing * cx,
                           0.15, LEG_H, 0.17, yaw);
                // arms: shoulders at the torso top, hip-swing counter-phase at 0.7x.
                // Lateral 0.265 = torso half-width 0.21 + arm half-width 0.055.
                var armSwing:Number = -swing * 0.7;
                var armY:Number = y0 + LEG_H + 0.62 - 0.29;
                body.boxAt(slot + 3, x + 0.265 * cx + armSwing * sx, armY, z - 0.265 * sx + armSwing * cx,
                           0.11, 0.56, 0.13, yaw);
                body.boxAt(slot + 4, x - 0.265 * cx - armSwing * sx, armY, z + 0.265 * sx - armSwing * cx,
                           0.11, 0.56, 0.13, yaw);
                _heads.boxAt(i, x, y0 + LEG_H + 0.62 + 0.13, z, 0.24, 0.26, 0.24, yaw);
            }

            for (i = 0; i < _bodies.length; i++) _bodies[i].commit();
            _heads.commit();
        }
    }
}