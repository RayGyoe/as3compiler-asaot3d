// ModeInput -- the six control actions the player holds, as 0/1 or analog 0..1.
//
// Source: temp/refnew/slop/js/controllers.js 201-208 (`this.keys`), filled by
// (sits at temp/slop-newyork/js/controllers.js in this checkout)
// bindKeyboard (259-297) and the analog blend of _blendInput (299-306).
//
// The reference keys off DOM keyboard events, touch buttons and a gamepad, and
// blends the three sources into `this.keys`. Batch 25 does not own the input
// plumbing (the app's key handler and the on-screen buttons are the caller's),
// so this record is only the blend result: Controllers reads these six numbers
// and nothing writes them except the caller and resetInput().
//
// Every field is a Number rather than a Boolean because the reference's analog
// sources feed the physics directly (`maxSpeed * this.keys.forward`,
// `Math.abs(throttle) * drive.brake`, ...) -- a Boolean would quantise the
// touch and gamepad axes to full throttle.
package shcity
{
    public class ModeInput
    {
        public var forward:Number = 0;    // KeyW / ArrowUp
        public var backward:Number = 0;   // KeyS / ArrowDown
        public var left:Number = 0;       // KeyA / ArrowLeft
        public var right:Number = 0;      // KeyD / ArrowRight
        public var up:Number = 0;         // Space / KeyE (jump, climb, bike handbrake)
        public var down:Number = 0;       // KeyQ / KeyC (descend)

        public function ModeInput()
        {
        }
    }
}
