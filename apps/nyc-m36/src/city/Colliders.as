// Colliders -- the player's static building colliders, the walking surface and
// the playable-window clamp.
//
// Source: temp/refnew/slop/js/controllers.js
// (sits at temp/slop-newyork/js/controllers.js in this checkout)
//    74-  88  collisionBody()            mode footprint (circle, or the taxi box)
//    89- 121  buildingContact()          broad phase + footprint contact
//   892- 931  nearColliders()            48 m uniform grid over the colliders
//   932-1032  resolveHorizontalCollision() window clamp + push-out + the taxi's
//                                         impact reactions (impulses, bounce,
//                                         spin, suspension kicks)
//   872- 891  getGroundHeight()          walking surface per mode
//
// Deviations, all because our fixture is not the reference's city model:
//
//   * AABB-only colliders. assets/nyc/city.json carries 3384 building world
//     boxes (CityData.minX..maxZ, CityData.buildings[i].h) and no footprint
//     polygons and no oriented boxes, so the reference's `c.polygon`
//     (polygonContact from building-collision.js) and `c.obb` branches do not
//     exist here. Every collider is the axis-aligned box
//     { minX, maxX, minZ, maxZ, minY: 0, maxY: h, _order: i, _seen: 0 }
//     (`_seen` is the grid's de-duplication stamp, an addition of ours; the
//     reference stores it lazily on the same object).
//
//   * The taxi's oriented-rectangle SAT (controllers.js:99-113, the four-axis
//     loop) is NOT ported. It exists to test two rotated rectangles against
//     each other and against OBB colliders; with axis-aligned buildings it
//     would only differ from a circle at the taxi's four corners. The taxi
//     therefore uses the same circle-vs-AABB clamp branch as the pedestrians,
//     with its 1.35 m body radius: its nose corners may come ~0.9 m closer to a
//     wall than the reference's SAT would allow. The broad phase, the contact
//     normal and the depth are unchanged, and collisionBody() still reports the
//     reference's rotated extents (extX/extZ) for the broad phase and `reach`.
//
//   * Fixture-window island bounds. The reference clamps to ISLAND_BOUNDS and
//     then further to the Manhattan shoreline through getIslandBoundsAtZ, and
//     cuts the taxi's speed to 40 % when the shoreline stops it
//     (controllers.js:934-950). Our fixture is a single clipped midtown window
//     (CityData.windowX0..windowZ1) with no shoreline ring, so the window edge
//     replaces both and the shoreline speed cut is gone. Non-helicopter modes
//     keep 2 m clear of the window edge and never go north of windowZ0 + 30;
//     the helicopter keeps the reference's 6000 m margin.
//
//   * No collision-event listener. reportCollision / setCollisionListener
//     (controllers.js:240-250, 1000-1010) has no consumer in our app: there is
//     no ground collider object and no spark particle system. The only part of
//     it the renderer wanted is kept: lastSparkVn, the strength of the last
//     hard building hit this resolve (the reference sparks above 2.2), so the
//     lamps can flash.
//
//   * getGroundHeight: the reference overrides the height inside Central Park
//     (1.24) and Bryant Park's lawn (landmarks.js bryantParkLawn). Our fixture
//     has no such heights -- PedNav answers sidewalk 0.15 / park 0.19 / road
//     0.012 for pedestrians and every other mode stays on the road at 0.0, as
//     the reference does for anything that is not a person.
//
// One addition beyond the reference: windowBounds() exposes the [minX, maxX,
// minZ, maxZ] of the playable window as a static helper, so this class's
// movement clamp and Controllers' teleport probe cannot drift apart.
package city
{
    public class Colliders
    {
        // 48 m cells (controllers.js:894).
        private static const CELL:Number = 48;

        private var _data:CityData = null;
        private var _nav:PedNav = null;
        private var _cells:Object = null;     // cell key -> Array of collider records
        private var _stamp:int = 0;
        private var _contact:Object = { nx: 0, nz: 0, depth: 0 };
        // clampPoint's result (x, z) and windowBounds' result (minX, maxX, minZ, maxZ).
        private var _probeX:Number = 0;
        private var _probeZ:Number = 0;
        private var _win:Vector.<Number> = new Vector.<Number>(4, true);

        // Reusable result list of near() (the reference's _nearList).
        public var out:Array = [];

        // Strength of the last hard building hit in the current resolve() call
        // (reset to 0 at its start); the renderer flashes the lamps above 2.2.
        public var lastSparkVn:Number = 0;

        public function Colliders(data:CityData, nav:PedNav)
        {
            _data = data;
            _nav = nav;
            _cells = new Object();
            var n:int = data.buildingCount;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var bx0:Number = data.minX[i];
                var bx1:Number = data.maxX[i];
                var bz0:Number = data.minZ[i];
                var bz1:Number = data.maxZ[i];
                var bh:Number = Number((data.buildings[i] as Object)['h']);
                var c:Object = {
                    minX: bx0, maxX: bx1, minZ: bz0, maxZ: bz1,
                    minY: 0, maxY: bh, _order: i, _seen: 0
                };
                var ix0:int = int(Math.floor(bx0 / CELL));
                var ix1:int = int(Math.floor(bx1 / CELL));
                var iz0:int = int(Math.floor(bz0 / CELL));
                var iz1:int = int(Math.floor(bz1 / CELL));
                var ix:int;
                var iz:int;
                for (ix = ix0; ix <= ix1; ix++)
                {
                    for (iz = iz0; iz <= iz1; iz++)
                    {
                        var k:String = cellKey(ix, iz);
                        var list:Array = _cells[k] as Array;
                        if (list == null)
                        {
                            list = [];
                            _cells[k] = list;
                        }
                        list.push(c);
                    }
                }
            }
        }

        // Cell key of (ix, iz): the reference's (ix + 4096) * 8192 + (iz + 4096)
        // packed into a Number, kept as its String form because our Object maps
        // take String keys (see Crowd.meetingKey).
        private static function cellKey(ix:int, iz:int):String
        {
            return String((ix + 4096) * 8192 + (iz + 4096));
        }

        // ------------------------------------------------------------ the grid

        // Static colliders within `r` of (x, z), in their original order, with
        // no duplicates. Fills and returns `out` (controllers.js:892-931).
        public function near(x:Number, z:Number, r:Number):Array
        {
            var list:Array = out;
            list.length = 0;
            _stamp++;
            var stamp:int = _stamp;
            var ix0:int = int(Math.floor((x - r) / CELL));
            var ix1:int = int(Math.floor((x + r) / CELL));
            var iz0:int = int(Math.floor((z - r) / CELL));
            var iz1:int = int(Math.floor((z + r) / CELL));
            var ix:int;
            var iz:int;
            for (ix = ix0; ix <= ix1; ix++)
            {
                for (iz = iz0; iz <= iz1; iz++)
                {
                    var cell:Array = _cells[cellKey(ix, iz)] as Array;
                    if (cell == null) continue;
                    var j:int;
                    for (j = 0; j < cell.length; j++)
                    {
                        var c:Object = cell[j] as Object;
                        if (Number(c['_seen']) == stamp) continue;
                        c['_seen'] = stamp;
                        list.push(c);
                    }
                }
            }
            // The reference sorts with a comparator (out.sort((a, b) => a._order
            // - b._order)); Array.sort takes no callback in our subset, so the
            // small list is insertion-sorted by _order instead.
            var i:int;
            for (i = 1; i < list.length; i++)
            {
                var v:Object = list[i] as Object;
                var key:Number = Number(v['_order']);
                var m:int = i - 1;
                while (m >= 0 && Number((list[m] as Object)['_order']) > key)
                {
                    list[m + 1] = list[m];
                    m--;
                }
                list[m + 1] = v;
            }
            return list;
        }

        // -------------------------------------------------------- the footprint

        // The body the player pushes against buildings with
        // (controllers.js:74-88, verbatim). `car` selects the taxi's oriented
        // box; every other mode is a circle of `radius + margin`.
        public static function collisionBody(mode:String, radius:Number, heading:Number, margin:Number = 0):Object
        {
            var car:Boolean = mode == 'car';
            var sin:Number = Math.sin(heading);
            var cos:Number = Math.cos(heading);
            var hx:Number = 0.86 + margin;
            var hz:Number = 2.18 + margin;
            var r:Number = radius + margin;
            var extX:Number = car ? Math.abs(cos) * hx + Math.abs(sin) * hz : r;
            var extZ:Number = car ? Math.abs(sin) * hx + Math.abs(cos) * hz : r;
            var bottom:Number = mode == 'helicopter' ? -0.25 : 0;
            var top:Number = mode == 'helicopter' ? 3.2 : (car ? 1.8 : 1.9);
            return {
                car: car, sin: sin, cos: cos, hx: hx, hz: hz, radius: r,
                extX: extX, extZ: extZ, bottom: bottom, top: top
            };
        }

        // Does the body centred at (x, z) at height y touch the collider box c?
        // Writes contact.nx / nz (world axes, pointing away from the box) and
        // contact.depth, and returns true on overlap (controllers.js:89-121, the
        // clamp branch; the taxi's SAT is not ported -- see the header).
        public function buildingContact(c:Object, x:Number, y:Number, z:Number, body:Object,
                                        contact:Object = null):Boolean
        {
            var cminY:Number = Number(c['minY']);
            var cmaxY:Number = Number(c['maxY']);
            var bottom:Number = Number(body['bottom']);
            var top:Number = Number(body['top']);
            if (y + bottom >= cmaxY || y + top <= cminY) return false;

            // Broad phase. For a circle the tight extent is the radius itself;
            // the reference's `body.extX/extZ` early-out is only valid for the
            // SAT, where those two are the box's own AABB extents (see the header).
            var radius:Number = Number(body['radius']);
            var cminX:Number = Number(c['minX']);
            var cmaxX:Number = Number(c['maxX']);
            var cminZ:Number = Number(c['minZ']);
            var cmaxZ:Number = Number(c['maxZ']);
            if (x + radius <= cminX || x - radius >= cmaxX) return false;
            if (z + radius <= cminZ || z - radius >= cmaxZ) return false;

            // No polygon and no OBB in our fixture, so the box is axis-aligned:
            // the reference's local frame (cs = 1, sn = 0) is the world frame.
            var cx:Number = (cminX + cmaxX) * 0.5;
            var cz:Number = (cminZ + cmaxZ) * 0.5;
            var hx:Number = (cmaxX - cminX) * 0.5;
            var hz:Number = (cmaxZ - cminZ) * 0.5;
            var lx:Number = x - cx;
            var lz:Number = z - cz;
            var qx:Number = lx - Math.max(-hx, Math.min(hx, lx));
            var qz:Number = lz - Math.max(-hz, Math.min(hz, lz));
            var distance:Number = Math.sqrt(qx * qx + qz * qz);
            if (distance >= radius) return false;

            var nx:Number = 0;
            var nz:Number = 0;
            var depth:Number = 0;
            if (distance > 0)
            {
                nx = qx / distance;
                nz = qz / distance;
                depth = radius - distance;
            }
            else if (hx - Math.abs(lx) <= hz - Math.abs(lz))
            {
                // Centre inside the box: leave by the nearer face.
                nx = lx <= 0 ? -1 : 1;
                depth = hx - Math.abs(lx) + radius;
            }
            else
            {
                nz = lz <= 0 ? -1 : 1;
                depth = hz - Math.abs(lz) + radius;
            }
            if (contact != null)
            {
                contact['nx'] = nx;
                contact['nz'] = nz;
                contact['depth'] = depth;
            }
            return true;
        }

        // ------------------------------------------------------- the ground

        // Height of the surface under (x, z). Pedestrians walk on PedNav's
        // sidewalk / park / road; every other mode stays at road level 0, as
        // the reference does (controllers.js:872-891).
        public function groundHeight(x:Number, z:Number, mode:String):Number
        {
            if (mode == 'person') return _nav.groundAt(x, z);
            return 0;
        }

        // ----------------------------------------------- window clamp + push-out

        // The playable window as [minX, maxX, minZ, maxZ]. The reference clamps
        // to ISLAND_BOUNDS and then to the Manhattan shoreline through
        // getIslandBoundsAtZ (controllers.js:934-950); our fixture is one clipped
        // midtown window with no shoreline ring, so the window edge replaces
        // both. Non-helicopter modes keep 2 m clear of it and never go north of
        // windowZ0 + 30; the helicopter keeps the reference's 6000 m margin.
        public static function windowBounds(data:CityData, heli:Boolean, out4:Vector.<Number>):void
        {
            var minX:Number = data.windowX0;
            var maxX:Number = data.windowX1;
            var minZ:Number = data.windowZ0 + 30;
            var maxZ:Number = data.windowZ1;
            if (heli)
            {
                // The helicopter may roam out over the harbour and the boroughs.
                minX = data.windowX0 - 6000;
                maxX = data.windowX1 + 6000;
                minZ = data.windowZ0 - 6000;
                maxZ = data.windowZ1 + 6000;
            }
            else
            {
                minX += 2;
                maxX -= 2;
                maxZ -= 2;
            }
            out4[0] = minX;
            out4[1] = maxX;
            out4[2] = minZ;
            out4[3] = maxZ;
        }

        // Clamp (px, pz) to the window and leave the result in _probeX / _probeZ.
        // (The reference's clampPoint also returns null where the shoreline pinches
        // the island away; ours has no shoreline, so a point always fits.)
        private function clampPoint(px:Number, pz:Number, heli:Boolean):void
        {
            windowBounds(_data, heli, _win);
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

        // Keep entity e inside the window and out of the building boxes, then
        // apply the taxi's impact reactions (controllers.js:932-1032).
        public function resolve(e:PlayerEntity, radius:Number, mode:String):void
        {
            lastSparkVn = 0;
            var heli:Boolean = mode == 'helicopter';
            clampPoint(e.x, e.z, heli);
            e.x = _probeX;
            e.z = _probeZ;

            var body:Object = collisionBody(mode, radius, e.heading, 0);
            var sinH:Number = Number(body['sin']);
            var cosH:Number = Number(body['cos']);
            var extX:Number = Number(body['extX']);
            var extZ:Number = Number(body['extZ']);
            var carMode:Boolean = mode == 'car';
            var contact:Object = _contact;

            var reach:Number = (extX > extZ ? extX : extZ) + 6;
            var gx:Number = e.x;
            var gz:Number = e.z;
            var list:Array = near(gx, gz, reach);
            var i:int = 0;
            while (i < list.length)
            {
                var c:Object = list[i] as Object;
                if (buildingContact(c, e.x, e.y, e.z, body, contact))
                {
                    var nx:Number = Number(contact['nx']);
                    var nz:Number = Number(contact['nz']);
                    var depth:Number = Number(contact['depth']);
                    e.x += nx * depth;
                    e.z += nz * depth;

                    if (carMode)
                    {
                        var totalVx:Number = sinH * e.speed + e.vx;
                        var totalVz:Number = cosH * e.speed + e.vz;
                        var vn:Number = -(totalVx * nx + totalVz * nz);
                        if (vn > 0.5)
                        {
                            // Along = how squarely the taxi met the wall, sideDot
                            // the lateral offset that becomes yaw spin.
                            var along:Number = sinH * nx + cosH * nz;
                            var headOn:Number = Math.abs(along);
                            var sideDot:Number = cosH * nx - sinH * nz;
                            e.vx += nx * vn * 0.42;
                            e.vz += nz * vn * 0.42;
                            if (headOn > 0.72)
                            {
                                // Square hit: bounce back down the heading.
                                e.speed = -e.speed * 0.25;
                            }
                            else
                            {
                                e.speed *= (1.0 - 0.62 * headOn);
                                var spin:Number = vn * 0.22;
                                if (spin > 3.2) spin = 3.2;
                                e.angularVel += sideDot * (along >= 0 ? -1 : 1) * spin;
                            }
                            var hard:Number = vn < 14.0 ? vn : 14.0;
                            e.pitchVel += along * hard * 0.16;
                            e.rollVel -= sideDot * hard * 0.22;
                            var heave:Number = vn * 0.11;
                            if (heave > 1.4) heave = 1.4;
                            e.heaveVel += heave;
                            if (vn > 2.2 && vn > lastSparkVn) lastSparkVn = vn;
                        }
                    }

                    // A push that carried it far from where the candidates were
                    // gathered (dropped inside a building): gather them again
                    // around where it is now and carry on in the same order
                    // (controllers.js:1013-1019).
                    if (Math.abs(e.x - gx) > 5 || Math.abs(e.z - gz) > 5)
                    {
                        gx = e.x;
                        gz = e.z;
                        var order:Number = Number(c['_order']);
                        list = near(gx, gz, reach);
                        i = -1;
                        while (i + 1 < list.length
                               && Number((list[i + 1] as Object)['_order']) <= order)
                        {
                            i++;
                        }
                    }
                }
                i++;
            }
        }
    }
}
