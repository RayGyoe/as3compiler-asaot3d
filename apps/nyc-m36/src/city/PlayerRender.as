// PlayerRender -- the draw side of the batch-25 third-person player entities
// (the reference's ThirdPersonControllerManager entity meshes).
//
// Source: temp/refnew/slop/js/controllers.js
//    512- 627  createCarEntity        (NYC yellow taxi: chassisPivot, wheels,
//                                     lamp state, roof topper)
//    632- 786  createCyclistEntity   (road bike: leanPivot, wheels, frame tubes,
//                                     crank + pedals, rider + helmet)
//    791- 869  createHelicopterEntity(tiltPivot, main/tail rotor pivots, nav strobes)
//   1109-1115  the rotor phase integration (MAIN_ROTOR / TAIL_ROTOR rates)
//   1283-1331  updateCar             (chassisPitch/Roll/Heave, steer, wheelSpin + 0.55)
//   1386-1398  updateCyclist         (lean about z, wheelDelta = speed/0.35*dt,
//                                     crankPivot.rotation.x = pedalPhase, level pedals)
//   1444-1451  updateHelicopter      (tiltPivot pitch/roll + the bob in y)
// and temp/refnew/slop/js/helicopter.js 120-295 (fuselage / cowling / fin /
// stabiliser / skid stations, MAIN_ROTOR 5.2 rev/s, TAIL_ROTOR 6x, livery colours).
//
// HOW IT IS DRAWN. Four DynMesh batches (per-instance transforms + quaternion +
// iColor, see DynMesh) plus one PedRender for the two human bodies:
//
//   _body   lit,    SHAPE_BOX, castShadow  -- every "solid" box: taxi body/roof,
//                                            bike frame/cranks/pedals, helmet,
//                                            helicopter fuselage/fins/skids/rotors
//   _glass  lit,    SHAPE_TAPER, no shadow -- the taxi glasshouse (raked screens
//                                            + tumblehome, the only taper shape)
//   _cyl    lit,    SHAPE_CYL_X, no shadow -- 8-sided wheel/axle prisms: taxi
//                                            tyres + hubs, bike tyres + rims
//   _lamps  UNLIT,  SHAPE_BOX, no shadow   -- emissive boxes: taxi head/tail/turn
//                                            lamps + roof sign, bike tail LED +
//                                            head lamp, helicopter nav strobes
//
// Quaternions. DynMesh.partAt writes ONE quaternion per slot (there is no
// per-instance hierarchy), so the reference's nested Object3D rotations are
// composed HERE, by hand, per part:
//     taxi    qY(heading) * qX(pitch) * qZ(roll)      + heaveY on y  (chassis)
//     wheels  qY(heading) * qY(steer) * qX(spin)      (front), qY(heading)*qX(spin+0.55) (rear)
//     bike    qY(heading) * qZ(leanAngle)             * the part's own qX(q..)
//     heli    qY(heading) * qX(tiltPitch) * qZ(tiltRoll) + renderBobY on y
// The heading/yaw convention is TrafficRender's: a local (x, z) offset rotates to
// world (x cos + z sin, -x sin + z cos), i.e. local +z is forward.
//
// APPROXIMATED / NOT REPRESENTABLE (the kit has boxes, a trapezoid prism, an
// 8-sided x-cylinder and boxes-with-quaternions only -- no loft builder, no
// torus, no transparent sweep-shaded rotor disc, no TSL node materials, no
// per-entity lights; threejs-gap.md §4):
//   * Lofted taxi body (cars.js bodyProfile/bodyStations, ~45 stations + the
//     850-line car shader) -> TrafficRender's box recipe from the same
//     BODY_SPECS numbers: lower slab + SHAPE_TAPER glasshouse + roof cap. No
//     curvature, no T&LC medallion / fare decals, no NY plates, no wing mirrors,
//     no separate reverse lamps, no brake/turn lens detail.
//   * Lofted helicopter body (13-station fuselage, 6-station cowling, airfoil
//     fin/stabiliser, tubular skids, pitot) -> boxes sized from those stations.
//     The livery (navy/white split along y = 1.00 - 0.085*z, gold ribbon, red
//     pinstripe, door seams, slatted intake grille, gold rotor-blade tips) is
//     reduced to per-box navy/white/anthracite colours.
//   * Torus wheels (TorusGeometry 0.35/0.038, rim 0.31/0.018) -> SHAPE_CYL_X
//     prisms; no lathe tyre profile, no 5-spoke alloys.
//   * ROTOR DISCS ARE GONE. The reference draws each rotor as a transparent ring
//     whose opacity is a `sweep` uniform (motion blur over the shutter). Without
//     that uniform the blades are drawn SHARP at their true 5.2 rev/s (32.67
//     rad/s) and 6x that on the tail (196.04 rad/s), which aliases into a
//     strobe at 60 fps, and there is no coning either (coning 0.05). The blades
//     themselves are the reference's 4 blades as 2 crossed boxes (main: chord
//     0.26, span 9.81; tail: chord 0.13, span 1.60).
//   * Lamps: the reference's taxi headlamps / bike head lamp are SpotLights that
//     illuminate the street; we can only draw the emissive boxes (as
//     TrafficRender does for the fleet). The unlit pass writes uColor * vColor
//     with NO tone map, so the lamp colours are the reference's emissive
//     constants run through ACES(exposure 1.30) + the sRGB encode HERE, exactly
//     as TrafficRender.display does, and the brightness factor k is a fixed
//     mid value (the reference drives it from the night factor, which this
//     contract has no hook for -- see NIGHT_MIX).
//   * Turn indicators: the player entity carries no blink phase, so the turn
//     lenses stay in the fleet's unlit "off" colour.
//   * The bike's saddle (CapsuleGeometry) and helmet (SphereGeometry 0.125
//     scaled 0.95/0.68/1.28) are boxes; the frame tubes (CylinderGeometry) are
//     boxes along the same axis; no contact-shadow planes.
//   * The bike handlebar is the reference's 0.48 m cylinder; the GRIPS the rider
//     holds are gripHalf = 0.22 apart (0.44 m), posed by PedRig.ride(), not
//     geometry here.
//   * e.lastSparkVn (the reference's collision spark flash, controllers.js
//     lastCollisionSpark) is not drawn.
//
// ---- DynMesh slot layout (all slots rewritten every frame) ----------------
//
// _body  (41 slots, SHAPE_BOX, lit, castShadow)
//    00 taxi lower body slab             14 heli nose                        28 heli boarding step stbd
//    01 taxi roof cap                    15 heli cabin navy belly            29 heli skid cross-tube front
//    02 taxi underbody sill              16 heli cabin white waist           30 heli skid cross-tube rear
//    03 bike top tube                    17 heli engine cowling              31 heli exhaust port
//    04 bike down tube                   18 heli cockpit glass               32 heli exhaust starboard
//    05 bike seat tube                   19 heli tail boom                   33 heli rotor mast
//    06 bike fork                        20 heli upper tail fin              34 heli swashplate
//    07 bike saddle                      21 heli ventral fin                 35 heli rotor hub cap
//    08 bike handlebar                   22 heli stabiliser wing             36 heli main blade pair A
//    09 bike crank arm +x                23 heli winglet port                37 heli main blade pair B
//    10 bike crank arm -x                24 heli winglet starboard           38 heli tail rotor hub
//    11 bike pedal +x                    25 heli skid port                   39 heli tail blade pair A
//    12 bike pedal -x                    26 heli skid starboard              40 heli tail blade pair B
//    13 rider helmet                     27 heli boarding step port
//
// _glass (1 slot, SHAPE_TAPER, lit, castShadow off)
//     0 taxi glasshouse
//
// _cyl   (12 slots, SHAPE_CYL_X, lit, castShadow off)
//     0/1 taxi FL tyre/hub   2/3 taxi FR tyre/hub   4/5 taxi RL tyre/hub
//     6/7 taxi RR tyre/hub   8/9 bike front tyre/rim   10/11 bike rear tyre/rim
//
// _lamps (14 slots, SHAPE_BOX, UNLIT, castShadow off)
//     0 taxi head +x    1 taxi head -x    2 taxi tail +x   3 taxi tail -x
//     4 taxi turn FL    5 taxi turn FR    6 taxi turn RL   7 taxi turn RR
//     8 taxi roof sign  9 bike tail LED  10 bike head lamp
//    11 heli nav port (red)  12 heli nav starboard (green)  13 heli tail beacon
//
// _ped (PedRender, 16 near + 6 far batches of its own, castShadow off):
//     slot 0 = ctl.personRig, slot 1 = ctl.riderRig (both distance 0 = near tier).
//
// 68 instances in all (41 + 1 + 12 + 14), well inside the ~120 budget.
//
// WHAT IT READS FROM Controllers: ctl.personRig, ctl.riderRig (PedRig) and the
// three PlayerEntity fields ctl.car / ctl.cyclist / ctl.helicopter (the
// reference's entities.{car,cyclist,helicopter}); any of them may be null and is
// then skipped. Per entity: x, y, z, heading, speed, plus steerAngle / wheelSpin
// / pitch / roll / heaveY / braking / reversing (car), leanAngle / pedalPhase
// (cyclist) and tiltPitch / tiltRoll / renderBobY (helicopter).
package city
{
    import asaot.three.core.Object3D;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class PlayerRender
    {
        // ---- batch capacities (fixed; unused slots collapse to zero size) ----
        private static const BODY_SLOTS:int = 41;
        private static const GLASS_SLOTS:int = 1;
        private static const CYL_SLOTS:int = 12;
        private static const LAMP_SLOTS:int = 14;

        // ---- _body slot indices ----
        private static const S_TAXI_SLAB:int = 0;
        private static const S_TAXI_ROOF:int = 1;
        private static const S_TAXI_SILL:int = 2;
        private static const S_BIKE_TOP:int = 3;
        private static const S_BIKE_DOWN:int = 4;
        private static const S_BIKE_SEAT:int = 5;
        private static const S_BIKE_FORK:int = 6;
        private static const S_BIKE_SADDLE:int = 7;
        private static const S_BIKE_BAR:int = 8;
        private static const S_BIKE_CRANK_A:int = 9;
        private static const S_BIKE_CRANK_B:int = 10;
        private static const S_BIKE_PEDAL_A:int = 11;
        private static const S_BIKE_PEDAL_B:int = 12;
        private static const S_RIDER_HELMET:int = 13;
        private static const S_HELI_NOSE:int = 14;
        private static const S_HELI_CABIN_LOW:int = 15;
        private static const S_HELI_CABIN_UP:int = 16;
        private static const S_HELI_COWL:int = 17;
        private static const S_HELI_GLASS:int = 18;
        private static const S_HELI_BOOM:int = 19;
        private static const S_HELI_FIN_UP:int = 20;
        private static const S_HELI_FIN_LOW:int = 21;
        private static const S_HELI_STAB:int = 22;
        private static const S_HELI_WINGLET_P:int = 23;
        private static const S_HELI_WINGLET_S:int = 24;
        private static const S_HELI_SKID_P:int = 25;
        private static const S_HELI_SKID_S:int = 26;
        private static const S_HELI_STEP_P:int = 27;
        private static const S_HELI_STEP_S:int = 28;
        private static const S_HELI_TUBE_F:int = 29;
        private static const S_HELI_TUBE_R:int = 30;
        private static const S_HELI_EXH_P:int = 31;
        private static const S_HELI_EXH_S:int = 32;
        private static const S_HELI_MAST:int = 33;
        private static const S_HELI_SWASH:int = 34;
        private static const S_HELI_HUB:int = 35;
        private static const S_HELI_BLADE_A:int = 36;
        private static const S_HELI_BLADE_B:int = 37;
        private static const S_HELI_TAIL_HUB:int = 38;
        private static const S_HELI_TAIL_A:int = 39;
        private static const S_HELI_TAIL_B:int = 40;

        // ---- _cyl slot indices ----
        private static const C_TAXI_WHEEL:int = 0;   // 4 wheels x 2 slots (tyre, hub)
        private static const C_BIKE_WHEEL:int = 8;   // 2 wheels x 2 slots (tyre, rim)

        // ---- _lamps slot indices ----
        private static const L_TAXI_HEAD_L:int = 0;
        private static const L_TAXI_HEAD_R:int = 1;
        private static const L_TAXI_TAIL_L:int = 2;
        private static const L_TAXI_TAIL_R:int = 3;
        private static const L_TAXI_TURN_FL:int = 4;
        private static const L_TAXI_TURN_FR:int = 5;
        private static const L_TAXI_TURN_RL:int = 6;
        private static const L_TAXI_TURN_RR:int = 7;
        private static const L_TAXI_SIGN:int = 8;
        private static const L_BIKE_LED:int = 9;
        private static const L_BIKE_HEAD:int = 10;
        private static const L_HELI_NAV_P:int = 11;
        private static const L_HELI_NAV_S:int = 12;
        private static const L_HELI_BEACON:int = 13;

        // ---- BODY_SPECS.taxi (cars.js) as TrafficRender's MODELS table carries it
        private static const T_ZF:Number = 2.22;
        private static const T_ZR:Number = -2.28;
        private static const T_HW:Number = 0.948;
        private static const T_WZ:Number = 1.40;
        private static const T_WX:Number = 0.80;
        private static const T_WR:Number = 0.35;
        private static const T_ROOF:Number = 1.445;
        private static const T_SHIFT:Number = -0.30;
        private static const T_GFRAC:Number = 0.50;
        // lampSummary (head pair, tail pair)
        private static const T_HX:Number = 0.61;
        private static const T_HY:Number = 0.72;
        private static const T_HWW:Number = 0.125;
        private static const T_HWH:Number = 0.052;
        private static const T_TX:Number = 0.64;
        private static const T_TY:Number = 0.802;
        private static const T_TW:Number = 0.08;
        private static const T_TH:Number = 0.1105;

        // ---- bike frame (controllers.js:715-721 bikeFrame) ----
        private static const B_SEAT_Z:Number = -0.28;
        private static const B_SEAT_Y:Number = 0.98;
        private static const B_BARS_Y:Number = 0.98;
        private static const B_BARS_Z:Number = 0.40;
        private static const B_BRACKET_Y:Number = 0.34;
        private static const B_BRACKET_Z:Number = -0.145;
        private static const B_CRANK:Number = 0.17;
        private static const B_WHEEL_Y:Number = 0.38;
        private static const B_WHEEL_Z:Number = 0.58;

        // ---- rotors (helicopter.js:288-295) ----
        // MAIN_ROTOR.rate = 2 * PI * 5.2, TAIL_ROTOR.rate = 6x that.
        private static const MAIN_RATE:Number = 32.67256359733385;
        private static const TAIL_RATE:Number = 196.0353815840031;
        private static const TAU:Number = 6.283185307179586;
        private static const HELI_MAIN_Y:Number = 2.66;
        private static const HELI_MAIN_Z:Number = -0.35;
        private static const HELI_TAIL_X:Number = 0.18;
        private static const HELI_TAIL_Y:Number = 2.02;
        private static const HELI_TAIL_Z:Number = -5.62;

        // The unlit lamp colours are the reference's emissive constants scaled by
        // a night factor (0 = noon, 1 = midnight) that this contract does not
        // pass in, so a fixed mid value is used.
        private static const NIGHT_MIX:Number = 0.5;
        // App exposure for the ACES curve, the same 1.30 TrafficRender bakes in.
        private static const EXPOSURE:Number = 1.30;

        // Reference emission constants (same values TrafficRender uses).
        private static const C_HEAD:uint = 0xfff8ec;
        private static const C_TAIL:uint = 0xff0c16;
        private static const C_OFF:uint = 0x1a1214;
        private static const C_TOPPER:uint = 0xfff3c4;
        private static const C_BIKE_LED:uint = 0xff1e26;
        private static const C_BIKE_HEAD:uint = 0xf2f7ff;
        private static const C_NAV_RED:uint = 0xff2b2b;
        private static const C_NAV_GREEN:uint = 0x22ff66;
        private static const C_BEACON:uint = 0xff3b2b;

        public var group:Group;

        private var _body:DynMesh;
        private var _glass:DynMesh;
        private var _cyl:DynMesh;
        private var _lamps:DynMesh;
        private var _door:DynMesh;
        private var _plate:DynMesh;
        private var _heliDecal:DynMesh;
        private var _ped:PedRender;

        // Locally accumulated phases: the reference keeps these on the entity
        // (wheelSpin for the car comes from the caller; the bike's wheels and
        // both rotors are integrated here from dt / speed).
        private var _bikeSpin:Number = 0;
        private var _mainRotor:Number = 0;
        private var _tailRotor:Number = 0;

        // ---- colours: lit parts are LINEAR (iColor multiplies the white base
        // before the lit FS's ACES + sRGB encode); lamp parts are DISPLAY values
        // (the unlit FS writes uColor * vColor with no tone map).
        private var _cTaxiPaint:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTaxiRoof:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cUnder:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cGlass:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTyre:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cChrome:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cBikeFrame:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cSaddle:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHelmet:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliNavy:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliWhite:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliGlass:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliSkid:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliExhaust:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cHeliRotor:Vector.<Number> = new Vector.<Number>(3, true);

        private var _cHead:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTailIdle:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTailBrake:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTailRev:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cOff:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cTopper:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cBikeLed:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cBikeHead:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cNavRed:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cNavGreen:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cBeacon:Vector.<Number> = new Vector.<Number>(3, true);
        private var _cWhite:Vector.<Number> = new Vector.<Number>(3, true);

        // ---- quaternion / position scratch (the reference uses THREE.Quaternion;
        // the math is spelled out here, allocation-free, as PedRig does).
        private static var _qBase:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _q0:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _q1:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qOut:Vector.<Number> = new Vector.<Number>(4, true);
        // identity local orientation for the parts that carry no rotation of
        // their own (the DynMesh default) -- _qId[3] = 1, set in the ctor
        private static var _qId:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _v:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _bp:Vector.<Number> = new Vector.<Number>(3, true);

        public function PlayerRender(root:Object3D)
        {
            group = new Group();
            group.name = "player";
            _qId[0] = 0;
            _qId[1] = 0;
            _qId[2] = 0;
            _qId[3] = 1;

            // --- lit materials: white base, colour comes from the per-instance
            // iColor (the fleet's pattern, TrafficRender).
            var bodyMat:MeshStandardMaterial = new MeshStandardMaterial();
            bodyMat.name = "player-body-mat";
            bodyMat.color.setHex(0xffffff);
            bodyMat.roughness = 0.55;
            bodyMat.metalness = 0.10;
            bodyMat.map = CityTextures.carPaint();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "player-glass-mat";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.20;
            glassMat.metalness = 0.0;
            glassMat.map = CityTextures.carGlass();

            // tyres, hubs, rims: one batch, the finish difference is the tint
            var cylMat:MeshStandardMaterial = new MeshStandardMaterial();
            cylMat.name = "player-wheel-mat";
            cylMat.color.setHex(0xffffff);
            cylMat.roughness = 0.72;
            cylMat.metalness = 0.0;
            cylMat.map = CityTextures.tireTread();

            // --- unlit material: the lamp boxes (uColor white, iColor = display)
            var lampMat:MeshBasicMaterial = new MeshBasicMaterial();
            lampMat.name = "player-lamps-mat";
            lampMat.color.setHex(0xffffff);

            _body = new DynMesh(BODY_SLOTS, bodyMat, "player-body");
            group.add(_body.mesh);

            _glass = new DynMesh(GLASS_SLOTS, glassMat, "player-glass", DynMesh.SHAPE_TAPER);
            _glass.mesh.castShadow = false;
            group.add(_glass.mesh);

            _cyl = new DynMesh(CYL_SLOTS, cylMat, "player-wheels", DynMesh.SHAPE_CYL_X);
            _cyl.mesh.castShadow = false;
            group.add(_cyl.mesh);

            _lamps = new DynMesh(LAMP_SLOTS, lampMat, "player-lamps");
            _lamps.mesh.castShadow = false;
            group.add(_lamps.mesh);

            // Batch 31: taxi door decals and NY plates, plus the helicopter livery
            // band. Each is a thin box carrying a CanvasTexture; DynMesh maps the
            // full 0..1 UV on every face, so the visible +/-X or +/-Z face shows
            // the decal. Casts no shadow like the rest of the player batches.
            var doorMat:MeshStandardMaterial = new MeshStandardMaterial();
            doorMat.name = "player-door-mat";
            doorMat.color.setHex(0xffffff);
            doorMat.roughness = 0.30;
            doorMat.metalness = 0.05;
            doorMat.map = CityTextures.taxiDoor();
            _door = new DynMesh(2, doorMat, "player-taxi-doors");
            _door.mesh.castShadow = false;
            group.add(_door.mesh);

            var plateMat:MeshStandardMaterial = new MeshStandardMaterial();
            plateMat.name = "player-plate-mat";
            plateMat.color.setHex(0xffffff);
            plateMat.roughness = 0.36;
            plateMat.metalness = 0.25;
            plateMat.map = CityTextures.nyPlate();
            _plate = new DynMesh(2, plateMat, "player-taxi-plates");
            _plate.mesh.castShadow = false;
            group.add(_plate.mesh);

            var heliDecalMat:MeshStandardMaterial = new MeshStandardMaterial();
            heliDecalMat.name = "player-heli-decal-mat";
            heliDecalMat.color.setHex(0xffffff);
            heliDecalMat.roughness = 0.42;
            heliDecalMat.metalness = 0.10;
            heliDecalMat.map = CityTextures.heliDecal();
            _heliDecal = new DynMesh(2, heliDecalMat, "player-heli-decal");
            _heliDecal.mesh.castShadow = false;
            group.add(_heliDecal.mesh);

            // The two human bodies (the player's walker and the cyclist's rider)
            // go through PedRender, which owns its own near/far batches.
            // Batch 25: one walker + one rider at most, so a 4-slot grid instead of
            // the crowd's 512 (same draw, 1/128 of the per-frame upload).
            _ped = new PedRender(group, 4);

            // ---- colour table
            _cWhite[0] = 1; _cWhite[1] = 1; _cWhite[2] = 1;
            lin(0xffbe14, _cTaxiPaint);        // createLoftedCarMaterial(spec, 0xffbe14)
            lin(0xd9a211, _cTaxiRoof);         // the roof cap, a shade under the body paint
            lin(0x14171c, _cUnder);
            lin(0x1b2530, _cGlass);
            lin(0x181a1e, _cTyre);             // bike tireMat 0x181a1e (car tyres, darker)
            lin(0xe0e8f0, _cChrome);           // bike chromeMat, and the taxi hub discs
            lin(0x0078e8, _cBikeFrame);        // createCarPaintMaterial(0x0078e8)
            lin(0x1c2028, _cSaddle);           // bike shortsMat
            lin(0xf4f7fb, _cHelmet);           // bike helmetMat
            lin(0x132c58, _cHeliNavy);         // helicopter.js navyPaint
            lin(0xf4f7fb, _cHeliWhite);        // helicopter.js whitePaint
            lin(0x102234, _cHeliGlass);        // helicopter.js glassCol
            lin(0x22272e, _cHeliSkid);         // helicopter.js skidCol
            lin(0x484f58, _cHeliExhaust);      // helicopter.js exhaustCol
            lin(0x1e232a, _cHeliRotor);        // helicopter.js rotorCol

            // lamp display colours, at NIGHT_MIX on the reference's curves
            var n:Number = NIGHT_MIX;
            // headlamps: 1.3 by day .. 2.9 at midnight (one box per side)
            unlit(C_HEAD, 1.3 + 1.6 * n, _cHead);
            // tail: redLens * (brake*2.3 + night*0.55 + 0.24)
            unlit(C_TAIL, 0.24 + 0.55 * n, _cTailIdle);
            unlit(C_TAIL, 2.3 + 0.55 * n + 0.24, _cTailBrake);
            // reversing: the reference lights separate reverse lamps (carState.w);
            // we have no reverse-lamp box, so the tail pair brightens a little.
            unlit(C_TAIL, 1.1 + 0.55 * n, _cTailRev);
            unlit(C_OFF, 0.6, _cOff);
            // taxi topper: panel*(night*0.9 + 0.3) + end*0.7
            unlit(C_TOPPER, 1.0 + 0.9 * n, _cTopper);
            // bike LED / head lamp and the helicopter strobes are MeshBasicNode
            // materials, i.e. authored colours, k = 1.
            unlit(C_BIKE_LED, 1.0, _cBikeLed);
            unlit(C_BIKE_HEAD, 1.0, _cBikeHead);
            unlit(C_NAV_RED, 1.0, _cNavRed);
            unlit(C_NAV_GREEN, 1.0, _cNavGreen);
            unlit(C_BEACON, 1.0, _cBeacon);

            if (root != null) root.add(group);
        }

        // ------------------------------------------------------------ frame draw

        // Draw all four player entities at their own positions. `elapsed` is not
        // needed: the rotor and bike-wheel phases are integrated from dt, the
        // helicopter's bob arrives as e.renderBobY.
        // Commit a batch and hide it when this mode wrote nothing (an empty draw
        // call is pure overhead; commit() once hides the previous mode's slots).
        private static function show(m:DynMesh):void
        {
            var used:int = m.usedCount();
            if (used == 0 && !m.mesh.visible) return;
            m.commit();
            m.mesh.visible = used > 0;
        }

        public function draw(ctl:Controllers, dt:Number, elapsed:Number):void
        {
            if (ctl == null) return;
            if (dt < 0) dt = 0;
            // a long hitch must not jump the rotors a random fraction of a turn
            if (dt > 0.1) dt = 0.1;

            _body.reset();
            _glass.reset();
            _cyl.reset();
            _lamps.reset();
            _door.reset();
            _plate.reset();
            _heliDecal.reset();

            // Only the active entity is drawn: Controllers poses the active one and
            // leaves the other three at the spawn point (controllers.js hides their
            // meshes; here the mode check is the visibility test).
            var mode:String = ctl.activeMode;
            if (ctl.car != null && mode == "car") writeCar(ctl.car);
            if (ctl.cyclist != null && mode == "cyclist") writeBike(ctl.cyclist, dt);
            if (ctl.helicopter != null && mode == "helicopter") writeHeli(ctl.helicopter, dt, ctl.renderBobY);
            if (ctl.riderRig != null && mode == "cyclist") writeHelmet(ctl.riderRig);

            show(_body);
            show(_glass);
            show(_cyl);
            show(_lamps);
            show(_door);
            show(_plate);
            show(_heliDecal);

            // The two bodies go in ONE begin()/end() pair: begin() resets the
            // slot counters, so a second pair would overwrite the first with the
            // rider. Distance 0 = near tier for both.
            _ped.begin();
            if (ctl.personRig != null && mode == "person") _ped.add(ctl.personRig, 0);
            if (ctl.riderRig != null && mode == "cyclist") _ped.add(ctl.riderRig, 0);
            _ped.end();
        }

        // ------------------------------------------------------------------ taxi

        private function writeCar(e:PlayerEntity):void
        {
            // chassisPivot: root(yaw heading) * chassis(pitch about x, roll about z)
            // plus heaveY in y (controllers.js:1309-1315).
            qAxis(_qBase, 0, 1, 0, e.heading);
            qAxis(_q0, 1, 0, 0, e.pitch);
            qMul(_qBase, _qBase, _q0);
            qAxis(_q0, 0, 0, 1, e.roll);
            qMul(_qBase, _qBase, _q0);
            _bp[0] = e.x;
            _bp[1] = e.y + e.heaveY;
            _bp[2] = e.z;

            var w:Number = 2 * T_HW;                 // 1.896 m
            var len:Number = T_ZF - T_ZR;            // 4.50 m
            var belt:Number = 0.30 + (T_ROOF - 0.30) * 0.62;
            var slabH:Number = belt - 0.30;

            // lower body slab + underbody sill
            put(_body, S_TAXI_SLAB, 0, 0.30 + slabH * 0.5, 0, w, slabH, len, _qId, _cTaxiPaint);
            put(_body, S_TAXI_SILL, 0, 0.22, 0, w - 0.22, 0.28, len * 0.86, _qId, _cUnder);

            // Batch 31: door decal (0.72 x 0.28 centred between the shut lines,
            // doors 0.82..-0.38) and NY plates at the reference heights 0.485 /
            // 0.772. Thin shells sit just outside the slab so they never z-fight.
            var doorZ:Number = 0.22;
            var doorY:Number = 0.30 + slabH * 0.5;
            put(_door, 0, T_HW + 0.003, doorY, doorZ, 0.006, 0.28, 0.72, _qId, _cWhite);
            put(_door, 1, -(T_HW + 0.003), doorY, doorZ, 0.006, 0.28, 0.72, _qId, _cWhite);
            put(_plate, 0, 0, 0.485, T_ZF + 0.008, 0.34, 0.15, 0.012, _qId, _cWhite);
            put(_plate, 1, 0, 0.772, T_ZR - 0.008, 0.34, 0.15, 0.012, _qId, _cWhite);

            // glasshouse: the ONE tapered shape (raked screens, tumblehome),
            // shifted T_SHIFT back like TrafficRender's car cabin
            var glen:Number = len * T_GFRAC;
            var gTop:Number = T_ROOF - 0.06;
            put(_glass, 0, 0, belt - 0.02 + (gTop - belt + 0.02) * 0.5, T_SHIFT,
                w - 0.12, gTop - belt + 0.02, glen, _qId, _cGlass);

            // roof cap
            put(_body, S_TAXI_ROOF, 0, gTop + 0.035, T_SHIFT, w * 0.80, 0.07, len * 0.36,
                _qId, _cTaxiRoof);

            // ---- lamps (chassis frame, like the reference's chassisPivot children)
            var tail:Vector.<Number> = _cTailIdle;
            if (e.braking) tail = _cTailBrake;
            else if (e.reversing) tail = _cTailRev;
            var hzz:Number = T_ZF + 0.02;
            var tzz:Number = T_ZR - 0.02;
            put(_lamps, L_TAXI_HEAD_L, T_HX, T_HY, hzz, T_HWW * 2, T_HWH * 2, 0.05, _qId, _cHead);
            put(_lamps, L_TAXI_HEAD_R, -T_HX, T_HY, hzz, T_HWW * 2, T_HWH * 2, 0.05, _qId, _cHead);
            put(_lamps, L_TAXI_TAIL_L, T_TX, T_TY, tzz, T_TW * 2, T_TH * 2, 0.05, _qId, tail);
            put(_lamps, L_TAXI_TAIL_R, -T_TX, T_TY, tzz, T_TW * 2, T_TH * 2, 0.05, _qId, tail);
            put(_lamps, L_TAXI_TURN_FL, T_HX + T_HWW + 0.08, T_HY, hzz, 0.09, 0.09, 0.05, _qId, _cOff);
            put(_lamps, L_TAXI_TURN_FR, -(T_HX + T_HWW + 0.08), T_HY, hzz, 0.09, 0.09, 0.05, _qId, _cOff);
            put(_lamps, L_TAXI_TURN_RL, T_TX + T_TW + 0.06, T_TY, tzz, 0.09, 0.09, 0.05, _qId, _cOff);
            put(_lamps, L_TAXI_TURN_RR, -(T_TX + T_TW + 0.06), T_TY, tzz, 0.09, 0.09, 0.05, _qId, _cOff);
            // taxi roof topper: 1.06 long, 0.33 high, 0.20 wide, z = -0.515, lift 0.05
            put(_lamps, L_TAXI_SIGN, 0, T_ROOF + 0.05 + 0.165, -0.515, 0.20, 0.33, 1.06,
                _qId, _cTopper);

            // ---- wheels: children of the entity ROOT, so no chassis pitch/roll/heave
            qAxis(_qBase, 0, 1, 0, e.heading);
            _bp[0] = e.x;
            _bp[1] = e.y;
            _bp[2] = e.z;
            // front (-steer) / rear; the reference sets tire.rotation.x =
            // wheelSpin + (front ? 0 : 0.55) and steerPivot.rotation.y = steer.
            writeWheel(C_TAXI_WHEEL, T_WX, T_WR, T_WZ, e.steerAngle, e.wheelSpin,
                       0.24, T_WR, 0.26, T_WR * 0.68, _cChrome);
            writeWheel(C_TAXI_WHEEL + 2, -T_WX, T_WR, T_WZ, e.steerAngle, e.wheelSpin,
                       0.24, T_WR, 0.26, T_WR * 0.68, _cChrome);
            writeWheel(C_TAXI_WHEEL + 4, T_WX, T_WR, -T_WZ, 0, e.wheelSpin + 0.55,
                       0.24, T_WR, 0.26, T_WR * 0.68, _cChrome);
            writeWheel(C_TAXI_WHEEL + 6, -T_WX, T_WR, -T_WZ, 0, e.wheelSpin + 0.55,
                       0.24, T_WR, 0.26, T_WR * 0.68, _cChrome);
        }

        // One wheel: two _cyl slots (tyre, hub/rim) sharing one transform. The
        // reference nests steerPivot(rotation.y = steer) -> tire(rotation.x =
        // spin), which composes to qY(steer) * qX(spin) in the entity root frame.
        private function writeWheel(slot:int, lx:Number, ly:Number, lz:Number,
                                    steer:Number, spin:Number,
                                    tyreThick:Number, tyreR:Number,
                                    rimThick:Number, rimR:Number,
                                    rimCol:Vector.<Number>):void
        {
            qAxis(_q1, 0, 1, 0, steer);
            qAxis(_q0, 1, 0, 0, spin);
            qMul(_q1, _q1, _q0);
            put(_cyl, slot, lx, ly, lz, tyreThick, tyreR * 2, tyreR * 2, _q1, _cTyre);
            put(_cyl, slot + 1, lx, ly, lz, rimThick, rimR * 2, rimR * 2, _q1, rimCol);
        }

        // --------------------------------------------------------------- cyclist

        private function writeBike(e:PlayerEntity, dt:Number):void
        {
            // wheelDelta = (speed / 0.35) * dt (controllers.js:1390-1392): the
            // entity only carries leanAngle/pedalPhase, so the spin lives here.
            _bikeSpin = (_bikeSpin + (e.speed / 0.35) * dt) % TAU;
            if (_bikeSpin < 0) _bikeSpin = _bikeSpin + TAU;

            // leanPivot: root(yaw heading) * lean(roll about z at the ground point)
            qAxis(_qBase, 0, 1, 0, e.heading);
            qAxis(_q0, 0, 0, 1, e.leanAngle);
            qMul(_qBase, _qBase, _q0);
            _bp[0] = e.x;
            _bp[1] = e.y;
            _bp[2] = e.z;

            // frame tubes: CylinderGeometry(len, r, r) with rotation.x -> a box
            // along the tube axis, oriented qX(rotation.x) (controllers.js:683-712)
            qAxis(_q1, 1, 0, 0, Math.PI * 0.46);
            put(_body, S_BIKE_TOP, 0, 0.78, 0.04, 0.044, 0.72, 0.044, _q1, _cBikeFrame);
            qAxis(_q1, 1, 0, 0, Math.PI * 0.28);
            put(_body, S_BIKE_DOWN, 0, 0.58, 0.16, 0.052, 0.78, 0.052, _q1, _cBikeFrame);
            qAxis(_q1, 1, 0, 0, -0.22);
            put(_body, S_BIKE_SEAT, 0, 0.66, -0.22, 0.044, 0.64, 0.044, _q1, _cBikeFrame);
            qAxis(_q1, 1, 0, 0, -0.24);
            put(_body, S_BIKE_FORK, 0, 0.68, 0.48, 0.04, 0.68, 0.04, _q1, _cChrome);

            // saddle: CapsuleGeometry(0.045, 0.16) scaled (1.15, 1.0, 0.55),
            // rotated x 90 deg -> a level box 0.104 x 0.09 x 0.25 at the seat
            put(_body, S_BIKE_SADDLE, 0, B_SEAT_Y - 0.02, B_SEAT_Z, 0.1035, 0.09, 0.25, _qId, _cSaddle);

            // handlebar: the reference's 0.48 m cylinder at the bars station; the
            // grips the rider holds are gripHalf 0.22 (0.44 m) apart.
            put(_body, S_BIKE_BAR, 0, B_BARS_Y, B_BARS_Z, 0.48, 0.036, 0.036, _qId, _cChrome);

            // crank arms + pedals. crankPivot sits at the bottom bracket and turns
            // about x by pedalPhase; each arm carries its crank box (crankLength
            // long, hanging -y) and a pedal that is counter-rotated to stay level
            // (controllers.js:722-737, 1397-1398).
            var i:int;
            for (i = 0; i < 2; i++)
            {
                var side:Number = (i == 0) ? 1 : -1;
                // the -x arm is the same arm frame rotated half a turn
                var ang:Number = e.pedalPhase + (i == 0 ? 0 : Math.PI);
                var ca:Number = Math.cos(ang);
                var sa:Number = Math.sin(ang);
                qAxis(_q1, 1, 0, 0, ang);
                // crank arm: 0.016 x 0.17 x 0.03, centre half a crank below the pivot
                put(_body, i == 0 ? S_BIKE_CRANK_A : S_BIKE_CRANK_B,
                    side * 0.065, B_BRACKET_Y - 0.085 * ca, B_BRACKET_Z - 0.085 * sa,
                    0.016, B_CRANK, 0.03, _q1, _cChrome);
                // pedal: 0.09 x 0.018 x 0.07 at the crank end, level (_qId = identity)
                put(_body, i == 0 ? S_BIKE_PEDAL_A : S_BIKE_PEDAL_B,
                    side * 0.10, B_BRACKET_Y - B_CRANK * ca, B_BRACKET_Z - B_CRANK * sa,
                    0.09, 0.018, 0.07, _qId, _cTyre);
            }

            // wheels: TorusGeometry(0.35, 0.038) tyre + (0.31, 0.018) rim, in the
            // lean frame, both spinning about x by _bikeSpin
            writeWheel(C_BIKE_WHEEL, 0, B_WHEEL_Y, B_WHEEL_Z, 0, _bikeSpin,
                       0.076, 0.35, 0.036, 0.31, _cChrome);
            writeWheel(C_BIKE_WHEEL + 2, 0, B_WHEEL_Y, -B_WHEEL_Z, 0, _bikeSpin,
                       0.076, 0.35, 0.036, 0.31, _cChrome);

            // lamps: the rear seatpost LED and a head lamp box standing in for the
            // reference's SpotLight at (0, 1.32, 0.62)
            put(_lamps, L_BIKE_LED, 0, 0.86, -0.32, 0.064, 0.064, 0.064, _qId, _cBikeLed);
            put(_lamps, L_BIKE_HEAD, 0, 1.32, 0.62, 0.10, 0.10, 0.06, _qId, _cBikeHead);
        }

        // The rider's helmet rides the head bone (controllers.js:1088-1089):
        //   helmet.position = headPosition + R(headQuaternion) * (0, 0.175, -0.012)
        // PedRig's pose already carries the head bone's WORLD quaternion and
        // position (bone 2 = PedRig.BONE_HEAD, 8 floats), and PedRig.ride() has
        // already folded the lean in, so this is written straight to the batch.
        private function writeHelmet(rig:PedRig):void
        {
            var pose:Vector.<Number> = rig.pose;
            var o:int = PedRig.BONE_HEAD * 8;
            var sc:Number = pose[o + 7];
            _q1[0] = pose[o];
            _q1[1] = pose[o + 1];
            _q1[2] = pose[o + 2];
            _q1[3] = pose[o + 3];
            qRot(_q1, 0, 0.175 * sc, -0.012 * sc, _v);
            // SphereGeometry(0.125) scaled (0.95, 0.68, 1.28) -> a 0.2375 x 0.17
            // x 0.32 box, scaled by the bone's rig scale like the body parts.
            _body.partAt(S_RIDER_HELMET,
                         pose[o + 4] + _v[0], pose[o + 5] + _v[1], pose[o + 6] + _v[2],
                         0.2375 * sc, 0.170 * sc, 0.320 * sc,
                         _q1[0], _q1[1], _q1[2], _q1[3]);
            _body.colorAt(S_RIDER_HELMET, _cHelmet[0], _cHelmet[1], _cHelmet[2]);
        }

        // ------------------------------------------------------------ helicopter

        private function writeHeli(e:PlayerEntity, dt:Number, bobY:Number):void
        {
            // Rotor phases: the reference advances each pivot by dt * rate modulo
            // 2*PI (controllers.js:1111-1112).
            _mainRotor = (_mainRotor + dt * MAIN_RATE) % TAU;
            if (_mainRotor < 0) _mainRotor = _mainRotor + TAU;
            _tailRotor = (_tailRotor + dt * TAIL_RATE) % TAU;
            if (_tailRotor < 0) _tailRotor = _tailRotor + TAU;

            // tiltPivot: root(yaw heading) * tilt(pitch about x, roll about z),
            // lifted by the bob in y (controllers.js:1449-1451).
            qAxis(_qBase, 0, 1, 0, e.heading);
            qAxis(_q0, 1, 0, 0, e.pitch);
            qMul(_qBase, _qBase, _q0);
            qAxis(_q0, 0, 0, 1, e.roll);
            qMul(_qBase, _qBase, _q0);
            _bp[0] = e.x;
            _bp[1] = e.y + bobY;
            _bp[2] = e.z;

            // ---- fuselage (helicopter.js fuselageProfile / cowlingProfile)
            // nose (z 2.82..2.20)
            put(_body, S_HELI_NOSE, 0, 0.95, 2.51, 1.20, 0.66, 0.62, _qId, _cHeliWhite);
            // main cabin (z 2.20..-1.65), split at the livery's navy/white line
            // (navyCurveY = 1.00 - 0.085*z) into a navy belly and a white waist
            put(_body, S_HELI_CABIN_LOW, 0, 0.76, 0.275, 2.32, 0.52, 3.85, _qId, _cHeliNavy);
            put(_body, S_HELI_CABIN_UP, 0, 1.52, 0.275, 2.32, 1.00, 3.85, _qId, _cHeliWhite);
            // light-twin engine cowling (z 0.55..-2.28)
            put(_body, S_HELI_COWL, 0, 2.19, -0.865, 1.24, 0.50, 2.83, _qId, _cHeliWhite);
            // Batch 31: N-number livery band on both cabin flanks.
            put(_heliDecal, 0, -(1.166), 1.16, 0.25, 0.012, 0.34, 1.45, _qId, _cWhite);
            put(_heliDecal, 1, 1.166, 1.16, 0.25, 0.012, 0.34, 1.45, _qId, _cWhite);
            // panoramic windscreen band, a shade proud of the cabin flanks
            put(_body, S_HELI_GLASS, 0, 1.50, 1.84, 2.34, 0.95, 0.72, _qId, _cHeliGlass);
            // tail boom (z -1.65..-5.85)
            put(_body, S_HELI_BOOM, 0, 1.49, -3.75, 0.62, 0.50, 4.20, _qId, _cHeliNavy);
            // swept vertical fin: upper blade + ventral bumper
            put(_body, S_HELI_FIN_UP, 0, 2.18, -5.78, 0.20, 1.40, 0.70, _qId, _cHeliNavy);
            put(_body, S_HELI_FIN_LOW, 0, 1.18, -5.28, 0.14, 0.60, 0.44, _qId, _cHeliNavy);
            // horizontal stabiliser + endplate winglets at z = -4.25
            put(_body, S_HELI_STAB, 0, 1.54, -4.25, 2.16, 0.09, 0.46, _qId, _cHeliNavy);
            put(_body, S_HELI_WINGLET_P, -1.08, 1.54, -4.35, 0.06, 0.52, 0.34, _qId, _cHeliNavy);
            put(_body, S_HELI_WINGLET_S, 1.08, 1.54, -4.35, 0.06, 0.52, 0.34, _qId, _cHeliNavy);

            // ---- skids: two runners (z 2.15..-1.75), step plates and the front /
            // rear arched cross-tubes
            put(_body, S_HELI_SKID_P, -1.12, 0.10, 0.20, 0.10, 0.10, 3.90, _qId, _cHeliSkid);
            put(_body, S_HELI_SKID_S, 1.12, 0.10, 0.20, 0.10, 0.10, 3.90, _qId, _cHeliSkid);
            put(_body, S_HELI_STEP_P, -1.02, 0.28, 0.42, 0.14, 0.03, 0.88, _qId, _cHeliSkid);
            put(_body, S_HELI_STEP_S, 1.02, 0.28, 0.42, 0.14, 0.03, 0.88, _qId, _cHeliSkid);
            put(_body, S_HELI_TUBE_F, 0, 0.42, 1.05, 2.24, 0.09, 0.09, _qId, _cHeliSkid);
            put(_body, S_HELI_TUBE_R, 0, 0.42, -0.82, 2.24, 0.09, 0.09, _qId, _cHeliSkid);

            // ---- twin turbine exhausts tucked into the rear of the cowling
            put(_body, S_HELI_EXH_P, -0.24, 2.08, -1.72, 0.25, 0.25, 0.34, _qId, _cHeliExhaust);
            put(_body, S_HELI_EXH_S, 0.24, 2.08, -1.72, 0.25, 0.25, 0.34, _qId, _cHeliExhaust);

            // ---- main rotor: mast, swashplate collar, hub dome at (0, 2.66, -0.35)
            put(_body, S_HELI_MAST, 0, HELI_MAIN_Y - 0.18, HELI_MAIN_Z, 0.28, 0.52, 0.28,
                _qId, _cHeliRotor);
            put(_body, S_HELI_SWASH, 0, HELI_MAIN_Y - 0.12, HELI_MAIN_Z, 0.50, 0.08, 0.50,
                _qId, _cHeliRotor);
            put(_body, S_HELI_HUB, 0, HELI_MAIN_Y + 0.04, HELI_MAIN_Z, 0.56, 0.24, 0.56,
                _qId, _cHeliRotor);
            // 4 blades as 2 crossed boxes: chord 0.26, span 2 * 4.905 = 9.81
            qAxis(_q1, 0, 1, 0, _mainRotor);
            put(_body, S_HELI_BLADE_A, 0, HELI_MAIN_Y, HELI_MAIN_Z, 0.26, 0.045, 9.81,
                _q1, _cHeliRotor);
            qAxis(_q1, 0, 1, 0, _mainRotor + Math.PI * 0.5);
            put(_body, S_HELI_BLADE_B, 0, HELI_MAIN_Y, HELI_MAIN_Z, 0.26, 0.045, 9.81,
                _q1, _cHeliRotor);

            // ---- tail rotor at (0.18, 2.02, -5.62): hub + 2 crossed blades in the
            // y-z plane, turning about x (tailRotorPivot.rotation.x)
            put(_body, S_HELI_TAIL_HUB, HELI_TAIL_X, HELI_TAIL_Y, HELI_TAIL_Z, 0.18, 0.18, 0.18,
                _qId, _cHeliRotor);
            qAxis(_q1, 1, 0, 0, _tailRotor);
            put(_body, S_HELI_TAIL_A, HELI_TAIL_X, HELI_TAIL_Y, HELI_TAIL_Z, 0.03, 1.60, 0.13,
                _q1, _cHeliRotor);
            qAxis(_q1, 1, 0, 0, _tailRotor + Math.PI * 0.5);
            put(_body, S_HELI_TAIL_B, HELI_TAIL_X, HELI_TAIL_Y, HELI_TAIL_Z, 0.03, 1.60, 0.13,
                _q1, _cHeliRotor);

            // ---- navigation strobes (MeshBasicNodeMaterial spheres)
            put(_lamps, L_HELI_NAV_P, -1.09, 1.54, -4.35, 0.072, 0.072, 0.072, _qId, _cNavRed);
            put(_lamps, L_HELI_NAV_S, 1.09, 1.54, -4.35, 0.072, 0.072, 0.072, _qId, _cNavGreen);
            put(_lamps, L_HELI_BEACON, 0, 2.84, -6.04, 0.084, 0.084, 0.084, _qId, _cBeacon);
        }

        // --------------------------------------------------------- part placement

        // Write one part of the current entity: `lx/ly/lz` is the part centre and
        // `lq` its own orientation, both in the entity's LOCAL frame (_bp / _qBase
        // as set by the caller; _qId for a part with no rotation of its own). The
        // composed world orientation is _qBase * lq.
        private function put(batch:DynMesh, slot:int,
                            lx:Number, ly:Number, lz:Number,
                            sx:Number, sy:Number, sz:Number,
                            lq:Vector.<Number>, col:Vector.<Number>):void
        {
            qRot(_qBase, lx, ly, lz, _v);
            qMul(_qOut, _qBase, lq);
            batch.partAt(slot, _bp[0] + _v[0], _bp[1] + _v[1], _bp[2] + _v[2],
                         sx, sy, sz, _qOut[0], _qOut[1], _qOut[2], _qOut[3]);
            batch.colorAt(slot, col[0], col[1], col[2]);
        }

        // ---------------------------------------------------------- quaternion math

        // quaternion for a rotation of `ang` about the (unit) axis (ax, ay, az)
        private static function qAxis(out:Vector.<Number>, ax:Number, ay:Number, az:Number,
                                     ang:Number):void
        {
            var h:Number = ang * 0.5;
            var s:Number = Math.sin(h);
            out[0] = ax * s;
            out[1] = ay * s;
            out[2] = az * s;
            out[3] = Math.cos(h);
        }

        // out = a * b. All of a and b are read into locals first, so out may
        // alias a or b.
        private static function qMul(out:Vector.<Number>, a:Vector.<Number>, b:Vector.<Number>):void
        {
            var ax:Number = a[0], ay:Number = a[1], az:Number = a[2], aw:Number = a[3];
            var bx:Number = b[0], by:Number = b[1], bz:Number = b[2], bw:Number = b[3];
            out[0] = aw * bx + ax * bw + ay * bz - az * by;
            out[1] = aw * by - ax * bz + ay * bw + az * bx;
            out[2] = aw * bz + ax * by - ay * bx + az * bw;
            out[3] = aw * bw - ax * bx - ay * by - az * bz;
        }

        // out = R(q) * (x, y, z), the same expansion PedRender uses for its bone
        // transforms: v + (2 qw (q.xyz x v) + 2 q.xyz x (q.xyz x v)).
        private static function qRot(q:Vector.<Number>, x:Number, y:Number, z:Number,
                                     out:Vector.<Number>):void
        {
            var qx:Number = q[0], qy:Number = q[1], qz:Number = q[2], qw:Number = q[3];
            var tx:Number = 2 * (qy * z - qz * y);
            var ty:Number = 2 * (qz * x - qx * z);
            var tz:Number = 2 * (qx * y - qy * x);
            out[0] = x + qw * tx + (qy * tz - qz * ty);
            out[1] = y + qw * ty + (qz * tx - qx * tz);
            out[2] = z + qw * tz + (qx * ty - qy * tx);
        }

        // ------------------------------------------------------------- colour math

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

        // sRGB hex -> LINEAR rgb, what a LIT batch's iColor wants (the lit FS
        // multiplies the white material colour by iColor in linear space, then
        // runs ACES + the sRGB encode).
        private static function lin(hex:uint, out:Vector.<Number>):void
        {
            out[0] = srgbToLinear(((hex >> 16) & 255) / 255);
            out[1] = srgbToLinear(((hex >> 8) & 255) / 255);
            out[2] = srgbToLinear((hex & 255) / 255);
        }

        // Reference emission colour -> the DISPLAY value the unlit pass writes.
        // CityNative.UNLIT_FS is `uColor * vColor` straight out with no tone map
        // and no sRGB encode, so the lamp colours have to be run through
        // ACESFilmic at the app exposure and encoded here -- the identical
        // pipeline (and matrices) TrafficRender.display uses, so the player's
        // lamps read the same as the fleet's.
        private static function unlit(hex:uint, k:Number, out:Vector.<Number>):void
        {
            var r:Number = srgbToLinear(((hex >> 16) & 255) / 255) * k;
            var g:Number = srgbToLinear(((hex >> 8) & 255) / 255) * k;
            var b:Number = srgbToLinear((hex & 255) / 255) * k;
            var e:Number = EXPOSURE / 0.6;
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
    }
}
