// TrafficTypes -- the data types of the batch-23 traffic system (port of the
// reference's traffic.js / road-network.js / vehicle-physics.js structures).
//
// The reference is plain JS objects; AS3 needs typed fields so the per-frame
// loops (212 vehicles x a few dozen property reads) stay monomorphic C struct
// accesses. One small class per structure the reference names:
//
//   TPoint   {x, z, dx, dz}   a path sample (lanePoint / curvePoint / previewPoint)
//   TRoadNode                 an intersection: hx / hz half extents, in / out edges,
//                             per-group box occupancy and per-side crossing counts
//   TRoadMove                 a movement out of an edge: to, turn 'L'|'S'|'R', out[] lane map
//   TRoadEdge                 a directed lane group between two nodes
//   TRoadCurve                a cubic Bezier lane-to-lane connector with arc-length LUT
//   TOcc                      a pooled {v, s} occupancy entry
//   TVeh                      one vehicle (car or bus) -- every field of the reference's
//                             createVehicle(), same names, same defaults
//   TBody / TContact          planar rigid-body contact records (vehicle-physics.js)
package city
{
    public class TPoint
    {
        public var x:Number = 0;
        public var z:Number = 0;
        public var dx:Number = 0;
        public var dz:Number = 1;
    }

    /** One vehicle in the fleet (reference createVehicle(), traffic.js:238-262). */
    public class TVeh
    {
        public var index:int = 0;
        public var bus:Boolean = false;
        public var half:Number = 2.25;
        public var halfWidth:Number = 0.86;
        public var axle:Number = 1.38;
        public var driver:Object = null;
        public var v0:Number = 11;
        public var halfL:Number = 2.18;
        public var mass:Number = 1600;

        // Path: edge lane, or an intersection connector.
        public var edge:TRoadEdge = null;
        public var lane:int = 0;
        public var s:Number = 0;
        public var speed:Number = 0;
        public var acc:Number = 0;
        public var gap:Number = 1e9;
        public var leaderSpeed:Number = 0;
        public var move:TRoadMove = null;
        public var out:int = 0;
        public var conn:TRoadCurve = null;
        public var cs:Number = 0;
        public var trail:TRoadCurve = null;
        public var commit:TRoadNode = null;
        public var claimed:Boolean = false;
        public var yielding:Boolean = false;
        public var yieldAt:Number = 0;
        public var wait:Number = 0;
        public var laneTimer:Number = 0;

        // Lateral offset from the lane centre, its rate, and the turn signal.
        public var dl:Number = 0;
        public var dlv:Number = 0;
        public var blink:int = 0;
        public var blinkPhase:Number = 0;

        // Player avoidance.
        public var evade:Number = 0;
        public var evadeSide:int = 0;
        public var alarm:Number = 0;
        public var panic:Boolean = false;
        public var panicAcc:Number = 0;
        public var lastDanger:Number = -1e9;
        public var warning:Boolean = false;
        public var shaken:Number = 0;
        public var reaction:Number = 0.8;

        // Pose.
        public var x:Number = 0;
        public var z:Number = 0;
        public var prevX:Number = 0;
        public var prevZ:Number = 0;
        public var tx:Number = 0;
        public var tz:Number = 1;
        public var nose:Number = 0;
        public var yaw:Number = 0;
        public var yawRate:Number = 0;
        public var steer:Number = 0;
        public var delta:Number = 0;
        public var pitch:Number = 0;
        public var roll:Number = 0;
        public var pitchVel:Number = 0;
        public var rollVel:Number = 0;
        public var vx:Number = 0;
        public var vz:Number = 0;
        public var yawOffset:Number = 0;
        public var yawVel:Number = 0;
        public var impactTime:Number = 0;
        public var contactStep:int = 0;
        public var contactDone:int = 0;
        public var wheelSpin:Number = 0;

        // Player relation (computed per frame by relateToPlayer).
        public var pAhead:Number = 1e9;
        public var pRight:Number = 0;
        public var pSpeed:Number = 0;

        // Fleet kind (cars only).
        public var kind:String = "sedan";
        public var bodyType:String = "sedan";
        public var isPolice:Boolean = false;
        public var isBoro:Boolean = false;
        public var paintR:Number = 1;
        public var paintG:Number = 1;
        public var paintB:Number = 1;
        // linear colours the renderer writes as instance tints (batch 23): the roof
        // cap (paint, or the two-tone black roof), the hub disc finish (chrome /
        // dark / police steel) and the glass tint (privacy glass is darker).
        public var roofR:Number = 1;
        public var roofG:Number = 1;
        public var roofB:Number = 1;
        public var hubR:Number = 1;
        public var hubG:Number = 1;
        public var hubB:Number = 1;
        public var glassR:Number = 1;
        public var glassG:Number = 1;
        public var glassB:Number = 1;
        public var style:int = 0;
        public var variant:int = 0;

        // Distance to the camera of the previous light pass (render-side).
        public var effDist:Number = 0;
    }

    /** Planar rigid body used by vehicle-physics.js. */
    public class TBody
    {
        public var x:Number = 0;
        public var z:Number = 0;
        public var prevX:Number = 0;
        public var prevZ:Number = 0;
        public var sin:Number = 0;
        public var cos:Number = 1;
        public var halfW:Number = 0.86;
        public var halfL:Number = 2.18;
        public var mass:Number = 1600;
        public var vx:Number = 0;
        public var vz:Number = 0;
        public var angularVel:Number = 0;
    }

    public class TContact
    {
        public var x:Number = 0;
        public var z:Number = 0;
        public var nx:Number = 0;
        public var nz:Number = 1;
        public var depth:Number = 0;
        public var ax:Number = 0;
        public var az:Number = 0;
        public var bx:Number = 0;
        public var bz:Number = 0;
        public var impulse:Number = 0;
    }

    public class TOcc
    {
        public var v:TVeh = null;
        public var s:Number = 0;
    }

    /** A lane-to-lane connector: a cubic Bezier with a 17-point arc-length table. */
    public class TRoadCurve
    {
        public var x0:Number = 0;
        public var z0:Number = 0;
        public var x1:Number = 0;
        public var z1:Number = 0;
        public var x2:Number = 0;
        public var z2:Number = 0;
        public var x3:Number = 0;
        public var z3:Number = 0;
        public var lut:Vector.<Number> = null;
        public var len:Number = 0;
        public var curv:Number = 0;
    }

    public class TRoadMove
    {
        public var to:TRoadEdge = null;
        public var turn:String = "S";
        public var cross:Number = 0;
        public var out:Array = null;
    }

    public class TRoadEdge
    {
        public var id:int = 0;
        public var from:TRoadNode = null;
        public var to:TRoadNode = null;
        public var axis:String = "ave";
        // Raw start point and unit tangent, then the trimmed stop-line start.
        public var x0:Number = 0;
        public var z0:Number = 0;
        public var dx:Number = 0;
        public var dz:Number = 1;
        public var rx:Number = -1;
        public var rz:Number = 0;
        public var sx:Number = 0;
        public var sz:Number = 0;
        public var span:Number = 0;
        public var len:Number = 0;
        public var half:Number = 0;
        public var lanes:Array = null;      // lateral offsets right of the centreline, sorted ascending
        public var moves:Array = null;      // TRoadMove
        public var inSide:int = 0;
        public var outSide:int = 0;
        public var axisIndex:int = 0;       // right-of-way group at `to`: 0 = main road, 1 = cross
        public var opposite:TRoadEdge = null;
        public var occ:Array = null;        // per lane: Array of TOcc, sorted by s
        public var occCount:Array = null;   // parallel lane list length (rebuilt each frame)
        public var through:int = 0;
        public var lefts:int = 0;
        public var touched:Boolean = false;
        public var roadWidth:Number = 0;
        public var conns:Object = null;     // connector cache: key = to.id * 16 + out lane
    }

    public class TRoadNode
    {
        public var id:int = 0;
        public var x:Number = 0;
        public var z:Number = 0;
        public var signal:Boolean = false;
        public var hx:Number = 0;       // avenue half width
        public var hz:Number = 0;       // cross street half width
        public var inEdges:Array = null;
        public var outEdges:Array = null;
        public var box:Array = null;         // [group0, group1] vehicles inside
        public var crossing:Array = null;    // [4] vehicles on each side's crosswalk
        public var approach:Array = null;    // [4] approach edge per side
        public var touched:Boolean = false;
        public var groupCount:int = 2;

        // Batch 24: the pedestrian system attaches its live walker list and the
        // curb queue to every node (pedestrian-system.js L77-80).
        public var walkers:Array = null;
        public var curb:Array = null;
    }
}
