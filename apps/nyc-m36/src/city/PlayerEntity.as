// PlayerEntity -- the controller state of one player (pedestrian / taxi / bike / helicopter).
//
// Source: temp/refnew/slop/js/controllers.js
// (sits at temp/slop-newyork/js/controllers.js in this checkout)
//   521- 560  createPersonEntity()  (initial state only -- the model is the renderer's)
//   640- 664  createCarEntity()
//   776- 796  createCyclistEntity()
//   860- 878  createHelicopterEntity()
//
// The reference hangs this state on the entity object it returns from those
// four factories: the world transform on `mesh.position` / `mesh.rotation.y`,
// the suspension on `chassisPivot`, the tilt on `tiltPivot`, the bike lean on
// `leanPivot`, the lamp flags on the taxi material's `carState` uniform
// (controllers.js:1114-1118, 1303-1317). Batch 25 has no scene graph, so every
// one of those values is a field on this record instead:
//
//     mesh.position                    -> x / y / z
//     mesh.rotation.y                  -> heading
//     chassisPivot.rotation.x / .z     -> pitch / roll          (taxi)
//     chassisPivot.position.y          -> heaveY                (taxi)
//     tiltPivot.rotation.x / .z        -> pitch / roll          (helicopter:
//                                         the eased pitchAngle / rollAngle of
//                                         controllers.js:1441-1447)
//     leanPivot.rotation.z             -> leanAngle             (cyclist)
//     carState.value.x / .w            -> braking / reversing   (lamp flags)
//     frontWheel/rearWheel.rotation.x  -> wheelSpin             (cyclist: kept
//                                         in the same field as the taxi's wheel
//                                         angle so the renderer has one number)
//     ent.mesh.visible                 -> visible
//     cameraTargetOffset.y             -> cameraTargetY
//
// Deviations:
//   * chaseDistance of the taxi is 5.5 here. The reference's createCarEntity
//     says 6.9 (controllers.js:660); the batch-25 camera is written against the
//     5.5 of the contract, so the entity carries the value and the camera reads
//     it from here -- tune it in Controllers, not in the camera.
//   * Render-side bookkeeping is NOT modelled: `shadow`, `crowd`, `rig`,
//     `wheels`, `headLights`, `bikeFrame`, `helmet`, the pose cache
//     `_posedX/_posedY/_posedZ/_posedH/_posedLean/_posedPedal` and the
//     `_charHidden` / `_riderHidden` distance-cull flags (controllers.js:1033-1108)
//     belong to the renderer. `lastCollisionSpark` (a spark particle system we
//     do not have) is reduced to Colliders.lastSparkVn: the strength of the
//     last hard hit, for a lamp flash above 2.2.
//   * `type` is called `mode` here, matching Controllers.activeMode and
//     setMode(mode).
package city
{
    public class PlayerEntity
    {
        // ---- identity ------------------------------------------------------
        public var mode:String = '';          // 'person' | 'car' | 'cyclist' | 'helicopter'
        public var label:String = '';         // the reference's entity.label

        // ---- world transform -----------------------------------------------
        public var x:Number = 0;
        public var y:Number = 0;
        public var z:Number = 0;
        public var prevX:Number = 0;          // last frame's x, for the renderers
        public var prevZ:Number = 0;
        public var heading:Number = 0;        // rad, +Z at 0

        // ---- linear and angular motion -------------------------------------
        public var speed:Number = 0;          // m/s along heading
        public var vx:Number = 0;             // m/s world x momentum (slide, impacts)
        public var vz:Number = 0;             // m/s world z momentum
        public var angularVel:Number = 0;     // rad/s taxi yaw velocity
        public var verticalVel:Number = 0;    // m/s person jump / helicopter climb
        public var steerAngle:Number = 0;     // rad front wheel lock (taxi)
        public var wheelSpin:Number = 0;      // rad wheel angle (taxi wheels / bike wheels)
        public var leanAngle:Number = 0;      // rad bike frame lean
        public var pedalPhase:Number = 0;     // rad crank angle (bike)

        // ---- suspension and tilt -------------------------------------------
        public var pitch:Number = 0;          // rad taxi chassis / helicopter tilt
        public var roll:Number = 0;
        public var pitchVel:Number = 0;       // rad/s taxi suspension
        public var rollVel:Number = 0;
        public var heaveY:Number = 0;         // m taxi chassis bounce
        public var heaveVel:Number = 0;

        // ---- person jump ---------------------------------------------------
        public var jumping:Boolean = false;
        public var jumpPrep:Number = 0;       // s of the 0.085 s crouch before take-off
        public var air:Number = 0;            // m above the walking surface (the rig's air arg)
        public var lastGroundY:Number = 0;    // m walking surface under the entity

        // ---- cyclist -------------------------------------------------------
        public var brakeHold:Number = 0;      // s pause at zero so S stops before reversing

        // ---- lamp flags (the taxi's carState.value.x / .w) -----------------
        public var braking:Boolean = false;
        public var reversing:Boolean = false;

        // ---- chase camera --------------------------------------------------
        public var chaseDistance:Number = 4.3;
        public var chaseHeight:Number = 1.95;
        public var cameraTargetY:Number = 1.55;

        // ---- render visibility ---------------------------------------------
        public var visible:Boolean = true;

        public function PlayerEntity()
        {
        }

        // Zero the motion state, keeping identity, camera shape, visibility and
        // the position. teleportActiveTo() calls this before applying the
        // reference's own per-mode resets (controllers.js:367-400).
        public function resetState():void
        {
            speed = 0;
            vx = 0;
            vz = 0;
            angularVel = 0;
            verticalVel = 0;
            steerAngle = 0;
            pitch = 0;
            roll = 0;
            pitchVel = 0;
            rollVel = 0;
            heaveY = 0;
            heaveVel = 0;
            jumping = false;
            jumpPrep = 0;
            air = 0;
            brakeHold = 0;
            braking = false;
            reversing = false;
            prevX = x;
            prevZ = z;
        }
    }
}
