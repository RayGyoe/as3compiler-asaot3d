// Ped -- the per-person state record of the batch-24 pedestrian system.
//
// Field-for-field port of the object pedestrian-system.js builds per index
// (lines 85-146): the track it walks on (ax/az/ux/uz/len/t/dir), whether it is
// on a crosswalk (node/side/line), the per-person constants rolled from the
// index (speed, walkDelay, crossesStreets, female, hairRoll), the walking
// state (v, pause, route, nextRoute, nextLeg, goals, timers), steering state
// (shift/shiftTarget/blocked/steerAt/steerRoom/steerCap), the YCbCr-free
// social state (socialTime, conversation), the fall state machine (fall /
// fallState / ragdoll) and the rig (PedRig). Typed fields keep the 480-entry
// per-frame loop as monomorphic C struct accesses instead of dynamic lookups.
package city
{
    public class Ped
    {
        // --- track
        public var ax:Number = 0;
        public var az:Number = 0;
        public var ux:Number = 0;
        public var uz:Number = 1;
        public var len:Number = 1;
        public var t:Number = 0;
        public var dir:int = 1;
        public var node:TRoadNode = null;
        public var side:int = 0;
        public var coord:Number = 0;
        public var line:Number = 0;

        // --- crossing / waiting
        public var waiting:Boolean = false;
        public var walkDelay:Number = 0;
        public var walkAt:Number = -1;

        // --- gait state
        public var speed:Number = 0;
        public var v:Number = 0;
        public var pause:Number = 0;

        // --- route / goals
        public var route:Object = null;
        public var nextRoute:Array = null;
        public var nextLeg:int = 0;
        public var goalX:Number = 0;
        public var goalZ:Number = 0;
        public var goalTime:Number = 0;
        public var restTime:Number = 0;
        public var socialTime:Number = 0;
        public var conversation:Object = null;

        // --- avoiding the player
        public var avoidUntil:Number = 0;
        public var avoidCheck:Number = 0;
        public var avoidSpeed:Number = 0;
        public var avoidT:Number = 0;
        public var resumeDir:int = 0;

        // --- lateral steering
        public var shift:Number = 0;
        public var shiftTarget:Number = 0;
        public var blocked:Number = 0;
        public var steerAt:Number = 0;
        public var steerRoom:Number = 1e9;
        public var steerCap:Number = 1e9;

        // --- identity
        public var busy:Number = 1;
        public var index:int = 0;
        public var crossesStreets:Boolean = false;
        public var female:Boolean = false;
        public var hairRoll:Number = 0;
        public var placed:Boolean = false;

        // --- world position
        public var x:Number = 0;
        public var z:Number = 0;

        // --- fall / ragdoll
        public var fall:Object = null;
        public var fallState:Object = null;
        public var ragdoll:Ragdoll = null;
        public var rig:PedRig = null;

        // --- curb bookkeeping (reference `_curbNode`)
        public var curbNode:TRoadNode = null;

        public function Ped()
        {
        }
    }
}
