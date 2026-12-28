// Controllers -- the player's four movement modes: walking, the taxi, the bike
// and the sightseeing helicopter.
//
// Source: temp/refnew/slop/js/controllers.js
// (sits at temp/slop-newyork/js/controllers.js in this checkout)
//    42-  46  CAR_DRIVE / BICYCLE_DRIVE tables
//    52-  70  driveSpeed()
//    89- 121  personGround() / buildingContact()        -> Colliders
//   197- 213  constructor: activeMode, keys, the four entities
//   298- 342  resetInput() / setMode() / getActiveEntity()
//   348- 405  teleportActiveTo()
//   406- 468  findTeleportPosition()
//   521- 560  createPersonEntity()      (state only; the model is the renderer's)
//   640- 664  createCarEntity()         (state only)
//   776- 796  createCyclistEntity()     (state only)
//   860- 878  createHelicopterEntity()  (state only)
//  1033-1052  poseCharacters: the pedestrian's jumpAir (its shadow is skipped)
//  1109-1169  update(): dispatch order, the parked pedestrian's auto-walk
//  1170-1240  updatePerson()
//  1241-1333  updateCar()
//  1334-1400  updateCyclist()
//  1401-1454  updateHelicopter()
//
// The physics is ported verbatim; what is NOT ported is everything that only
// exists to drive the reference's scene graph:
//
//   * Render-only: the rotor spin, the headlight intensity modulated by the
//     time of day (controllers.js:1145-1163), the mesh position/rotation copy
//     (1138-1142), the wheel / crank / lean pivot rotations, the contact
//     shadows and the `poseCharacters` cyclist branch. Those values are left on
//     the entities for the renderer: pitch/roll/heaveY (taxi suspension),
//     pitch/roll (helicopter tilt), leanAngle, pedalPhase, wheelSpin,
//     steerAngle, braking/reversing (lamp flags). The helicopter's visual bob
//     (controllers.js:1452, `tiltPivot.position.y`) is `renderBobY` here, so
//     that e.y stays the real flight altitude that the collision and the
//     teleport clamps use.
//   * The cyclist's rider rig is posed by the renderer (PedRig.ride, crank =
//     pedalPhase, the bike frame constants of controllers.js:690-696), so
//     riderRig.update() is never called here; only its reset() at the spawn.
//   * poseCharacters culls the pedestrian's rig beyond 320 m from the camera
//     focus (controllers.js:1036-1053) and hides the mesh after two frames.
//     update() takes no focus position and we have exactly one player
//     pedestrian, so the rig is posed every frame and `visible` is left alone.
//   * Entity-entity avoidance on teleport (controllers.js:432-447, the chase
//     corridor test against the other three parked models) is dropped: nothing
//     in our simulation collides the player entities with each other.
//   * The helicopter's ground-collision event (controllers.js:1435-1437,
//     reportCollision(h, groundCollider, ...)) is dropped with the rest of the
//     collision listener; y is simply clamped to 0.25..380.
//   * The keyboard / touch / gamepad plumbing (bindKeyboard, _blendInput,
//     setTouchInput, setGamepadInput) is the caller's: this class reads the six
//     Numbers of `input`.
//   * Collision shape: Colliders implements buildingContact as circle-vs-AABB for
//     every mode (our fixture has no footprint polygons and no oriented boxes),
//     so the taxi pushes off walls with its 1.35 m body circle instead of the
//     reference's oriented-rectangle SAT. The impact reactions in updateCar /
//     Colliders.resolve (bounce, spin, suspension kicks, lastSparkVn) are the
//     reference's; only the normal they are fed comes from the circle.
//   * The playable window is the fixture's (CityData.windowX0..windowZ1) and has
//     no Manhattan shoreline ring: see Colliders' header for the exact clamps.
package city
{
    public class Controllers
    {
        // ------------------------------------------------------ the drive tables
        // controllers.js:42-51, verbatim. CAR_DRIVE's wheelbase / grip /
        // cornering are metres and m/s^2 (see the reference's own comment).
        public static const CAR_DRIVE:Object = {
            speed: 36, reverseSpeed: 10.5, acceleration: 4.5, powerSpeed: 14.5,
            rolling: 0.18, drag: 0.0012, coast: 0.6, brake: 9,
            wheelbase: 2.76, grip: 9.5, cornering: 10.5
        };
        public static const BICYCLE_DRIVE:Object = {
            speed: 19, reverseSpeed: 4.5, acceleration: 6.5, powerSpeed: 10.5,
            rolling: 0.1, drag: 0.004, coast: 0.45, brake: 10.5
        };

        // Body radii (controllers.js:418, 1255, 1368, 1439).
        private static const R_PERSON:Number = 0.48;
        private static const R_CAR:Number = 1.35;
        private static const R_CYCLIST:Number = 0.65;
        private static const R_HELI:Number = 4.5;

        // controllers.js:1178 / 1283: the crouch before a jump takes off.
        private static const JUMP_LEAD_TIME:Number = 0.085;

        // 5th Ave at 37th St, facing south toward the Empire State Building;
        // looked up from the fixture's streets, with the reference's own value
        // as the fallback.
        private static const SPAWN_Z_FALLBACK:Number = 398.6;

        // ------------------------------------------------------------ public state
        public var activeMode:String = 'car';   // 'person' | 'car' | 'cyclist' | 'helicopter'
        public var person:PlayerEntity = null;
        public var car:PlayerEntity = null;
        public var cyclist:PlayerEntity = null;
        public var helicopter:PlayerEntity = null;
        public var input:ModeInput = null;
        public var colliders:Colliders = null;
        public var personRig:PedRig = null;
        public var riderRig:PedRig = null;
        public var spawnZ:Number = SPAWN_Z_FALLBACK;

        // The helicopter's visual bob: sin(elapsed * 2.6) * 0.18 m. The reference
        // writes it onto tiltPivot.position.y; it must NOT go into the entity's y,
        // which is the flight altitude the colliders and the clamps use.
        public var renderBobY:Number = 0;

        private var _data:CityData = null;
        private var _probeX:Number = 0;
        private var _probeZ:Number = 0;
        private var _win:Vector.<Number> = new Vector.<Number>(4, true);

        public function Controllers(data:CityData, nav:PedNav)
        {
            _data = data;
            colliders = new Colliders(data, nav);
            input = new ModeInput();

            spawnZ = SPAWN_Z_FALLBACK;
            if (data.streets != null)
            {
                var i:int;
                for (i = 0; i < data.streets.length; i++)
                {
                    var st:Object = data.streets[i] as Object;
                    if (int(st['n']) == 37)
                    {
                        spawnZ = Number(st['z']);
                        break;
                    }
                }
            }

            person = createPersonEntity();
            car = createCarEntity();
            cyclist = createCyclistEntity();
            helicopter = createHelicopterEntity();

            personRig = new PedRig(4.2, 1.0, false, 1.02, 0.18, 1.0, 1);
            riderRig = new PedRig(12.8, 1.0, false, 0.97, 0.1, 1.0, 1);
            resetRigs();
        }

        // ---------------------------------------------------------- the entities
        // Each factory is the state half of the reference's createXEntity
        // (positions, headings, chase shape); the models are the renderer's.

        private function createPersonEntity():PlayerEntity
        {
            var e:PlayerEntity = new PlayerEntity();
            e.mode = 'person';
            e.label = 'Pedestrian';
            e.x = -11.6;
            e.z = spawnZ + 12;
            // The reference uses ISLAND_BOUNDS.sidewalkHeight (0.22); ours is the
            // height of the sidewalk slab actually drawn under that spot.
            e.y = colliders.groundHeight(e.x, e.z, 'person');
            e.prevX = e.x;
            e.prevZ = e.z;
            e.heading = 0;
            e.chaseDistance = 4.3;
            e.chaseHeight = 1.95;
            e.cameraTargetY = 1.55;
            e.lastGroundY = e.y;
            return e;
        }

        private function createCarEntity():PlayerEntity
        {
            var e:PlayerEntity = new PlayerEntity();
            e.mode = 'car';
            e.label = 'NYC Yellow Taxi';
            e.x = 3.6;
            e.y = 0;
            e.z = spawnZ + 12;
            e.prevX = e.x;
            e.prevZ = e.z;
            e.heading = 0;
            // 5.5, not the reference's 6.9 (controllers.js:660): the batch-25
            // camera contract asks for 5.5. See PlayerEntity's header.
            e.chaseDistance = 5.5;
            e.chaseHeight = 2.12;
            e.cameraTargetY = 0.96;
            e.lastGroundY = 0;
            return e;
        }

        private function createCyclistEntity():PlayerEntity
        {
            var e:PlayerEntity = new PlayerEntity();
            e.mode = 'cyclist';
            e.label = 'NYC Bike Lane Cyclist';
            e.x = 5.2;
            e.y = 0;
            e.z = spawnZ - 8;
            e.prevX = e.x;
            e.prevZ = e.z;
            e.heading = 0;
            e.chaseDistance = 4.8;
            e.chaseHeight = 2.05;
            e.cameraTargetY = 1.35;
            e.lastGroundY = 0;
            return e;
        }

        private function createHelicopterEntity():PlayerEntity
        {
            var e:PlayerEntity = new PlayerEntity();
            e.mode = 'helicopter';
            e.label = 'Sightseeing Helicopter';
            e.x = -110;
            e.y = 96;
            e.z = spawnZ - 60;
            e.prevX = e.x;
            e.prevZ = e.z;
            e.heading = 0.62;
            e.chaseDistance = 11.4;
            e.chaseHeight = 3.3;
            e.cameraTargetY = 1.55;
            e.lastGroundY = 0;
            return e;
        }

        // The ground function PedRig calls back into (controllers.js:73).
        public static function personGround(owner:Object, x:Number, z:Number):Number
        {
            return (owner as Controllers).colliders.groundHeight(x, z, 'person');
        }

        // Plant the two player rigs at their spawn spots. The reference does this
        // inside createPersonEntity (rig has no reset call until the first
        // teleport) and never resets the rider rig at all, because its bicycle
        // posing is driven from poseCharacters; ours needs a defined starting
        // state for both.
        public function resetRigs():void
        {
            var p:PlayerEntity = person;
            personRig.reset(p.x, p.z, p.heading, Controllers.personGround, this);
            var b:PlayerEntity = cyclist;
            riderRig.reset(b.x, b.z, b.heading, Controllers.personGround, this);
        }

        // ------------------------------------------------------------ mode state

        // controllers.js:52-70, verbatim. Math.sign(v) is the ternary below
        // (Math.sign is not in our subset): -1 / 0 / 1.
        public static function driveSpeed(speed:Number, throttle:Number, dt:Number, drive:Object):Number
        {
            // Turning can project tiny sideways motion back into speed after
            // braking to zero. Treat a crawl as stopped when changing direction,
            // so this cannot hold the brakes forever.
            if (speed * throttle < 0 && Math.abs(speed) < 0.05) speed = 0;
            var braking:Boolean = speed * throttle < 0;
            var magnitude:Number = Math.abs(speed);
            // Extra resistance on release gives a stronger slowdown while coasting.
            var deceleration:Number = Number(drive['rolling']);
            if (throttle == 0) deceleration += Number(drive['coast']);
            else if (braking) deceleration += Math.abs(throttle) * Number(drive['brake']);
            // Constant rolling resistance and quadratic air drag, without
            // crossing zero or large-dt instability.
            var coasting:Number = Math.max(0, magnitude - deceleration * dt)
                / (1 + Number(drive['drag']) * magnitude * dt);
            if (throttle == 0 || braking)
            {
                return (speed < 0 ? -1 : (speed > 0 ? 1 : 0)) * coasting;
            }

            var limit:Number = throttle < 0 ? Number(drive['reverseSpeed']) : Number(drive['speed']);
            var acceleration:Number = Number(drive['acceleration']);
            var powerSpeed:Number = Number(drive['powerSpeed']);
            if (powerSpeed != 0)
            {
                acceleration *= powerSpeed / Math.max(powerSpeed, magnitude);
            }
            // Collision momentum above the powered limit decays naturally
            // instead of being clamped.
            return (throttle < 0 ? -1 : 1)
                * Math.min(Math.max(limit, coasting), coasting + Math.abs(throttle) * acceleration * dt);
        }

        public function getActiveEntity():PlayerEntity
        {
            if (activeMode == 'person') return person;
            if (activeMode == 'car') return car;
            if (activeMode == 'cyclist') return cyclist;
            if (activeMode == 'helicopter') return helicopter;
            return car;
        }

        private function entityNamed(mode:String):PlayerEntity
        {
            if (mode == 'person') return person;
            if (mode == 'car') return car;
            if (mode == 'cyclist') return cyclist;
            if (mode == 'helicopter') return helicopter;
            return null;
        }

        // controllers.js:329-342. Unknown modes are ignored. The reference also
        // clears its render-side pose caches here (_charHidden, _riderHidden,
        // _posedX) and makes the active mesh visible; we only record visibility.
        public function setMode(mode:String):void
        {
            var e:PlayerEntity = entityNamed(mode);
            if (e == null) return;
            activeMode = mode;
            e.visible = true;
            if (mode != 'car')
            {
                // Leaving the taxi: the reference zeroes carState.value.x and .w,
                // which are the brake and reverse lamp flags.
                car.braking = false;
                car.reversing = false;
            }
        }

        public function getGroundHeight(x:Number, z:Number, mode:String):Number
        {
            return colliders.groundHeight(x, z, mode);
        }

        public function resetInput():void
        {
            input.forward = 0;
            input.backward = 0;
            input.left = 0;
            input.right = 0;
            input.up = 0;
            input.down = 0;
        }

        // ------------------------------------------------------------- teleports

        // Clamp (px, pz) to the playable window, leaving it in _probeX / _probeZ
        // (the reference's clampPoint, controllers.js:427-437, minus the shoreline
        // branch -- our fixture has no shoreline ring; the bounds come from
        // Colliders.windowBounds so this and the movement clamp cannot drift).
        private function clampPoint(px:Number, pz:Number, heli:Boolean):void
        {
            Colliders.windowBounds(_data, heli, _win);
            var minX:Number = _win[0];
            var maxX:Number = _win[1];
            var minZ:Number = _win[2];
            var maxZ:Number = _win[3];
            if (px < minX) px = minX;
            else if (px > maxX) px = maxX;
            if (pz < minZ) pz = minZ;
            else if (pz > maxZ) pz = maxZ;
            _probeX = px;
            _probeZ = pz;
        }

        // Is (px, pz) clear of every building box for this footprint?
        private function clearAt(px:Number, pz:Number, shape:Object, reach:Number, baseY:Number):Boolean
        {
            var list:Array = colliders.near(px, pz, reach);
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                if (colliders.buildingContact(list[i] as Object, px, baseY, pz, shape, null)) return false;
            }
            return true;
        }

        // controllers.js:348-405. Returns false when no arrival was found (the
        // entity keeps its old position, as in the reference, but its motion is
        // still zeroed and the per-mode state still reset).
        public function teleportActiveTo(x:Number, z:Number, heading:Number):Boolean
        {
            var ent:PlayerEntity = getActiveEntity();
            resetInput();
            if (!isFinite(heading)) heading = ent.heading;
            var heli:Boolean = activeMode == 'helicopter';
            var keepY:Number = ent.y > 92 ? ent.y : 92;
            var altitude:Number = heli ? Math.max(0.25, Math.min(380, keepY)) : 0;
            var destination:Object = findTeleportPosition(x, z, heading, altitude);
            if (destination != null)
            {
                ent.x = Number(destination['x']);
                ent.z = Number(destination['z']);
                ent.heading = heading;
                ent.y = heli ? altitude : colliders.groundHeight(ent.x, ent.z, activeMode);
            }
            // The reference zeroes the entity's speed whatever happened above,
            // then applies the per-mode resets of controllers.js:367-400.
            ent.resetState();
            if (activeMode == 'person')
            {
                ent.visible = true;
                personRig.reset(ent.x, ent.z, ent.heading, Controllers.personGround, this);
            }
            else if (activeMode == 'car')
            {
                // the reference's lastCollisionSpark = null
                colliders.lastSparkVn = 0;
            }
            else if (activeMode == 'cyclist')
            {
                // resetState has already zeroed brakeHold and the lamp flags.
                ent.leanAngle = 0;
            }
            // helicopter: resetState zeroed verticalVel, pitch and roll
            // (the reference's verticalSpeed / pitchAngle / rollAngle).
            return destination != null;
        }

        // controllers.js:406-468. Test whole candidate footprints rather than
        // stepping the collision push-out, so a player cannot end up trapped
        // between overlapping buildings: the exact arrival first, then 4 m rings
        // out to 256 m, 32 angles each. Returns { x, z } or null.
        public function findTeleportPosition(x:Number, z:Number, heading:Number, altitude:Number):Object
        {
            if (!isFinite(x) || !isFinite(z)) return null;
            var heli:Boolean = activeMode == 'helicopter';
            var radius:Number = heli ? R_HELI : (activeMode == 'person' ? R_PERSON : R_CYCLIST);
            var shape:Object = Colliders.collisionBody(activeMode, radius, heading, 0.1);
            var shapeExtX:Number = Number(shape['extX']);
            var shapeExtZ:Number = Number(shape['extZ']);
            var reach:Number = shapeExtX > shapeExtZ ? shapeExtX : shapeExtZ;

            clampPoint(x, z, heli);
            var ox:Number = _probeX;
            var oz:Number = _probeZ;
            var originY:Number = heli ? altitude : colliders.groundHeight(ox, oz, activeMode);
            if (clearAt(ox, oz, shape, reach, originY)) return { x: ox, z: oz };

            var distance:Number = 4;
            while (distance <= 256)
            {
                var i:int;
                for (i = 0; i < 32; i++)
                {
                    var angle:Number = i * Math.PI / 16;
                    clampPoint(ox + Math.cos(angle) * distance, oz + Math.sin(angle) * distance, heli);
                    var px:Number = _probeX;
                    var pz:Number = _probeZ;
                    var baseY:Number = heli ? altitude : colliders.groundHeight(px, pz, activeMode);
                    if (clearAt(px, pz, shape, reach, baseY)) return { x: px, z: pz };
                }
                distance += 4;
            }
            return null;
        }

        // ---------------------------------------------------------- the frame

        // controllers.js:1109-1169 in its own order: whoever is not driving the
        // focus keeps living (the pedestrian keeps walking), then the active
        // mode moves, then the pedestrian's rig is posed.
        public function update(dt:Number, elapsed:Number):void
        {
            if (activeMode == 'person')
            {
                updatePerson(dt);
            }
            else
            {
                // Keep the sidewalk pedestrian walking naturally on the ground
                // while it is not actively controlled (controllers.js:1120-1131).
                var p:PlayerEntity = person;
                var walkSpeed:Number = 1.48;
                p.prevX = p.x;
                p.prevZ = p.z;
                p.speed = walkSpeed;
                p.jumping = false;
                p.jumpPrep = 0;
                p.verticalVel = 0;
                p.x += Math.sin(p.heading) * walkSpeed * dt;
                p.z += Math.cos(p.heading) * walkSpeed * dt;
                colliders.resolve(p, R_PERSON, 'person');
                p.y = colliders.groundHeight(p.x, p.z, 'person');
                if (p.z < -340) p.heading = 0;
                else if (p.z > 340) p.heading = Math.PI;
            }

            if (activeMode == 'car') updateCar(dt);
            else if (activeMode == 'cyclist') updateCyclist(dt);
            else if (activeMode == 'helicopter') updateHelicopter(dt, elapsed);

            posePerson(dt);
        }

        // The pedestrian half of poseCharacters (controllers.js:1039-1052): the
        // jump air the rig's gait and airborne blend read. Its contact shadow is
        // the renderer's.
        private function posePerson(dt:Number):void
        {
            var p:PlayerEntity = person;
            var groundY:Number = colliders.groundHeight(p.x, p.z, 'person');
            var air:Number = p.y - groundY;
            var jumpAir:Number = 0;
            if (p.jumping) jumpAir = air > 0.006 ? air : 0.006;
            else if (p.jumpPrep > 0) jumpAir = -(1 - p.jumpPrep / JUMP_LEAD_TIME);
            else if (air > 0.3) jumpAir = air;
            p.air = jumpAir;
            p.lastGroundY = groundY;
            personRig.update(dt, p.x, p.z, p.heading, Controllers.personGround, this, jumpAir, true);
        }

        // ---------------------------------------------- 1. the walking pedestrian

        // controllers.js:1170-1240.
        private function updatePerson(dt:Number):void
        {
            if (dt <= 0) return;
            var p:PlayerEntity = person;
            var maxSpeed:Number = 8.2;
            var turnRate:Number = 2.6;

            var targetSpeed:Number = 0;
            if (input.forward != 0) targetSpeed = maxSpeed * input.forward;
            else if (input.backward != 0) targetSpeed = -maxSpeed * 0.65 * input.backward;

            if (input.left != 0) p.heading += turnRate * dt * input.left;
            if (input.right != 0) p.heading -= turnRate * dt * input.right;

            var accelerating:Boolean = Math.abs(targetSpeed) > Math.abs(p.speed) && p.speed * targetSpeed >= 0;
            var acceleration:Number = accelerating ? 5.5 * Math.abs(targetSpeed) / maxSpeed : 12;
            var dv:Number = targetSpeed - p.speed;
            var maxDv:Number = acceleration * dt;
            if (dv > maxDv) dv = maxDv;
            else if (dv < -maxDv) dv = -maxDv;
            p.speed += dv;

            var prevX:Number = p.x;
            var prevZ:Number = p.z;
            p.prevX = prevX;
            p.prevZ = prevZ;
            var sinH:Number = Math.sin(p.heading);
            var cosH:Number = Math.cos(p.heading);
            var nextX:Number = prevX + sinH * p.speed * dt;
            var nextZ:Number = prevZ + cosH * p.speed * dt;
            p.x = nextX;
            p.z = nextZ;
            colliders.resolve(p, R_PERSON, 'person');

            // Prevent phantom speed buildup when blocked head-on by a building
            // or the window edge (controllers.js:1198-1203).
            if (Math.abs(p.x - nextX) > 1e-6 || Math.abs(p.z - nextZ) > 1e-6)
            {
                var actualFwd:Number = ((p.x - prevX) * sinH + (p.z - prevZ) * cosH) / dt;
                if (p.speed > 0 && actualFwd < p.speed) p.speed = Math.max(0, actualFwd);
                else if (p.speed < 0 && actualFwd > p.speed) p.speed = Math.min(0, actualFwd);
            }

            var groundY:Number = colliders.groundHeight(p.x, p.z, 'person');
            p.lastGroundY = groundY;
            if (input.up != 0 && p.y <= groundY + 0.02 && !p.jumping && !(p.jumpPrep > 0))
            {
                p.jumpPrep = JUMP_LEAD_TIME;
            }
            if (p.jumpPrep > 0)
            {
                p.jumpPrep = Math.max(0, p.jumpPrep - dt);
                p.y += (groundY - p.y) * (1 - Math.exp(-dt * 18));
                if (Math.abs(groundY - p.y) < 1e-3) p.y = groundY;
                if (p.jumpPrep == 0)
                {
                    p.verticalVel = 5.2;
                    p.jumping = true;
                }
            }
            if (p.jumping || p.y > groundY + 0.3)
            {
                if (p.y > groundY + 0.3)
                {
                    p.jumping = true;
                    p.jumpPrep = 0;
                }
                p.verticalVel -= 14.5 * dt;
                p.y += p.verticalVel * dt;
                if (p.y <= groundY)
                {
                    p.y = groundY;
                    p.verticalVel = 0;
                    p.jumping = false;
                }
            }
            else if (!(p.jumpPrep > 0))
            {
                // Stepping up or down ordinary 0.22 m curbs stays grounded so
                // the IK footsteps carry the body smoothly.
                p.y += (groundY - p.y) * (1 - Math.exp(-dt * 18));
                if (Math.abs(groundY - p.y) < 1e-3) p.y = groundY;
                p.verticalVel = 0;
                p.jumping = false;
            }
        }

        // ------------------------------------------------------------- 2. the taxi

        // controllers.js:1241-1333. The chassis suspension lives on the entity
        // (pitch / roll / heaveY and their velocities) instead of on
        // chassisPivot, in the same integration order so the values match.
        private function updateCar(dt:Number):void
        {
            if (dt <= 0) return;
            var c:PlayerEntity = car;

            var throttle:Number = 0;
            if (input.forward != 0) throttle = input.forward;
            else if (input.backward != 0) throttle = -input.backward;

            var braking:Boolean = c.speed * throttle < 0;

            var steerInput:Number = 0;
            if (input.left != 0) steerInput = input.left;
            if (input.right != 0) steerInput = -input.right;

            var prevX:Number = c.x;
            var prevZ:Number = c.z;
            c.prevX = prevX;
            c.prevZ = prevZ;

            // Short steps keep grip, impacts and suspension consistent at
            // different display rates.
            var steps:int = int(Math.ceil(dt * 120));
            if (steps < 1) steps = 1;
            var step:Number = dt / steps;
            var steerResponse:Number = 1 - Math.exp(-10 * step);
            var yawResponse:Number = 1 - Math.exp(-5 * step);
            var tireResponse:Number = 1 - Math.exp(-4 * step);

            var gripLimit:Number = Number(CAR_DRIVE['grip']);
            var drag:Number = Number(CAR_DRIVE['drag']);
            var accelLimit:Number = Number(CAR_DRIVE['acceleration']);
            var wheelbase:Number = Number(CAR_DRIVE['wheelbase']);
            var turn:Number = wheelbase * Number(CAR_DRIVE['cornering']);
            var parkingSpeed:Number = turn / Math.tan(0.60);

            var i:int;
            for (i = 0; i < steps; i++)
            {
                var sin:Number = Math.sin(c.heading);
                var cos:Number = Math.cos(c.heading);
                var worldVx:Number = sin * c.speed + c.vx;
                var worldVz:Number = cos * c.speed + c.vz;
                var forward:Number = worldVx * sin + worldVz * cos;
                var sideways:Number = worldVx * cos - worldVz * sin;
                var speed:Number = driveSpeed(forward, throttle, step, CAR_DRIVE);
                var acceleration:Number = (speed - forward) / step;
                // Braking and cornering share tire grip; air resistance does not.
                var tireAcceleration:Number = acceleration + drag * forward * Math.abs(forward);
                var gripSq:Number = gripLimit * gripLimit - tireAcceleration * tireAcceleration;
                var grip:Number = Math.sqrt(gripSq > 0 ? gripSq : 0);
                // A handbrake slide preserves steering while reducing lateral
                // grip; fade it out at low speed.
                var handbrake:Number = forward * throttle < 0
                    ? Math.abs(throttle) * Math.min(1, Math.abs(forward) / 5) : 0;
                var lateralGrip:Number = grip * (1 - 0.7 * handbrake);
                var steeringGrip:Number = grip + (gripLimit - grip) * handbrake;

                // Full lock at parking speeds, progressively less steering at
                // road speeds.
                var maxSteer:Number = Math.atan(turn / Math.max(speed * speed, parkingSpeed));
                c.steerAngle += (steerInput * maxSteer - c.steerAngle) * steerResponse;
                var yawLimit:Number = steeringGrip / Math.max(2, Math.abs(speed));
                var targetYaw:Number = speed * Math.tan(c.steerAngle) / wheelbase;
                if (targetYaw > yawLimit) targetYaw = yawLimit;
                else if (targetYaw < -yawLimit) targetYaw = -yawLimit;
                // Collision spin remains part of the yaw velocity; the tires
                // gradually regain control.
                var yawStep:Number = steeringGrip * 0.65 * step;
                var yawDelta:Number = (targetYaw - c.angularVel) * yawResponse;
                if (yawDelta > yawStep) yawDelta = yawStep;
                else if (yawDelta < -yawStep) yawDelta = -yawStep;
                c.angularVel += yawDelta;
                c.heading += c.angularVel * step;

                // Turning the chassis must not instantly rotate its momentum.
                // Tires remove sideways slip with a bounded force; longitudinal
                // momentum, including impacts, stays in speed.
                var nextSin:Number = Math.sin(c.heading);
                var nextCos:Number = Math.cos(c.heading);
                var reconX:Number = sin * speed + cos * sideways;
                var reconZ:Number = cos * speed - sin * sideways;
                c.speed = reconX * nextSin + reconZ * nextCos;
                var slip:Number = reconX * nextCos - reconZ * nextSin;
                var correction:Number = -slip * tireResponse;
                var gripStep:Number = lateralGrip * step;
                if (correction > gripStep) correction = gripStep;
                else if (correction < -gripStep) correction = -gripStep;
                c.vx = nextCos * (slip + correction);
                c.vz = -nextSin * (slip + correction);
                c.x += (nextSin * c.speed + c.vx) * step;
                c.z += (nextCos * c.speed + c.vz) * step;
                colliders.resolve(c, R_CAR, 'car');

                var lean:Number = acceleration / accelLimit;
                if (lean > 1) lean = 1;
                else if (lean < -1) lean = -1;
                var targetPitch:Number = -lean * 0.026;
                var targetRoll:Number = correction / step * 0.012;
                if (targetRoll > 0.09) targetRoll = 0.09;
                else if (targetRoll < -0.09) targetRoll = -0.09;
                c.pitchVel += ((targetPitch - c.pitch) * 68 - c.pitchVel * 11.2) * step;
                c.rollVel += ((targetRoll - c.roll) * 68 - c.rollVel * 11.2) * step;
                c.pitch += c.pitchVel * step;
                if (c.pitch > 0.22) c.pitch = 0.22;
                else if (c.pitch < -0.22) c.pitch = -0.22;
                c.roll += c.rollVel * step;
                if (c.roll > 0.26) c.roll = 0.26;
                else if (c.roll < -0.26) c.roll = -0.26;
                c.heaveVel += (-c.heaveY * 85 - c.heaveVel * 12) * step;
                c.heaveY += c.heaveVel * step;
                if (c.heaveY > 0.14) c.heaveY = 0.14;
                else if (c.heaveY < -0.08) c.heaveY = -0.08;
            }
            c.y = colliders.groundHeight(c.x, c.z, 'car');

            // The reference writes these into the taxi material's carState
            // uniform: x drives the brake lights, w the reverse lights.
            c.braking = braking;
            c.reversing = c.speed < -0.2;

            var forwardDist:Number = (c.x - prevX) * Math.sin(c.heading)
                + (c.z - prevZ) * Math.cos(c.heading);
            var rawWheelStep:Number = forwardDist / 0.35;
            var absWheelStep:Number = Math.abs(rawWheelStep);
            var wheelStep:Number = (rawWheelStep < 0 ? -1 : (rawWheelStep > 0 ? 1 : 0))
                * Math.min(absWheelStep, 0.48);
            c.wheelSpin = (c.wheelSpin + wheelStep) % (Math.PI * 2);
        }

        // -------------------------------------------------------------- 3. the bike

        // controllers.js:1334-1400. The wheel and crank rotations are the
        // renderer's; the wheel angle is accumulated into wheelSpin so it has
        // something to turn the wheels by.
        private function updateCyclist(dt:Number):void
        {
            if (dt <= 0) return;
            var b:PlayerEntity = cyclist;

            var handbrake:Number = b.speed > 0 ? input.up : 0;
            var throttle:Number = 0;
            if (handbrake != 0) throttle = -handbrake;
            else if (input.forward != 0) throttle = input.forward;
            else if (input.backward != 0) throttle = b.speed > 0 ? -input.backward : -0.6 * input.backward;

            // Pause briefly at zero after braking from forward travel so holding
            // S stops cleanly before backing up.
            if (b.speed > 0 && throttle < 0)
            {
                b.speed = driveSpeed(b.speed, throttle, dt, BICYCLE_DRIVE);
                if (b.speed < 0.05)
                {
                    b.speed = 0;
                    if (handbrake == 0) b.brakeHold = 0.25;
                }
            }
            else if (handbrake == 0 && b.brakeHold > 0 && throttle < 0)
            {
                b.brakeHold = Math.max(0, b.brakeHold - dt);
                b.speed = 0;
            }
            else
            {
                b.brakeHold = 0;
                b.speed = driveSpeed(b.speed, throttle, dt, BICYCLE_DRIVE);
            }

            var turnInput:Number = 0;
            if (input.left != 0) turnInput = input.left;
            if (input.right != 0) turnInput = -input.right;

            if (Math.abs(b.speed) > 0.15)
            {
                var dirSign:Number = b.speed >= 0 ? 1 : -1;
                b.heading += turnInput * 2.15 * dirSign * dt;
            }

            var prevX:Number = b.x;
            var prevZ:Number = b.z;
            b.prevX = prevX;
            b.prevZ = prevZ;
            var sinH:Number = Math.sin(b.heading);
            var cosH:Number = Math.cos(b.heading);
            var nextX:Number = prevX + sinH * b.speed * dt;
            var nextZ:Number = prevZ + cosH * b.speed * dt;
            b.x = nextX;
            b.z = nextZ;
            colliders.resolve(b, R_CYCLIST, 'cyclist');

            // Prevent phantom speed buildup when blocked head-on by a building
            // or the window edge.
            if (Math.abs(b.x - nextX) > 1e-6 || Math.abs(b.z - nextZ) > 1e-6)
            {
                var actualFwd:Number = ((b.x - prevX) * sinH + (b.z - prevZ) * cosH) / dt;
                if (b.speed > 0 && actualFwd < b.speed) b.speed = Math.max(0, actualFwd);
                else if (b.speed < 0 && actualFwd > b.speed) b.speed = Math.min(0, actualFwd);
            }
            b.y = colliders.groundHeight(b.x, b.z, 'cyclist');

            var targetLean:Number = -turnInput * Math.min(1.0, Math.abs(b.speed) / 9.0) * 0.34;
            b.leanAngle += (targetLean - b.leanAngle) * Math.min(1, dt * 9);

            var wheelDelta:Number = (b.speed / 0.35) * dt;
            b.wheelSpin = (b.wheelSpin + wheelDelta) % (Math.PI * 2);

            // The cranks turn with the rear wheel through the gears while
            // pedalling (~110 rpm at cruising speed) and freewheel otherwise.
            if (throttle > 0 && wheelDelta > 0) b.pedalPhase += wheelDelta / 3.2;

            // Lamp flags (the reference only lights the bike's headlamp).
            b.braking = handbrake != 0;
            b.reversing = b.speed < -0.2;
        }

        // -------------------------------------------------------- 4. the helicopter

        // controllers.js:1401-1454. `elapsed` drives the visual bob, which goes
        // to renderBobY rather than onto the entity's y.
        private function updateHelicopter(dt:Number, elapsed:Number):void
        {
            var h:PlayerEntity = helicopter;
            var maxHorizSpeed:Number = 52.0;
            var maxVertSpeed:Number = 16.0;

            var fwdInput:Number = 0;
            if (input.forward != 0) fwdInput = input.forward;
            else if (input.backward != 0) fwdInput = -input.backward;

            var yawInput:Number = 0;
            if (input.left != 0) yawInput = input.left;
            if (input.right != 0) yawInput = -input.right;

            var vertInput:Number = 0;
            if (input.up != 0) vertInput = input.up;
            else if (input.down != 0) vertInput = -input.down;

            if (fwdInput != 0)
            {
                h.speed += fwdInput * 24.0 * dt;
                if (h.speed > maxHorizSpeed) h.speed = maxHorizSpeed;
                else if (h.speed < -maxHorizSpeed * 0.6) h.speed = -maxHorizSpeed * 0.6;
            }
            else
            {
                var fwdDecay:Number = 1 - dt * 1.8;
                h.speed *= fwdDecay > 0 ? fwdDecay : 0;
            }

            if (vertInput != 0)
            {
                h.verticalVel += vertInput * 22.0 * dt;
                if (h.verticalVel > maxVertSpeed) h.verticalVel = maxVertSpeed;
                else if (h.verticalVel < -maxVertSpeed) h.verticalVel = -maxVertSpeed;
            }
            else
            {
                var vertDecay:Number = 1 - dt * 3.5;
                h.verticalVel *= vertDecay > 0 ? vertDecay : 0;
            }

            h.heading += yawInput * 1.45 * dt;

            h.x += Math.sin(h.heading) * h.speed * dt;
            h.z += Math.cos(h.heading) * h.speed * dt;
            h.y += h.verticalVel * dt;

            // The reference reports a ground hit here (reportCollision with the
            // ground collider) for the audio and the HUD; we have no listener, so
            // the skids just stop at 0.25 m.
            if (h.y < 0.25) h.y = 0.25;
            else if (h.y > 380) h.y = 380;
            colliders.resolve(h, R_HELI, 'helicopter');

            var targetPitch:Number = (h.speed / maxHorizSpeed) * 0.24;
            var targetRoll:Number = -yawInput * 0.28;
            var easeRate:Number = Math.min(1, dt * 5);
            h.pitch += (targetPitch - h.pitch) * easeRate;
            h.roll += (targetRoll - h.roll) * easeRate;

            renderBobY = Math.sin(elapsed * 2.6) * 0.18;
        }
    }
}
