// ShAirFleet.as -- sightseeing helicopters & fixed-wing sightseeing planes in the
// Shanghai sky, so aircraft (飞机) are present with textured detail beyond the
// light-show drones and the player's mode-4 helicopter.
//
// Helicopters follow the real river channel (d.rrX / d.rrZ with river half-width
// offsets) at 175..245 m altitude so they never intersect waterfront skyscrapers.
// Sightseeing planes fly wide, high circuits over the river bend (y 360..425 m)
// west of the Lujiazui supertall cluster.
//
// All geometry is instanced DynMesh batches with carPaint / carGlass / heliLiverySh /
// rotorBlur / unlit HDR lamp materials, mirrored through CityNative (native channel).

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class ShAirFleet
    {
        public var root:Group = new Group();

        private static const N_HELI:int = 5;
        private static const N_PLANE:int = 3;

        private var _d:ShData;
        private var _rCum:Vector.<Number> = new Vector.<Number>();
        private var _rTotal:Number = 1.0;

        private var _mPaint:DynMesh;      // SHAPE_BOX fuselage/wing painted parts (carPaint map)
        private var _mTaper:DynMesh;      // SHAPE_TAPER tapered boom / nose paint
        private var _mGlass:DynMesh;      // SHAPE_BOX cockpit glass (carGlass map)
        private var _mGlassT:DynMesh;     // SHAPE_TAPER canopy glass
        private var _mCyl:DynMesh;        // SHAPE_CYL_Y rotor mast / exhaust stacks
        private var _mDecal:DynMesh;      // heliLiverySh livery side panels
        private var _mDark:DynMesh;       // skids, struts, rotor blades, prop blades
        private var _mBlur:DynMesh;       // rotorBlur transparent spinning disc (SHAPE_QUAD)
        private var _mGlow:DynMesh;       // unlit nav lights / searchlights

        private var _t:Number = 0.0;

        public function ShAirFleet(d:ShData)
        {
            _d = d;
            root.name = "shanghai-air-fleet";
            _rCum.push(0);
            for (var i:int = 1; i < d.nRR; i++) {
                var dx:Number = d.rrX[i] - d.rrX[i - 1];
                var dz:Number = d.rrZ[i] - d.rrZ[i - 1];
                _rCum.push(_rCum[i - 1] + Math.sqrt(dx * dx + dz * dz));
            }
            _rTotal = _rCum.length > 0 ? _rCum[_rCum.length - 1] : 1.0;

            var paintMat:MeshStandardMaterial = new MeshStandardMaterial();
            paintMat.name = "shdyn-air-paint";
            paintMat.color.setHex(0xffffff);
            paintMat.roughness = 0.28;
            paintMat.metalness = 0.06;
            paintMat.map = CityTextures.carPaint();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "shdyn-air-window";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.12;
            glassMat.map = CityTextures.carGlass();

            var decalMat:MeshStandardMaterial = new MeshStandardMaterial();
            decalMat.name = "shdyn-air-livery";
            decalMat.color.setHex(0xffffff);
            decalMat.roughness = 0.30;
            decalMat.map = CityTextures.heliLiverySh();

            var darkMat:MeshStandardMaterial = new MeshStandardMaterial();
            darkMat.name = "shdyn-air-dark";
            darkMat.color.setHex(0x24272d);
            darkMat.roughness = 0.55;

            var blurMat:MeshBasicMaterial = new MeshBasicMaterial();
            blurMat.name = "shdyn-air-rotorblur";
            blurMat.color.setHex(0xffffff);
            blurMat.map = CityTextures.rotorBlur();
            blurMat.transparent = true;
            blurMat.blending = Material.NormalBlending;
            blurMat.depthWrite = false;
            blurMat.fog = false;

            var glowMat:MeshBasicMaterial = new MeshBasicMaterial();
            glowMat.name = "shdyn-air-lights";
            glowMat.color.setHex(0xffffff);
            glowMat.fog = false;

            _mPaint = new DynMesh(260, paintMat, "air-paint-parts", DynMesh.SHAPE_BOX);
            _mTaper = new DynMesh(60, paintMat, "air-taper-parts", DynMesh.SHAPE_TAPER);
            _mGlass = new DynMesh(60, glassMat, "air-glass-box", DynMesh.SHAPE_BOX);
            _mGlassT = new DynMesh(30, glassMat, "air-glass-taper", DynMesh.SHAPE_TAPER);
            _mCyl = new DynMesh(40, paintMat, "air-cyl-parts", DynMesh.SHAPE_CYL_Y);
            _mDecal = new DynMesh(40, decalMat, "air-livery-decals", DynMesh.SHAPE_QUAD);
            _mDark = new DynMesh(260, darkMat, "air-dark-parts", DynMesh.SHAPE_BOX);
            _mBlur = new DynMesh(30, blurMat, "air-rotor-blur", DynMesh.SHAPE_QUAD);
            _mGlow = new DynMesh(120, glowMat, "air-lights", DynMesh.SHAPE_BOX);

            var all:Array = [_mPaint, _mTaper, _mGlass, _mGlassT, _mCyl, _mDecal, _mDark, _mBlur, _mGlow];
            for (var k:int = 0; k < all.length; k++) {
                var m:DynMesh = all[k] as DynMesh;
                m.mesh.castShadow = false;
                root.add(m.mesh);
            }
            _mBlur.mesh.renderOrder = 5;
        }

        private function sampleRiverCum(s:Number, latFrac:Number):Array
        {
            var n:int = _d.nRR;
            if (n < 2) return [0, 0, 0, -1, 200];
            if (s < 0) s = 0; else if (s > _rTotal) s = _rTotal;
            var lo:int = 0, hi:int = _rCum.length - 1;
            while (lo + 1 < hi) {
                var mid:int = (lo + hi) >> 1;
                if (_rCum[mid] <= s) lo = mid; else hi = mid;
            }
            var c0:Number = _rCum[lo], c1:Number = _rCum[hi];
            var u:Number = (c1 - c0) > 1e-5 ? (s - c0) / (c1 - c0) : 0;
            var x:Number = _d.rrX[lo] + (_d.rrX[hi] - _d.rrX[lo]) * u;
            var z:Number = _d.rrZ[lo] + (_d.rrZ[hi] - _d.rrZ[lo]) * u;
            var hw:Number = _d.rrHW[lo] + (_d.rrHW[hi] - _d.rrHW[lo]) * u;
            var tx:Number = _d.rrX[hi] - _d.rrX[lo], tz:Number = _d.rrZ[hi] - _d.rrZ[lo];
            var tl:Number = Math.sqrt(tx * tx + tz * tz);
            if (tl > 1e-4) { tx /= tl; tz /= tl; } else { tx = 0; tz = -1; }
            var nx:Number = -tz, nz:Number = tx;
            return [x + nx * hw * latFrac, z + nz * hw * latFrac, tx, tz];
        }

        public function update(dt:Number, nightFactor:Number):void
        {
            _t += dt;
            var all:Array = [_mPaint, _mTaper, _mGlass, _mGlassT, _mCyl, _mDecal, _mDark, _mBlur, _mGlow];
            for (var k:int = 0; k < all.length; k++) (all[k] as DynMesh).reset();

            for (var i:int = 0; i < N_HELI; i++) updateHeli(i, nightFactor);
            for (var p:int = 0; p < N_PLANE; p++) updatePlane(p, nightFactor);

            for (var c:int = 0; c < all.length; c++) (all[c] as DynMesh).commit();
        }

        private function updateHeli(i:int, nightFactor:Number):void
        {
            var sLo:Number = _rTotal * 0.22, sHi:Number = _rTotal * 0.78;
            var span:Number = Math.max(1000.0, sHi - sLo);
            var cruise:Number = 26.0 + (i % 3) * 4.5;
            var dir:Number = (i % 2 == 0) ? 1.0 : -1.0;
            // Ping-pong along a central stretch of the river
            var rawS:Number = ((i * 0.21 + _t * cruise / span) % 2.0);
            var frac:Number = rawS <= 1.0 ? rawS : (2.0 - rawS);
            var legDir:Number = rawS <= 1.0 ? dir : -dir;
            var sPos:Number = sLo + span * (0.1 + 0.8 * frac);
            var latFrac:Number = ((i % 3) - 1) * 0.18;
            var p:Array = sampleRiverCum(sPos, latFrac);
            var x:Number = p[0], z:Number = p[1];
            var y:Number = 178.0 + (i % 3) * 26.0 + Math.sin(_t * 0.45 + i) * 5.0;
            var yaw:Number = Math.atan2(p[2] * legDir, p[3] * legDir);
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = fz, rz:Number = -fx;
            var bank:Number = -legDir * 0.06;
            drawHeliModel(x, y, z, yaw, _t * 32.0 + i * 2.0, nightFactor, fx, fz, rx, rz);
        }

        // Detailed helicopter model (fuselage ~10m, main rotor 19m) shared look with player heli.
        private function drawHeliModel(x:Number, y:Number, z:Number, yaw:Number, rotorA:Number,
                                       nightFactor:Number, fx:Number, fz:Number, rx:Number, rz:Number):void
        {
            // Smooth sightseeing helicopter fuselage + one-piece glass greenhouse + nose taper
            _mPaint.pushE(x, y - 0.22, z, 3.30, 2.25, 7.2, yaw, 0, 0);
            _mPaint.pushColor(0.90, 0.91, 0.94);
            _mTaper.pushE(x + fx * 3.95, y - 0.25, z + fz * 3.95, 2.65, 2.35, 2.25, yaw, 1.48, 0);
            _mTaper.pushColor(0.90, 0.91, 0.94);
            _mGlassT.pushE(x + fx * 0.28, y + 0.82, z + fz * 0.28, 2.86, 1.38, 5.45, yaw, 0, 0);
            _mGlassT.pushColor(0.26, 0.35, 0.46);
            _mPaint.pushE(x - fx * 0.15, y + 1.56, z - fz * 0.15, 2.02, 0.26, 3.5, yaw, 0, 0);
            _mPaint.pushColor(0.90, 0.91, 0.94);
            _mDecal.pushFace(x + rx * 1.67, y - 0.40, z + rz * 1.67, 4.8, 1.05, 1, rx, rz);
            _mDecal.pushFace(x - rx * 1.67, y - 0.40, z - rz * 1.67, 4.8, 1.05, 1, -rx, -rz);

            // Engine cowling + exhaust stacks
            _mPaint.pushE(x - fx * 0.4, y + 1.86, z - fz * 0.4, 1.85, 0.52, 3.8, yaw, 0, 0);
            _mPaint.pushColor(0.88, 0.89, 0.92);
            _mCyl.pushE(x + rx * 1.0 - fx * 2.1, y + 1.82, z + rz * 1.0 - fz * 2.1, 0.50, 0.8, 0.50, yaw, 1.0, 0);
            _mCyl.pushColor(0.28, 0.30, 0.33);
            _mCyl.pushE(x - rx * 1.0 - fx * 2.1, y + 1.82, z - rz * 1.0 - fz * 2.1, 0.50, 0.8, 0.50, yaw, 1.0, 0);
            _mCyl.pushColor(0.28, 0.30, 0.33);

            // Single smooth tapered tail boom + fin + stabilizer
            _mTaper.pushE(x - fx * 7.2, y + 0.78, z - fz * 7.2, 1.48, 9.4, 1.38, yaw, -1.570796, 0);
            _mTaper.pushColor(0.90, 0.91, 0.94);
            _mPaint.pushE(x - fx * 11.6, y + 1.06, z - fz * 11.6, 0.92, 1.8, 0.88, yaw, -1.570796, 0);
            _mPaint.pushColor(0.74, 0.10, 0.15);
            _mPaint.pushE(x - fx * 12.4, y + 2.15, z - fz * 12.4, 0.24, 2.55, 1.55, yaw, 0, 0);
            _mPaint.pushColor(0.74, 0.10, 0.15);
            _mPaint.pushE(x - fx * 10.3, y + 1.05, z - fz * 10.5, 3.5, 0.14, 0.95, yaw, 0, 0);
            _mPaint.pushColor(0.90, 0.91, 0.94);

            // Skids + cross struts
            for (var s:int = -1; s <= 1; s += 2) {
                _mDark.pushE(x + rx * s * 1.85, y - 2.05, z + rz * s * 1.85, 0.20, 0.20, 6.6, yaw, 0, 0);
                _mDark.pushE(x + rx * s * 1.55, y - 1.45, z + rz * s * 1.55 + fx * 1.8, 0.12, 1.2, 0.12, yaw, 0, s * 0.3);
                _mDark.pushE(x + rx * s * 1.55, y - 1.45, z + rz * s * 1.55 - fx * 1.8, 0.12, 1.2, 0.12, yaw, 0, s * 0.3);
            }

            // Rotor mast + hub + 4 blades + spinning blur disc
            _mCyl.pushE(x, y + 2.25, z, 0.36, 0.65, 0.36, yaw, 0, 0);
            _mCyl.pushColor(0.25, 0.26, 0.28);
            for (var b:int = 0; b < 4; b++) {
                var ba:Number = yaw + rotorA + b * 1.570796;
                _mDark.pushE(x, y + 2.56, z, 0.42, 0.07, 18.6, ba, 0, 0);
            }
            _mBlur.pushE(x, y + 2.62, z, 19.0, 19.0, 1, yaw, -1.570796, rotorA * 0.3);
            _mBlur.pushColor(0.24, 0.25, 0.28);

            // Tail rotor spinning on port side of vertical fin
            var trA:Number = rotorA * 1.9;
            _mDark.pushE(x - rx * 0.35 - fx * 12.3, y + 2.15, z - rz * 0.35 - fz * 12.3, 0.06, 2.3, 0.18, yaw, trA, 0);
            _mDark.pushE(x - rx * 0.35 - fx * 12.3, y + 2.15, z - rz * 0.35 - fz * 12.3, 0.06, 2.3, 0.18, yaw, trA + 1.5708, 0);

            // Nav lights: port red, starboard green, white tail strobe + red beacon on top
            _mGlow.pushE(x - rx * 1.72, y + 0.3, z - rz * 1.72, 0.40, 0.32, 0.40, yaw, 0, 0);
            _mGlow.pushColor(3.4, 0.2, 0.12);
            _mGlow.pushE(x + rx * 1.72, y + 0.3, z + rz * 1.72, 0.40, 0.32, 0.40, yaw, 0, 0);
            _mGlow.pushColor(0.2, 3.2, 0.35);
            var strobe:Number = (Math.sin(_t * 7.5 + x * 0.01) > 0.55) ? 4.2 : 0.3;
            _mGlow.pushE(x - fx * 12.6, y + 3.25, z - fz * 12.6, 0.45, 0.4, 0.45, yaw, 0, 0);
            _mGlow.pushColor(strobe, strobe, strobe);
            _mGlow.pushE(x, y + 2.15, z, 0.36, 0.26, 0.36, yaw, 0, 0);
            _mGlow.pushColor(3.2, 0.15, 0.10);
        }

        private function updatePlane(i:int, nightFactor:Number):void
        {
            // Large sightseeing circuit centred over the river bend / Bund, west of Lujiazui supertalls
            var w:Number = 0.048 + i * 0.006;
            var a:Number = _t * w + i * 2.09;
            var cx:Number = -60.0, cz:Number = 260.0;
            var ra:Number = 560.0 + i * 55.0, rb:Number = 880.0 + i * 70.0;
            var x:Number = cx + Math.cos(a) * ra;
            var z:Number = cz + Math.sin(a) * rb;
            var y:Number = 372.0 + i * 24.0 + Math.sin(_t * 0.25 + i) * 6.0;
            // Tangent along ellipse (counter-clockwise in x/z plane)
            var dx:Number = -Math.sin(a) * ra * w, dz:Number = Math.cos(a) * rb * w;
            var yaw:Number = Math.atan2(dx, dz);
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = fz, rz:Number = -fx;
            drawPlaneModel(x, y, z, yaw, _t * 48.0 + i, nightFactor, fx, fz, rx, rz);
        }

        private function drawPlaneModel(x:Number, y:Number, z:Number, yaw:Number, propA:Number,
                                        nightFactor:Number, fx:Number, fz:Number, rx:Number, rz:Number):void
        {
            // Smooth round 16-sided fuselage (length 11.6m, diameter 1.95m) + tapered tail cone
            _mCyl.pushE(x, y, z, 1.95, 11.6, 1.95, yaw, 1.570796, 0);
            _mCyl.pushColor(0.92, 0.93, 0.96);
            _mTaper.pushE(x - fx * 6.9, y, z - fz * 6.9, 1.86, 3.2, 1.86, yaw, -1.570796, 0);
            _mTaper.pushColor(0.92, 0.93, 0.96);
            // Nose cowling taper + spinner cone
            _mTaper.pushE(x + fx * 6.2, y, z + fz * 6.2, 1.75, 1.6, 1.75, yaw, 1.5708, 0);
            _mTaper.pushColor(0.75, 0.12, 0.16);
            // Cessna-style cabin side window band + upright windshield taper under high wing
            _mGlass.pushE(x + fx * 1.7, y + 0.36, z + fz * 1.7, 2.02, 0.62, 3.1, yaw, 0, 0);
            _mGlass.pushColor(0.26, 0.35, 0.46);
            _mGlassT.pushE(x + fx * 2.9, y + 0.72, z + fz * 2.9, 1.45, 0.62, 1.55, yaw, -0.35, 0);
            _mGlassT.pushColor(0.28, 0.38, 0.50);
            // Red side cheatline panels
            _mPaint.pushE(x + rx * 0.99, y - 0.15, z + rz * 0.99, 0.06, 0.32, 9.5, yaw, 0, 0);
            _mPaint.pushColor(0.75, 0.10, 0.15);
            _mPaint.pushE(x - rx * 0.99, y - 0.15, z - rz * 0.99, 0.06, 0.32, 9.5, yaw, 0, 0);
            _mPaint.pushColor(0.75, 0.10, 0.15);
            // Livery decals mid-fuselage
            _mDecal.pushFace(x + rx * 1.0, y - 0.38, z + rz * 1.0, 4.2, 0.55, 1, rx, rz);
            _mDecal.pushFace(x - rx * 1.0, y - 0.38, z - rz * 1.0, 4.2, 0.55, 1, -rx, -rz);

            // High-mounted main wing (22m span) + red wingtips + flaps
            _mPaint.pushE(x - fx * 0.2, y + 0.95, z - fz * 0.2, 22.0, 0.34, 2.45, yaw, 0, 0);
            _mPaint.pushColor(0.93, 0.94, 0.97);
            for (var ws:int = -1; ws <= 1; ws += 2) {
                _mPaint.pushE(x - fx * 0.2 + rx * ws * 10.4, y + 0.95, z - fz * 0.2 + rz * ws * 10.4, 1.2, 0.36, 2.48, yaw, 0, 0);
                _mPaint.pushColor(0.75, 0.10, 0.15);
            }
            // Tailplane & tall red-rudder tail fin
            _mPaint.pushE(x - fx * 5.3, y + 0.55, z - fz * 5.3, 7.2, 0.22, 1.55, yaw, 0, 0);
            _mPaint.pushColor(0.92, 0.93, 0.96);
            _mPaint.pushE(x - fx * 5.4, y + 1.55, z - fz * 5.4, 0.24, 2.2, 2.0, yaw, -0.12, 0);
            _mPaint.pushColor(0.75, 0.10, 0.15);

            // Fixed landing gear struts & wheels (small dark wheels + struts)
            for (var gs:int = -1; gs <= 1; gs += 2) {
                _mDark.pushE(x + rx * gs * 1.35 + fx * 1.2, y - 1.15, z + rz * gs * 1.35 + fz * 1.2, 0.10, 1.0, 0.10, yaw, 0, gs * 0.25);
                _mDark.pushE(x + rx * gs * 1.65 + fx * 1.2, y - 1.65, z + rz * gs * 1.65 + fz * 1.2, 0.22, 0.62, 0.62, yaw, 0, 0);
            }

            // Propeller hub + 2 blurred blades + translucent prop disc (vertical SHAPE_QUAD facing +Z)
            _mDark.pushE(x + fx * 7.0, y, z + fz * 7.0, 0.14, 4.1, 0.10, yaw, 0, propA);
            _mDark.pushE(x + fx * 7.0, y, z + fz * 7.0, 0.14, 4.1, 0.10, yaw, 0, propA + 1.5708);
            _mBlur.pushE(x + fx * 7.08, y, z + fz * 7.08, 4.3, 4.3, 1, yaw, 0, propA * 0.4);
            _mBlur.pushColor(0.32, 0.33, 0.36);

            // Wingtip nav lights & tail beacon
            _mGlow.pushE(x - rx * 11.0, y + 0.95, z - rz * 11.0, 0.38, 0.3, 0.38, yaw, 0, 0);
            _mGlow.pushColor(3.4, 0.18, 0.12);
            _mGlow.pushE(x + rx * 11.0, y + 0.95, z + rz * 11.0, 0.38, 0.3, 0.38, yaw, 0, 0);
            _mGlow.pushColor(0.18, 3.2, 0.35);
            var strobe:Number = (Math.sin(_t * 9.0 + z * 0.01) > 0.65) ? 4.5 : 0.25;
            _mGlow.pushE(x - fx * 5.5, y + 2.7, z - fz * 5.5, 0.38, 0.32, 0.38, yaw, 0, 0);
            _mGlow.pushColor(strobe, strobe, strobe);
        }
    }
}
