// Cameras -- port of the reference's cameras.js (378 lines): the CAMERA_PRESETS
// table and the CameraSystem class, i.e. the three follow rigs (chase / action /
// cockpit), the seven fixed & aerial scenic cameras, the pointer-drag orbit, the
// pinch/wheel zoom and the speed-driven field of view.
//
// PORTED RANGES (cameras.js):
//   5-19     CAMERA_PRESETS -- 11 entries, same order, ids, names, categories, fov
//   27-29    SPEED_FOV / SPEED_FOV_MAX (0.35 deg per m/s, capped at 14 deg)
//   30-54    constructor state: currentPos (0,10,380), currentLookAt (0,8,440),
//            orbitYawOffset 0 / orbitPitchOffset 0.09 / zoomMultiplier 1,
//            initialized false, the follow-frame state (followEntity,
//            followOffset, followLookOffset, followBaseY, smoothedSpeed) and the
//            two scratch vectors _desiredPos / _desiredLook
//   118-130  setCameraPreset        -> setPreset
//   149-158  resetOrbit / resetForTeleport
//   163-167  getActivePreset        -> hidden in activePresetObject(); the app asks
//                                     for one field at a time (presetName /
//                                     presetFov / presetCategory)
//   169-172  onResize
//   173-374  update -- verbatim formulas throughout: userOrbitTimer decay,
//            the auto-recentre of orbitYawOffset, smoothedSpeed easing (rate 3.0),
//            speedFov with the 0.02 deadband, totalYaw, the 11-case switch, then
//            the three-way blend (hard snap on !initialized / pov, follow-frame
//            smoothing with the followEntity identity re-anchor for chase/action,
//            world-space lerp for the scenic presets).
// The `elapsed` argument feeds every scenic sway/drift/pan/orbit term exactly as
// the reference's table does (no extra sway is invented or dropped).
//
// DEVIATIONS
//   1  bryantPark lawn box. The reference reads `bryantParkLawn` from
//      landmarks.js (built from the reference's own landmark data, which has no
//      counterpart here: CityData's parks carry only a name + outline ring, and
//      this class is constructed with a camera and a Controllers, not CityData).
//      We use the bounds of OUR fixture's "Bryant Park" ring
//      (assets/nyc/city.json: x -292.9..-10.6, z 15.3..153.7) as the lawn box and
//      the park ground height 0.19 m as its top. The reference's fallback box
//      (minX -260, maxX -150, minZ 40, maxZ 120, top 1.3) is not used: our ring
//      is the whole park, not the Great Lawn, so the eye sits ~15 m further west
//      and 1.11 m lower, and the pan target ~140 m further east. The reference's
//      own offsets (minX + 18.0, top + 1.7, lz + sway / maxX + 260.0, 70.0,
//      lz - 60.0) are applied unchanged to our box.
//   2  No DOM. The reference's bindPointerControls (cameras.js:56-116) -- the
//      pointer Map, pointerdown/move/up/cancel/lostpointercapture listeners,
//      setPointerCapture, the `wheel` listener, the window `blur` and document
//      `visibilitychange` clears -- has no counterpart here. Input arrives
//      through the app's own gesture handler calling beginDrag / drag / pinch /
//      endDrag / wheel; resetForTeleport drops any stuck drag itself. One
//      behavioural consequence: the reference's pointermove ends with
//      `userOrbitTimer = 4.0` for a drag AND for a pinch, while here drag() arms
//      the timer and pinch() does not (it is called after beginDrag() during the
//      same gesture, which already armed it).
//   3  No gamepad. applyGamepadInput (cameras.js:132-147) is not ported: the app
//      has no gamepad backend. Every state it wrote (yaw, pitch, zoom,
//      userOrbitTimer) is reachable through drag / pinch / wheel.
//   4  The camera is passed in instead of constructed here. The reference owns
//      `new PerspectiveCamera(56, aspect, 0.35, 60000)`; ours is the app's, so
//      near / far (and aspect) are left exactly as the app set them. The
//      constructor does apply the initial chase preset's FOV (56) and
//      updateProjectionMatrix(), which is the state the reference's camera
//      starts in.
//   5  currentPos / currentLookAt stay the Vector3s that drive the math but are
//      private; the contract's public currentX/Y/Z and lookX/Y/Z scalars are
//      written from them at the end of every update() (and seeded with the
//      reference's 0,10,380 / 0,8,440 in the constructor).
//   6  Unknown preset ids: setPreset returns silently (the reference's
//      `if (!preset) return`), presetIndex returns -1, and
//      presetName / presetFov / presetCategory fall back to PRESETS[0] -- the
//      same fallback the reference's getActivePreset() applies.
package city
{
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.math.Vector3;

    public class Cameras
    {
        // cameras.js:5-19. The order is part of the contract: cycle() walks it.
        public static const PRESETS:Array = [
            { id:'chase',       name:'3rd-Person Chase',         category:'follow', fov:56 },
            { id:'action',      name:'Low-Angle Action',         category:'follow', fov:60 },
            { id:'pov',         name:'First-Person / Cockpit',   category:'follow', fov:68 },
            { id:'centralPark', name:'Central Park Oasis',       category:'scenic', fov:52 },
            { id:'fifthAve',    name:'5th Ave & Empire State',   category:'scenic', fov:48 },
            { id:'timesSquare', name:'Times Square Crossroads',  category:'scenic', fov:58 },
            { id:'chryslerGCT', name:'42nd St · Chrysler & GCT', category:'scenic', fov:50 },
            { id:'observatory', name:'Empire State 86th Deck',   category:'scenic', fov:52 },
            { id:'bryantPark',  name:'Bryant Park & NYPL',       category:'scenic', fov:52 },
            { id:'waterfront',  name:'East River & Skyline',     category:'scenic', fov:46 },
            { id:'drone',       name:'Auto-Director Aerial',     category:'scenic', fov:50 }
        ];
        public static const COUNT:int = 11;

        // cameras.js:27-29. Degrees the chase & action cameras widen their field
        // of view by per m/s, and at most (reached at 40 m/s, a little over the
        // taxi's top speed).
        private static const SPEED_FOV:Number = 0.35;
        private static const SPEED_FOV_MAX:Number = 14;

        // Deviation 1: our fixture's "Bryant Park" ring bounds (assets/nyc/
        // city.json) and our park ground height, standing in for the reference's
        // bryantParkLawn (landmarks.js, x -150..-260, z 40..120, top 1.3).
        private static const BRYANT_MIN_X:Number = -292.9;
        private static const BRYANT_MAX_X:Number = -10.6;
        private static const BRYANT_MIN_Z:Number = 15.3;
        private static const BRYANT_MAX_Z:Number = 153.7;
        private static const BRYANT_TOP:Number = 0.19;

        // ---- public state ----
        public var activePreset:String = 'chase';
        public var orbitYawOffset:Number = 0;
        public var orbitPitchOffset:Number = 0.09;
        public var zoomMultiplier:Number = 1;
        public var initialized:Boolean = false;

        // Mirrors of _currentPos / _currentLookAt, rewritten every update() so
        // that readers outside the camera math (culling, reflection, map, HUD)
        // never have to touch the Vector3s.
        public var currentX:Number = 0;
        public var currentY:Number = 10;
        public var currentZ:Number = 380;
        public var lookX:Number = 0;
        public var lookY:Number = 8;
        public var lookZ:Number = 440;

        // The entity the follow cameras are anchored to, compared by identity
        // (the reference's `followEntity`; null means "re-anchor from here").
        public var followEntity:PlayerEntity = null;

        // ---- internals ----
        private var _camera:PerspectiveCamera;
        private var _ctl:Controllers;

        private var _isDragging:Boolean = false;
        private var _userOrbitTimer:Number = 0;
        private var _smoothedSpeed:Number = 0;

        private var _currentPos:Vector3 = new Vector3(0, 10, 380);
        private var _currentLookAt:Vector3 = new Vector3(0, 8, 440);

        // Follow-frame state (chase / action): the camera's offset from the
        // followed entity and the entity's own eased height.
        private var _followOffset:Vector3 = new Vector3();
        private var _followLookOffset:Vector3 = new Vector3();
        private var _followBaseY:Number = 0;

        // Per-frame scratch, reused exactly like the reference's _desiredPos /
        // _desiredLook (the follow branch subtracts the entity position from
        // them in place, as the reference does).
        private var _desiredPos:Vector3 = new Vector3();
        private var _desiredLook:Vector3 = new Vector3();
        // entity.position as a Vector3, for subVectors().
        private var _entityPos:Vector3 = new Vector3();

        public function Cameras(cam:PerspectiveCamera, ctl:Controllers)
        {
            _camera = cam;
            _ctl = ctl;

            // Deviation 4: the reference builds its own camera at fov 56; ours is
            // handed in, so re-apply the starting preset's fov here (near/far
            // belong to the app and stay untouched).
            var start:Object = PRESETS[0] as Object;
            _camera.fov = Number(start['fov']);
            _camera.updateProjectionMatrix();
        }

        // ---- preset table ----

        // Index of a preset id, -1 when unknown.
        public function presetIndex(id:String):int
        {
            var i:int = 0;
            while (i < COUNT)
            {
                var p:Object = PRESETS[i] as Object;
                if (String(p['id']) == id) return i;
                i++;
            }
            return -1;
        }

        public function presetName(id:String):String
        {
            return String((PRESETS[_slot(id)] as Object)['name']);
        }

        public function presetFov(id:String):Number
        {
            return Number((PRESETS[_slot(id)] as Object)['fov']);
        }

        public function presetCategory(id:String):String
        {
            return String((PRESETS[_slot(id)] as Object)['category']);
        }

        // The slot to read a field from: an unknown id reads PRESETS[0], which is
        // the reference's getActivePreset() fallback (cameras.js:163-167).
        private static function _slot(id:String):int
        {
            var i:int = 0;
            while (i < COUNT)
            {
                var p:Object = PRESETS[i] as Object;
                if (String(p['id']) == id) return i;
                i++;
            }
            return 0;
        }

        // The active preset object (cameras.js:163-167).
        private function _activePreset():Object
        {
            return PRESETS[_slot(activePreset)] as Object;
        }

        // cameras.js:118-130. An unknown id changes nothing at all.
        public function setPreset(id:String, snap:Boolean):void
        {
            var i:int = presetIndex(id);
            if (i < 0) return;
            var preset:Object = PRESETS[i] as Object;
            activePreset = String(preset['id']);
            _camera.fov = Number(preset['fov']);
            _camera.updateProjectionMatrix();
            if (snap) initialized = false;
        }

        // main.js:400-404: step through CAMERA_PRESETS, wrapping either way.
        // activePreset is always a valid id (setPreset validates, the initial
        // value is 'chase'), so the index is never -1 in practice; the wrap is
        // written as the reference does, with a second add of n for step < -1.
        public function cycle(step:int):void
        {
            var n:int = COUNT;
            var idx:int = presetIndex(activePreset);
            var next:int = (idx + step) % n;
            if (next < 0) next += n;
            setPreset(String((PRESETS[next] as Object)['id']), true);
        }

        // ---- orbit / zoom input ----

        // cameras.js:149-154.
        public function resetOrbit():void
        {
            orbitYawOffset = 0;
            orbitPitchOffset = 0.09;
            zoomMultiplier = 1;
            _userOrbitTimer = 0;
        }

        // cameras.js:156-168: arrive with a fresh chase view, without carrying a
        // previous drive or gesture into the destination.
        public function resetForTeleport():void
        {
            _isDragging = false;
            resetOrbit();
            _smoothedSpeed = 0;
            followEntity = null;
            _followOffset.set(0, 0, 0);
            _followLookOffset.set(0, 0, 0);
            _followBaseY = 0;
            setPreset('chase', true);
        }

        // cameras.js:169-172. near/far are the app's.
        public function onResize(width:Number, height:Number):void
        {
            _camera.aspect = width / height;
            _camera.updateProjectionMatrix();
        }

        // pointerdown (cameras.js:71-73): the gesture also pauses the auto-recentre.
        public function beginDrag():void
        {
            _isDragging = true;
            _userOrbitTimer = 4.0;
        }

        // pointermove, single pointer (cameras.js:97-98).
        public function drag(dx:Number, dy:Number):void
        {
            orbitYawOffset -= dx * 0.0065;
            orbitPitchOffset = Math.max(-0.32, Math.min(0.68, orbitPitchOffset + dy * 0.005));
            _userOrbitTimer = 4.0;
        }

        // pointermove, two pointers (cameras.js:92-95): spread to zoom in.
        public function pinch(previousDistance:Number, distance:Number):void
        {
            if (previousDistance > 1 && distance > 1)
            {
                zoomMultiplier = Math.max(0.45, Math.min(2.4, zoomMultiplier * previousDistance / distance));
            }
        }

        // pointerup / pointercancel / lostpointercapture (cameras.js:100-105).
        public function endDrag():void
        {
            _isDragging = false;
        }

        // wheel (cameras.js:112-115). Deliberately does not touch userOrbitTimer:
        // zooming with the wheel must still let the yaw auto-recentre.
        public function wheel(deltaY:Number):void
        {
            zoomMultiplier = Math.max(0.45, Math.min(2.4, zoomMultiplier + deltaY * 0.001));
        }

        // ---- per-frame camera (cameras.js:173-374) ----
        public function update(dt:Number, elapsed:Number):void
        {
            var entity:PlayerEntity = _ctl.getActiveEntity();
            var desiredPos:Vector3 = _desiredPos;
            var desiredLook:Vector3 = _desiredLook;

            // The user's orbit survives four seconds after the last gesture, then
            // the yaw eases back behind the entity.
            if (_userOrbitTimer > 0 && !_isDragging)
            {
                _userOrbitTimer = Math.max(0, _userOrbitTimer - dt);
            }

            // Auto-recentre (cameras.js:182-185): wrap the accumulated yaw into one
            // turn first so the ease takes the short way round, then ease it to 0.
            if (!_isDragging && _userOrbitTimer <= 0 && Math.abs(entity.speed) > 0.5)
            {
                orbitYawOffset -= Math.round(orbitYawOffset / (Math.PI * 2)) * (Math.PI * 2);
                orbitYawOffset += (0.0 - orbitYawOffset) * (1 - Math.exp(-dt * 2.2));
            }

            // The follow cameras keep their distance and widen their field of view
            // with speed instead, eased so that it opens as the entity speeds up
            // (and narrows as it slows down).
            _smoothedSpeed += (Math.abs(entity.speed) - _smoothedSpeed) * (1 - Math.exp(-dt * 3.0));
            var preset:Object = _activePreset();
            var speedFov:Number = 0;
            if (activePreset == 'chase' || activePreset == 'action')
            {
                speedFov = Math.min(SPEED_FOV_MAX, _smoothedSpeed * SPEED_FOV);
            }
            var wantFov:Number = Number(preset['fov']) + speedFov;
            // 0.02 deadband: rebuilding the projection matrix every frame for a
            // sub-hundredth-of-a-degree change is pure waste.
            if (Math.abs(_camera.fov - wantFov) > 0.02)
            {
                _camera.fov = wantFov;
                _camera.updateProjectionMatrix();
            }

            var totalYaw:Number = entity.heading + orbitYawOffset;

            switch (activePreset)
            {
                case 'chase':
                {
                    var dist:Number = entity.chaseDistance * zoomMultiplier;
                    var height:Number = entity.chaseHeight * zoomMultiplier + Math.sin(orbitPitchOffset) * dist * 0.85;
                    var horizDist:Number = Math.cos(orbitPitchOffset) * dist;

                    desiredPos.set(
                        entity.x - Math.sin(totalYaw) * horizDist,
                        Math.max(0.65, entity.y + height),
                        entity.z - Math.cos(totalYaw) * horizDist);

                    // Looks past the entity along the camera's own orbit direction,
                    // so dragging the camera around keeps the entity centred
                    // (without a drag that is straight ahead of it).
                    var lookUpBias:Number = entity.mode == 'helicopter' ? 0.2
                                          : (entity.mode == 'car' ? 0.52 : 1.55);
                    desiredLook.set(
                        entity.x + Math.sin(totalYaw) * 5.2,
                        entity.y + entity.cameraTargetY + lookUpBias,
                        entity.z + Math.cos(totalYaw) * 5.2);
                    break;
                }

                case 'action':
                {
                    var sideOffset:Number = entity.mode == 'car' ? 2.65
                                          : (entity.mode == 'helicopter' ? 4.2 : 0.95);
                    var backDist:Number = entity.mode == 'car' ? 3.6
                                        : (entity.mode == 'helicopter' ? 8.5 : 2.8);
                    var lowY:Number = entity.mode == 'helicopter' ? entity.y + 1.2 : entity.y + 0.92;

                    desiredPos.set(
                        entity.x - Math.sin(entity.heading) * backDist + Math.cos(entity.heading) * sideOffset,
                        Math.max(0.55, lowY),
                        entity.z - Math.cos(entity.heading) * backDist - Math.sin(entity.heading) * sideOffset);
                    desiredLook.set(
                        entity.x + Math.sin(entity.heading) * 3.2,
                        entity.y + 1.05,
                        entity.z + Math.cos(entity.heading) * 3.2);
                    break;
                }

                case 'pov':
                {
                    var fwdOffset:Number = 0.35;
                    var eyeY:Number = 1.68;
                    if (entity.mode == 'car')
                    {
                        fwdOffset = 0.55;
                        eyeY = 1.52;
                    }
                    else if (entity.mode == 'cyclist')
                    {
                        fwdOffset = 0.35;
                        eyeY = 1.55;
                    }
                    else if (entity.mode == 'helicopter')
                    {
                        fwdOffset = 1.65;
                        eyeY = 1.65;
                    }

                    desiredPos.set(
                        entity.x + Math.sin(entity.heading) * fwdOffset,
                        entity.y + eyeY,
                        entity.z + Math.cos(entity.heading) * fwdOffset);
                    desiredLook.set(
                        entity.x + Math.sin(totalYaw) * 40.0,
                        entity.y + eyeY + Math.sin(-orbitPitchOffset) * 18.0 + 1.5,
                        entity.z + Math.cos(totalYaw) * 40.0);
                    break;
                }

                case 'centralPark':
                {
                    // Above the southern canopy, looking across The Pond toward the
                    // park and skyline.
                    var swayCP:Number = Math.sin(elapsed * 0.22) * 3.5;
                    desiredPos.set(-70.0 + swayCP, 26.0, -1425.0);
                    desiredLook.set(-250.0, 6.5, -1690.0);
                    break;
                }

                case 'fifthAve':
                {
                    // 5th Avenue & 42nd St looking South down the 5th Ave canyon
                    // toward the Empire State Building.
                    var swayFA:Number = Math.sin(elapsed * 0.25) * 1.8;
                    desiredPos.set(0.0 + swayFA, 6.5, -20.0);
                    desiredLook.set(-60.0, 150.0, 686.0);
                    break;
                }

                case 'timesSquare':
                {
                    // Times Square & Broadway looking across Duffy Square red steps
                    // and One Times Square billboards.
                    var swayTS:Number = Math.sin(elapsed * 0.3) * 3.0;
                    desiredPos.set(-603.0 + swayTS, 5.5, -290.0);
                    desiredLook.set(-566.0, 40.0, -40.0);
                    break;
                }

                case 'chryslerGCT':
                {
                    // Park Ave & 42nd St intersection looking straight at Grand
                    // Central, MetLife, and the Chrysler Building crown.
                    var swayCG:Number = Math.cos(elapsed * 0.22) * 2.5;
                    desiredPos.set(300.0 + swayCG, 9.5, 95.0);
                    desiredLook.set(470.0, 120.0, -50.0);
                    break;
                }

                case 'observatory':
                {
                    // Empire State Building 86th Floor Deck looking North-East
                    // across the Midtown skyline.
                    var panOB:Number = Math.sin(elapsed * 0.18) * 80.0;
                    desiredPos.set(-58.0, 322.0, 660.0);
                    desiredLook.set(420.0 + panOB, 150.0, -200.0);
                    break;
                }

                case 'bryantPark':
                {
                    // Inside Bryant Park looking East toward the NYPL portico, One
                    // Vanderbilt & the Chrysler Building. Deviation 1: the box is
                    // our fixture's Bryant Park ring, not the reference lawn.
                    var swayBP:Number = Math.sin(elapsed * 0.25) * 1.5;
                    var lz:Number = (BRYANT_MIN_Z + BRYANT_MAX_Z) * 0.5;
                    desiredPos.set(BRYANT_MIN_X + 18.0, BRYANT_TOP + 1.7, lz + swayBP);
                    desiredLook.set(BRYANT_MAX_X + 260.0, 70.0, lz - 60.0);
                    break;
                }

                case 'waterfront':
                {
                    // Over the shimmering East River looking across the FDR Drive,
                    // Queensboro Bridge & the Midtown skyline.
                    var driftWF:Number = Math.sin(elapsed * 0.15) * 40.0;
                    desiredPos.set(1640.0, 60.0, 60.0 + driftWF);
                    desiredLook.set(150.0, 150.0, -150.0);
                    break;
                }

                case 'drone':
                {
                    var angleDR:Number = elapsed * 0.07 + 0.65;
                    var radiusDR:Number = 720.0 + Math.sin(elapsed * 0.23) * 140.0;
                    var altDR:Number = 330.0 + Math.cos(elapsed * 0.19) * 90.0;
                    desiredPos.set(
                        Math.cos(angleDR) * radiusDR + 60.0,
                        altDR,
                        Math.sin(angleDR) * radiusDR + 250.0);
                    desiredLook.set(60.0, 160.0, 250.0);
                    break;
                }
            }

            // ---- blend (cameras.js:340-370) ----
            _entityPos.set(entity.x, entity.y, entity.z);

            if (!initialized || activePreset == 'pov')
            {
                // Hard snap: the first frame, a snap-preset switch, and the cockpit
                // (which must never glide, or the eye leaves the vehicle).
                _currentPos.copy(desiredPos);
                _currentLookAt.copy(desiredLook);
                initialized = true;
                followEntity = null;    // the follow cameras re-anchor from here
            }
            else if (activePreset == 'chase' || activePreset == 'action')
            {
                // Smoothed in the followed entity's frame rather than in world
                // space. A world-space follower trails a moving target by a
                // distance that depends on the frame time (about speed x dt), so
                // with uneven frame times the camera surged back and forth behind
                // an accelerating or fast car. Relative to the entity a steady
                // drive keeps the camera steady, while turns, orbit drags & zoom
                // are still eased. The entity's height is eased in world space
                // (curbs, park lawns, jumps, the helicopter climbing).
                if (followEntity != entity)
                {
                    // Preset or mode switch: start from where the camera is and
                    // glide over to the new framing.
                    followEntity = entity;
                    _followBaseY = entity.y;
                    _followOffset.subVectors(_currentPos, _entityPos);
                    _followLookOffset.subVectors(_currentLookAt, _entityPos);
                }
                var k:Number = 1 - Math.exp(-dt * 8.5);
                _followBaseY += (entity.y - _followBaseY) * k;
                _followOffset.lerp(desiredPos.sub(_entityPos), k);
                _followLookOffset.lerp(desiredLook.sub(_entityPos), k);
                _currentPos.set(entity.x, _followBaseY, entity.z).add(_followOffset);
                _currentLookAt.set(entity.x, _followBaseY, entity.z).add(_followLookOffset);
                _currentPos.y = Math.max(0.55, _currentPos.y);
            }
            else
            {
                followEntity = null;
                var ks:Number = 1 - Math.exp(-dt * 8.5);
                _currentPos.lerp(desiredPos, ks);
                _currentLookAt.lerp(desiredLook, ks);
            }

            _camera.position.set(_currentPos.x, _currentPos.y, _currentPos.z);
            _camera.lookAt(_currentLookAt.x, _currentLookAt.y, _currentLookAt.z);

            // Deviation 5: keep the public scalars in step with the vectors.
            currentX = _currentPos.x;
            currentY = _currentPos.y;
            currentZ = _currentPos.z;
            lookX = _currentLookAt.x;
            lookY = _currentLookAt.y;
            lookZ = _currentLookAt.z;
        }
    }
}
