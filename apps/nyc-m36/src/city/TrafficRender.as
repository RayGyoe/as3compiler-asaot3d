// TrafficRender -- the draw side of the batch-23 vehicle fleet.
//
// One DynMesh per part, each drawn instanced with per-instance colour (iColor,
// CityNative.VS_INSTANCED_COLOR / UNLIT_INST_COLOR_VS):
//
//   _body      lit,   3 slots per vehicle (lower slab; roof cap; extra: van
//                     cargo box / bus roof accent or skirt)   paint via iColor
//   _glass     lit,   car cabin (SHAPE_TAPER), one slot per car; tint via iColor
//   _busGlass  lit,   bus window band (SHAPE_BOX), one slot per bus
//   _under     lit,   the dark sill box under every vehicle
//   _wheels    lit,   SHAPE_CYL_X tyres, 4 per vehicle (FL, FR, RL, RR)
//   _hubs      lit,   SHAPE_CYL_X hub discs (wheel-style finish via iColor)
//   _lamps     UNLIT, 8 per vehicle (head L/R, tail L/R, turn FL/FR/RL/RR) plus
//                     the yellow-cab roof topper, the bus destination sign and
//                     the NYPD light bar halves. The unlit pass writes its
//                     colour straight to the screen (no ACES), so the lamp
//                     colours are the reference's emissive constants run through
//                     its own ACES(exposure 1.30) + sRGB curve HERE, once per
//                     night level (refreshLampColours).
//
// WHY BOXES. The reference cars are lofted splines (cars.js: bodyProfile /
// bodyStations, ~45 stations) painted by a 850-line TSL shader, and the kit has
// neither a loft builder nor node materials (threejs-gap.md §4). What the kit
// does carry is DynMesh's unit box / trapezoid / cylinder prisms, so the fleet
// is rebuilt from BODY_SPECS' surveyed numbers: zFront / zRear (length and the
// lamp z), max halfWidth, roof height, wheelRadius, wheelZ, wheelX, and the
// lampSummary lamp centres / half sizes -- the same values the reference uses
// for its lamps, headlight aims and contact shadows. The silhouette is a body
// slab + tapered glasshouse + roof cap (old batch-0 car build), sized per kind:
// vans get their raised cargo box, pickups a forward cab, buses a 12.12 m body
// with a window band and a roof accent. Livery decals (police stripe, TLC
// medallion, plates, seams), alloy spokes, cabin interiors and the lofted
// curvature are not representable and are listed in threejs-gap.md §4.
//
// Slots (all written every frame, unused ones collapse to zero size):
//   body  = vehicle * 3
//   wheels/hubs = vehicle * 4 + 0..3 (0 FL +x, 1 FR -x, 2 RL, 3 RR)
//   lamps = vehicle * 8 + [headL, headR, tailL, tailR, turnFL, turnFR, turnRL, turnRR]
//   topper = VEH * 8 + vehicle            (yellow cabs)
//   sign   = VEH * 8 + VEH + busIndex     (buses)
//   strobe = VEH * 8 + VEH + BUS_COUNT + policeIndex * 2 + [red(+x), blue(-x)]
package city
{
    import asaot.three.math.Color;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class TrafficRender
    {
        public static const VEH:int = Traffic.CAR_COUNT + Traffic.BUS_COUNT;

        public var group:Group;

        private var _body:DynMesh;
        private var _glass:DynMesh;
        private var _busGlass:DynMesh;
        private var _under:DynMesh;
        private var _wheels:DynMesh;
        private var _hubs:DynMesh;
        private var _lamps:DynMesh;
        private var _busSign:DynMesh;

        // BODY_SPECS (cars.js) survey numbers used by the box model.
        private static const MODELS:Object = {
            sedan:   { zf: 2.22, zr: -2.28, hw: 0.948, wz: 1.40, wx: 0.80, wr: 0.35, roof: 1.445,
                       hx: 0.60, hy: 0.705, hww: 0.13, hwh: 0.0625, tx: 0.64, ty: 0.837, tw: 0.14, th: 0.055, shift: -0.30, gfrac: 0.50 },
            taxi:    { zf: 2.22, zr: -2.28, hw: 0.948, wz: 1.40, wx: 0.80, wr: 0.35, roof: 1.445,
                       hx: 0.61, hy: 0.72, hww: 0.125, hwh: 0.052, tx: 0.64, ty: 0.802, tw: 0.08, th: 0.1105, shift: -0.30, gfrac: 0.50 },
            suv:     { zf: 2.32, zr: -2.35, hw: 1.002, wz: 1.45, wx: 0.845, wr: 0.38, roof: 1.735,
                       hx: 0.64, hy: 0.894, hww: 0.15, hwh: 0.065, tx: 0.68, ty: 1.018, tw: 0.13, th: 0.056, shift: -0.34, gfrac: 0.55 },
            minivan: { zf: 2.50, zr: -2.67, hw: 1.005, wz: 1.515, wx: 0.845, wr: 0.37, roof: 1.765,
                       hx: 0.62, hy: 0.79425, hww: 0.14, hwh: 0.041, tx: 0.72, ty: 1.0135, tw: 0.20, th: 0.047, shift: -0.42, gfrac: 0.62 },
            pickup:  { zf: 2.74, zr: -2.94, hw: 1.067, wz: 1.92, wx: 0.91, wr: 0.435, roof: 1.99,
                       hx: 0.74, hy: 1.09375, hww: 0.1175, hwh: 0.0975, tx: 0.78, ty: 1.05, tw: 0.0225, th: 0.19, shift: 0.45, gfrac: 0.34 },
            van:     { zf: 2.80, zr: -3.08, hw: 1.012, wz: 1.80, wx: 0.86, wr: 0.38, roof: 2.64,
                       hx: 0.66, hy: 0.855, hww: 0.13, hwh: 0.065, tx: 0.85, ty: 0.90, tw: 0.045, th: 0.28, shift: 1.75, gfrac: 0.25 },
            bus:     { zf: 5.9, zr: -6.22, hw: 1.30, wz: 3.6, wx: 1.12, wr: 0.50, roof: 2.98,
                       hx: 0.89, hy: 0.78, hww: 0.12, hwh: 0.07, tx: 1.05, ty: 1.0, tw: 0.07, th: 0.14, shift: 0, gfrac: 0 }
        };

        // Batch 24: the PedMover shape for a body type (a VehShape box from the
        // same BODY_SPECS numbers, cached per kind).
        private static var _shapes:Object = null;
        public static function shapeFor(kind:String):VehShape
        {
            if (_shapes == null) _shapes = {};
            var s:VehShape = _shapes[kind] as VehShape;
            if (s != null) return s;
            var m:Object = MODELS[kind];
            if (m == null) { m = MODELS["sedan"]; kind = "sedan"; }
            s = new VehShape(Number(m["zf"]), Number(m["zr"]), Number(m["hw"]), Number(m["roof"]),
                             Number(m["wz"]), Number(m["wx"]), Number(m["wr"]), 0.12);
            _shapes[kind] = s;
            return s;
        }

        // Lamp colours (reference emissive constants; see refreshLampColours).
        private static const C_HEAD:uint = 0xfff8ec;
        private static const C_TAIL:uint = 0xff0c16;
        private static const C_TURN:uint = 0xff9812;
        private static const C_TOPPER:uint = 0xfff3c4;
        private static const C_OFF:uint = 0x1a1214;
        private static const C_SIGN_AMBER:uint = 0xff9d1c;
        private static const C_SIGN_CYAN:uint = 0x46d8ff;
        private static const C_STROBE_RED:uint = 0xff1820;
        private static const C_STROBE_BLUE:uint = 0x286eff;
        private static const C_STROBE_LENS_RED:uint = 0x8e0d14;
        private static const C_STROBE_LENS_BLUE:uint = 0x0f3c9a;

        private var _cHead:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTailIdle:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTailBrake:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTurn:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cOff:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTopper:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cSignAmber:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cSignCyan:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cStrobeRedOn:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cStrobeRedOff:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cStrobeBlueOn:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cStrobeBlueOff:Vector.<Number> = new Vector.<Number>(3, true);

        private var _night:Number = 0;
        private var _nDrawn:int = VEH;

        public function TrafficRender()
        {
            group = new Group();
            group.name = "traffic";

            // --- lit materials (per-instance colour multiplies the white base)
            var paintMat:MeshStandardMaterial = new MeshStandardMaterial();
            paintMat.name = "car-paint";
            paintMat.color.setHex(0xffffff);
            paintMat.roughness = 0.30;
            paintMat.metalness = 0.0;
            paintMat.map = CityTextures.carPaint();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "car-glass-mat";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.20;
            glassMat.metalness = 0.0;
            glassMat.map = CityTextures.carGlass();

            var underMat:MeshStandardMaterial = new MeshStandardMaterial();
            underMat.name = "car-under-mat";
            underMat.color.setHex(0x14171c);
            underMat.roughness = 0.9;
            underMat.metalness = 0.0;

            var wheelMat:MeshStandardMaterial = new MeshStandardMaterial();
            wheelMat.name = "car-wheel-mat";
            wheelMat.color.setHex(0x0e1014);
            wheelMat.roughness = 0.88;
            wheelMat.metalness = 0.0;
            wheelMat.map = CityTextures.tireTread();

            var hubMat:MeshStandardMaterial = new MeshStandardMaterial();
            hubMat.name = "car-hub-mat";
            hubMat.color.setHex(0xffffff);
            hubMat.roughness = 0.32;
            hubMat.metalness = 0.0;

            // --- unlit material: the lamp batches (uColor white, iColor = display colour)
            var lampsMat:MeshBasicMaterial = new MeshBasicMaterial();
            lampsMat.name = "car-lamps-mat";
            lampsMat.color.setHex(0xffffff);

            _body = new DynMesh(VEH * 3, paintMat, "car-body");
            group.add(_body.mesh);
            _glass = new DynMesh(Traffic.CAR_COUNT, glassMat, "car-glass", DynMesh.SHAPE_TAPER);
            _glass.mesh.castShadow = false;
            group.add(_glass.mesh);
            _busGlass = new DynMesh(Traffic.BUS_COUNT, glassMat, "bus-glass", DynMesh.SHAPE_BOX);
            _busGlass.mesh.castShadow = false;
            group.add(_busGlass.mesh);
            _under = new DynMesh(VEH, underMat, "car-under");
            _under.mesh.castShadow = false;
            group.add(_under.mesh);
            _wheels = new DynMesh(VEH * 4, wheelMat, "car-wheels", DynMesh.SHAPE_CYL_X);
            _wheels.mesh.castShadow = false;
            group.add(_wheels.mesh);
            _hubs = new DynMesh(VEH * 4, hubMat, "car-hubs", DynMesh.SHAPE_CYL_X);
            _hubs.mesh.castShadow = false;
            group.add(_hubs.mesh);
            _lamps = new DynMesh(VEH * 8 + VEH + Traffic.BUS_COUNT + 16, lampsMat, "car-lamps");
            _lamps.mesh.castShadow = false;
            group.add(_lamps.mesh);

            // Batch 31: MTA bus destination sign, an unlit CanvasTexture rollsign
            var busSignMat:MeshBasicMaterial = new MeshBasicMaterial();
            busSignMat.name = "bus-sign-mat";
            busSignMat.color.setHex(0xffffff);
            busSignMat.map = CityTextures.busDest();
            _busSign = new DynMesh(Traffic.BUS_COUNT, busSignMat, "bus-sign", DynMesh.SHAPE_BOX);
            _busSign.mesh.castShadow = false;
            group.add(_busSign.mesh);

            refreshLampColours();
        }

        // glow: 0 = full day, 1 = midnight (Traffic.setNight). The reference's
        // nightHeadlamp = smoothstep(0.60, 1.15, interiorGlow) and its
        // tail terms are driven by the same interiorGlow; with a 0..1 night
        // factor, night = value reads the same curve at both ends.
        public function setNight(value:Number):void
        {
            if (value < 0) value = 0;
            else if (value > 1) value = 1;
            if (value == _night) return;
            _night = value;
            refreshLampColours();
        }

        public function setDrawn(n:int):void
        {
            _nDrawn = n;
        }

        private static function srgbToLinear(c:Number):Number
        {
            return (c < 0.04045) ? c * 0.0773993808 : Math.pow((c + 0.055) / 1.055, 2.4);
        }

        private static function linearToSrgb(c:Number):Number
        {
            if (c <= 0) return 0;
            if (c >= 1) return 1;
            return (c < 0.0031308) ? c * 12.92 : 1.055 * Math.pow(c, 1 / 2.4) - 0.055;
        }

        // Reference emission colour -> display (what the unlit pass writes):
        // linear(hex) * k through ACESFilmic at the app's exposure (1.30) plus
        // the sRGB encode. Same matrices as ToneMappingChunks / r187.
        private static function display(hex:uint, k:Number, out:Vector.<Number>):void
        {
            var r:Number = srgbToLinear(((hex >> 16) & 255) / 255) * k;
            var g:Number = srgbToLinear(((hex >> 8) & 255) / 255) * k;
            var b:Number = srgbToLinear((hex & 255) / 255) * k;
            var e:Number = 1.30 / 0.6;
            r *= e; g *= e; b *= e;
            var r1:Number = 0.59719 * r + 0.35458 * g + 0.04823 * b;
            var g1:Number = 0.07600 * r + 0.90834 * g + 0.01566 * b;
            var b1:Number = 0.02840 * r + 0.13383 * g + 0.83777 * b;
            var ar:Number = r1 * (r1 + 0.0245786) - 0.000090537;
            var ag:Number = g1 * (g1 + 0.0245786) - 0.000090537;
            var ab:Number = b1 * (b1 + 0.0245786) - 0.000090537;
            var br:Number = r1 * (0.983729 * r1 + 0.4329510) + 0.238081;
            var bg:Number = g1 * (0.983729 * g1 + 0.4329510) + 0.238081;
            var bb:Number = b1 * (0.983729 * b1 + 0.4329510) + 0.238081;
            var fr:Number = ar / br;
            var fg:Number = ag / bg;
            var fb:Number = ab / bb;
            var dr:Number = 1.60475 * fr - 0.53108 * fg - 0.07367 * fb;
            var dg:Number = -0.10208 * fr + 1.10813 * fg - 0.00605 * fb;
            var db:Number = -0.00327 * fr - 0.07276 * fg + 1.07602 * fb;
            out[0] = linearToSrgb(dr);
            out[1] = linearToSrgb(dg);
            out[2] = linearToSrgb(db);
        }

        private function refreshLampColours():void
        {
            var n:Number = _night;
            // headlamps: reference beams = projLens*(night*1.35+1.45) + lens*(night*0.035+0.01),
            // running = drl*(night*0.75+1.65). One box per side stands in for both
            // lenses + DRL: 1.3 by day rising to 2.9 at midnight.
            display(C_HEAD, 1.3 + 1.6 * n, _cHead);
            // tail: 0xff0c16 * redLens * (brake*2.3 + night*0.55 + 0.24)
            display(C_TAIL, 0.24 + 0.55 * n, _cTailIdle);
            display(C_TAIL, 2.3 + 0.55 * n + 0.24, _cTailBrake);
            // turn: 0xff9812 * 2.4
            display(C_TURN, 2.4, _cTurn);
            display(C_OFF, 0.6, _cOff);
            // taxi topper: panel*(night*0.9 + 0.3) + end*0.7
            display(C_TOPPER, 1.0 + 0.9 * n, _cTopper);
            // bus destination sign: texture * 1.25, dark when neither night nor day?
            // the reference sign is emissive at all times; drive it with the same curve
            display(C_SIGN_AMBER, 1.25 * (0.75 + 0.5 * n), _cSignAmber);
            display(C_SIGN_CYAN, 1.25 * (0.75 + 0.5 * n), _cSignCyan);
            // police light bar strobes: red 6.2, blue 7.2; off = the lens colours
            display(C_STROBE_RED, 6.2, _cStrobeRedOn);
            display(C_STROBE_RED, 0.35, _cStrobeRedOff);
            display(C_STROBE_BLUE, 7.2, _cStrobeBlueOn);
            display(C_STROBE_BLUE, 0.35, _cStrobeBlueOff);
        }

        // ------------------------------------------------------------ frame write

        // Write every placed vehicle. `clock` is the traffic clock (same value
        // the reference's lampState() uses: blink period 0.8 s, strobe at 1.75 Hz).
        public function write(vehs:Array, clock:Number):void
        {
            _body.reset();
            _glass.reset();
            _busGlass.reset();
            _under.reset();
            _wheels.reset();
            _hubs.reset();
            _lamps.reset();
            _busSign.reset();

            var count:int = vehs.length;
            if (count > _nDrawn) count = _nDrawn;
            var i:int;
            for (i = 0; i < count; i++)
            {
                var v:TVeh = vehs[i] as TVeh;
                if (v.edge == null) continue;
                if (v.bus) writeBus(v, i, clock);
                else writeCar(v, i, clock);
            }

            _body.commit();
            _glass.commit();
            _busGlass.commit();
            _under.commit();
            _wheels.commit();
            _hubs.commit();
            _lamps.commit();
            _busSign.commit();
        }

        private function writeCar(v:TVeh, i:int, clock:Number):void
        {
            var spec:Object = MODELS[v.bodyType] as Object;
            var zf:Number = Number(spec["zf"]);
            var zr:Number = Number(spec["zr"]);
            var W:Number = Number(spec["hw"]) * 2;
            var L:Number = zf - zr;
            var wob:Number = Number(spec["wz"]);
            var wx:Number = Number(spec["wx"]);
            var wr:Number = Number(spec["wr"]);
            var roof:Number = Number(spec["roof"]);
            var rotY:Number = v.yaw + v.yawOffset;
            var sy:Number = Math.sin(rotY);
            var cy:Number = Math.cos(rotY);
            var x:Number = v.x;
            var z:Number = v.z;

            // ---- body slots (vehicle * 3): lower slab / roof cap / extra
            var bslot:int = i * 3;
            var belt:Number = 0.30 + (roof - 0.30) * 0.62;
            var type:String = v.bodyType;
            if (type == "van") belt = 1.20;
            else if (type == "pickup") belt = 1.10;
            var slabH:Number = belt - 0.30;
            _body.boxAt(bslot, x, 0.30 + slabH * 0.5, z, W, slabH, L, rotY);
            _body.colorAt(bslot, v.paintR, v.paintG, v.paintB);

            var gshift:Number = Number(spec["shift"]);
            var gfrac:Number = Number(spec["gfrac"]);
            var gcx:Number = x + sy * gshift;
            var gcz:Number = z + cy * gshift;
            var glen:Number = L * gfrac;
            if (type == "van") glen = 1.50;
            var gTop:Number = roof - 0.06;

            if (type == "van")
            {
                // cab glasshouse (front), then the raised cargo box behind it
                _glass.boxAt(i, gcx, belt + (2.00 - belt) * 0.5, gcz, W - 0.12, 2.00 - belt, glen, rotY);
                var cLen:Number = 0.90 - zr;
                var cLz:Number = (0.90 + zr) * 0.5;
                var bcx:Number = x + sy * cLz;
                var bcz:Number = z + cy * cLz;
                _body.boxAt(bslot + 2, bcx, belt + (roof - belt) * 0.5, bcz, W - 0.04, roof - belt, cLen, rotY);
                _body.colorAt(bslot + 2, v.paintR, v.paintG, v.paintB);
                _body.boxAt(bslot + 1, x + sy * 1.85, (2.00 + roof - 0.06) * 0.5 + 0.00, z + cy * 1.85, W * 0.9, 0.08, 1.9, rotY);
                _body.colorAt(bslot + 1, v.roofR, v.roofG, v.roofB);
            }
            else
            {
                _glass.boxAt(i, gcx, belt - 0.02 + (gTop - belt + 0.02) * 0.5, gcz, W - 0.12, gTop - belt + 0.02, glen, rotY);
                _body.boxAt(bslot + 1, gcx, gTop + 0.035, gcz, W * 0.80, 0.07, L * 0.36, rotY);
                _body.colorAt(bslot + 1, v.roofR, v.roofG, v.roofB);
            }
            _glass.colorAt(i, v.glassR, v.glassG, v.glassB);

            // ---- underbody sill (vehicle)
            _under.boxAt(i, x, 0.22, z, W - 0.22, 0.28, L * 0.86, rotY);

            // ---- wheels + hubs (vehicle * 4 + 0..3: FL, FR, RL, RR)
            var wslot:int = i * 4;
            writeWheel(wslot, x, z, sy, cy, wx, wob, wr, rotY, v.steer, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 1, x, z, sy, cy, -wx, wob, wr, rotY, v.steer, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 2, x, z, sy, cy, wx, -wob, wr, rotY, 0, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 3, x, z, sy, cy, -wx, -wob, wr, rotY, 0, v.hubR, v.hubG, v.hubB);

            // ---- lamps (vehicle * 8)
            var lslot:int = i * 8;
            var hazard:Boolean = clock < v.shaken;
            var blinkOn:Boolean = (v.blink != 0 || hazard) && (clock + v.blinkPhase) % 0.8 <= 0.4;
            var leftOn:Boolean = blinkOn && (v.blink < 0 || hazard);
            var rightOn:Boolean = blinkOn && (v.blink > 0 || hazard);
            var brake:Boolean = v.acc < -0.8 || v.speed < 0.3;

            var hx:Number = Number(spec["hx"]);
            var hy:Number = Number(spec["hy"]);
            var hww:Number = Number(spec["hww"]);
            var hwh:Number = Number(spec["hwh"]);
            var tx:Number = Number(spec["tx"]);
            var ty:Number = Number(spec["ty"]);
            var tw:Number = Number(spec["tw"]);
            var th:Number = Number(spec["th"]);
            // L = local +x (three.js left when facing +z), R = local -x
            lampBox(lslot, x, z, sy, cy, hx, hy, zf + 0.02, hww * 2, hwh * 2, 0.05, rotY, _cHead);
            lampBox(lslot + 1, x, z, sy, cy, -hx, hy, zf + 0.02, hww * 2, hwh * 2, 0.05, rotY, _cHead);
            lampBox(lslot + 2, x, z, sy, cy, tx, ty, zr - 0.02, tw * 2, th * 2, 0.05, rotY, brake ? _cTailBrake : _cTailIdle);
            lampBox(lslot + 3, x, z, sy, cy, -tx, ty, zr - 0.02, tw * 2, th * 2, 0.05, rotY, brake ? _cTailBrake : _cTailIdle);
            lampBox(lslot + 4, x, z, sy, cy, hx + hww + 0.08, hy, zf + 0.02, 0.09, 0.09, 0.05, rotY, leftOn ? _cTurn : _cOff);
            lampBox(lslot + 5, x, z, sy, cy, -(hx + hww + 0.08), hy, zf + 0.02, 0.09, 0.09, 0.05, rotY, rightOn ? _cTurn : _cOff);
            lampBox(lslot + 6, x, z, sy, cy, tx + tw + 0.06, ty, zr - 0.02, 0.09, 0.09, 0.05, rotY, leftOn ? _cTurn : _cOff);
            lampBox(lslot + 7, x, z, sy, cy, -(tx + tw + 0.06), ty, zr - 0.02, 0.09, 0.09, 0.05, rotY, rightOn ? _cTurn : _cOff);

            // ---- taxi roof topper (VEH * 8 + vehicle)
            if (v.kind == "taxi")
            {
                // TOPPER: 1.06 long, 0.33 high, lift 0.05; sedan z = -0.515, y = 1.443
                lampBox(VEH * 8 + i, x, z, sy, cy, 0, roof + 0.05 + 0.165, -0.515, 0.20, 0.33, 1.06, rotY, _cTopper);
            }

            // ---- NYPD light bar halves (red at local +x, blue at local -x)
            if (v.isPolice)
            {
                var pidx:int = v.isPolice ? v.variant : 0;
                var phase:Number = pidx * 0.61803;
                phase = phase - Math.floor(phase);
                var t:Number = clock * 1.75 + phase;
                t = t - Math.floor(t);
                var st:Number = t * 6.0;
                st = st - Math.floor(st);
                var strobe:Number = st >= 0.45 ? 1 : 0;
                var redOn:Boolean = (t < 0.5) && strobe != 0;
                var blueOn:Boolean = (t >= 0.5) && strobe != 0;
                var barY:Number = roof + 0.075;
                var barZ:Number = (v.bodyType == "suv") ? -0.694 : -0.372;
                var sbase:int = VEH * 8 + VEH + Traffic.BUS_COUNT + pidx * 2;
                lampBox(sbase, x, z, sy, cy, 0.28, barY, barZ, 0.56, 0.045, 0.13, rotY, redOn ? _cStrobeRedOn : _cStrobeRedOff);
                lampBox(sbase + 1, x, z, sy, cy, -0.28, barY, barZ, 0.56, 0.045, 0.13, rotY, blueOn ? _cStrobeBlueOn : _cStrobeBlueOff);
            }
        }

        // Wheel w at local (lx, lz) from the car centre; front wheels yaw by steer.
        private function writeWheel(slot:int, x:Number, z:Number, sy:Number, cy:Number,
                                    lx:Number, lz:Number, wr:Number, rotY:Number, steer:Number,
                                    hr:Number, hg:Number, hb:Number):void
        {
            var wx:Number = x + lx * cy + lz * sy;
            var wz:Number = z - lx * sy + lz * cy;
            _wheels.boxAt(slot, wx, wr, wz, 0.24, wr * 2, wr * 2, rotY + steer);
            _hubs.boxAt(slot, wx, wr, wz, 0.26, wr * 1.36, wr * 1.36, rotY + steer);
            _hubs.colorAt(slot, hr, hg, hb);
        }

        private function lampBox(slot:int, x:Number, z:Number, sy:Number, cy:Number,
                                 lx:Number, ly:Number, lz:Number,
                                 sx:Number, sy2:Number, sz2:Number, rotY:Number, col:Vector.<Number>):void
        {
            var wx:Number = x + lx * cy + lz * sy;
            var wz:Number = z - lx * sy + lz * cy;
            _lamps.boxAt(slot, wx, ly, wz, sx, sy2, sz2, rotY);
            _lamps.colorAt(slot, col[0], col[1], col[2]);
        }

        private function writeBus(v:TVeh, i:int, clock:Number):void
        {
            var spec:Object = MODELS["bus"] as Object;
            var zf:Number = 5.90;
            var zr:Number = -6.22;
            var L:Number = zf - zr;         // 12.12
            var W:Number = 2.60;
            var wob:Number = 3.6;
            var wx:Number = 1.12;
            var wr:Number = 0.50;
            var rotY:Number = v.yaw + v.yawOffset;
            var sy:Number = Math.sin(rotY);
            var cy:Number = Math.cos(rotY);
            var x:Number = v.x;
            var z:Number = v.z;
            var bidx:int = i - Traffic.CAR_COUNT;

            // liveries (bus.js: 4-slot cycle): 0/2 current MTA blue+gold, 1 SBS cyan,
            // 3 legacy white+blue
            var slot4:int = v.variant % 4;
            var bodyHex:uint = 0x16358a;
            var accentHex:uint = 0xf0b21a;
            var signCyan:Boolean = false;
            if (slot4 == 1)
            {
                bodyHex = 0x1a88e0;
                accentHex = 0x1fb8d0;
                signCyan = true;
            }
            else if (slot4 == 3)
            {
                bodyHex = 0xedf1f6;
                accentHex = 0x0055b3;
            }

            var bslot:int = i * 3;
            // main body 0.35 .. 2.98
            _body.boxAt(bslot, x, 1.665, z, W, 2.63, L, rotY);
            _body.colorAt(bslot, v.paintR, v.paintG, v.paintB);
            // roof accent cap (accent colour) + dark skirt
            _body.boxAt(bslot + 1, x, 3.02, z, W - 0.24, 0.10, L - 0.7, rotY);
            _body.colorAt(bslot + 1, v.roofR, v.roofG, v.roofB);
            _body.boxAt(bslot + 2, x, 0.46, z, W + 0.04, 0.28, L - 0.1, rotY);
            _body.colorAt(bslot + 2, v.hubR, v.hubG, v.hubB);

            // window band, slightly proud of the body sides
            _busGlass.boxAt(bidx, x, 1.86, z, W + 0.03, 0.95, L - 1.5, rotY);
            _busGlass.colorAt(bidx, v.glassR, v.glassG, v.glassB);

            _under.boxAt(i, x, 0.18, z, W - 0.4, 0.30, L - 1.2, rotY);

            var wslot:int = i * 4;
            writeWheel(wslot, x, z, sy, cy, wx, wob, wr, rotY, v.steer, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 1, x, z, sy, cy, -wx, wob, wr, rotY, v.steer, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 2, x, z, sy, cy, wx, -wob, wr, rotY, 0, v.hubR, v.hubG, v.hubB);
            writeWheel(wslot + 3, x, z, sy, cy, -wx, -wob, wr, rotY, 0, v.hubR, v.hubG, v.hubB);

            var lslot:int = i * 8;
            var hazard:Boolean = clock < v.shaken;
            var blinkOn:Boolean = (v.blink != 0 || hazard) && (clock + v.blinkPhase) % 0.8 <= 0.4;
            var leftOn:Boolean = blinkOn && (v.blink < 0 || hazard);
            var rightOn:Boolean = blinkOn && (v.blink > 0 || hazard);
            var brake:Boolean = v.acc < -0.8 || v.speed < 0.3;
            // headlamps: 0.89, 0.78 at zFront; tail stack 1.05, 1.0 at zRear
            lampBox(lslot, x, z, sy, cy, 0.89, 0.78, zf + 0.02, 0.24, 0.14, 0.06, rotY, _cHead);
            lampBox(lslot + 1, x, z, sy, cy, -0.89, 0.78, zf + 0.02, 0.24, 0.14, 0.06, rotY, _cHead);
            lampBox(lslot + 2, x, z, sy, cy, 1.05, 1.0, zr - 0.02, 0.14, 0.28, 0.05, rotY, brake ? _cTailBrake : _cTailIdle);
            lampBox(lslot + 3, x, z, sy, cy, -1.05, 1.0, zr - 0.02, 0.14, 0.28, 0.05, rotY, brake ? _cTailBrake : _cTailIdle);
            lampBox(lslot + 4, x, z, sy, cy, 1.12, 0.78, zf + 0.02, 0.10, 0.10, 0.06, rotY, leftOn ? _cTurn : _cOff);
            lampBox(lslot + 5, x, z, sy, cy, -1.12, 0.78, zf + 0.02, 0.10, 0.10, 0.06, rotY, rightOn ? _cTurn : _cOff);
            lampBox(lslot + 6, x, z, sy, cy, 1.05, 1.30, zr - 0.02, 0.10, 0.10, 0.05, rotY, leftOn ? _cTurn : _cOff);
            lampBox(lslot + 7, x, z, sy, cy, -1.05, 1.30, zr - 0.02, 0.10, 0.10, 0.05, rotY, rightOn ? _cTurn : _cOff);

            // destination sign: front panel 1.94 x 0.27 at y 2.56 (bus.js:150-180).
            // Batch 31: the text is a CanvasTexture rollsign, so it lives in its own
            // unlit mapped batch instead of the flat-coloured _lamps batch.
            var swx:Number = x + (zf + 0.05) * sy;
            var swz:Number = z + (zf + 0.05) * cy;
            _busSign.boxAt(bidx, swx, 2.56, swz, 1.94, 0.27, 0.05, rotY);
        }
    }
}
