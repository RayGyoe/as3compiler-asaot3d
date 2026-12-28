// CitySignals -- the traffic-signal clock and the three clock-driven materials.
//
// The reference (mrdoob/slop-newyork, js/street-details.js §1 and
// js/city-config.js:707) drives every traffic lens and every pedestrian walk
// signal from ONE uniform -- the elapsed seconds -- through SIGNAL_TIMING: a
// 60 s cycle in which the avenue is green for 26 s, amber for 4 s, red for the
// rest; the cross street is red until 30 s, green until 56 s, amber to the end;
// and the WALK signal shows for the first 7 s of every avenue green, flashes
// for 19 s, then holds a steady hand. Ported verbatim: same constants, same
// comparisons, same colours.
//
// Three materials, all hand-written GLSL because each is a pure function of the
// clock with no lighting:
//
//   lensMaterial(isAvenue)  the three lenses of a 12-inch three-section head.
//                           ONE welded lens mesh per head kind; the fragment
//                           stage picks the lit lens from the lens's own world
//                           height (top >= 5.60, bottom <= 5.24, else amber),
//                           which is the reference's positionWorld.y test carried
//                           through the vertex stage as vY.
//   walkMaterial()          the WALK / flashing-hand panel.
//
// TONE MAPPING (R152). The reference's lens and walk materials are
// MeshBasicNodeMaterial, so the reference's renderer runs their colour through
// ACES filmic + sRGB encode like everything else. This path is display-referred
// (CityNative.UNLIT_FS explains why the unlit pass carries no ACES), so the
// curve is BAKED into the constants below: each is
//   sRGB( ACESFilmic( linear(hex) * k ) )
// computed offline for the reference's exact constants (off 0x14181e, red
// 0xff2424, amber 0xffaa10, green 0x18ff68, on-state x1.35; walk hand 0xff5518,
// walk 0xf4f9ff). Writing the raw hex here instead would read as a harder, more
// saturated red than the reference's -- measured off-state 0x14181e is
// (0.018, 0.027, 0.045) after the curve, not (0.078, 0.094, 0.118).
package city
{
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;

    public class CitySignals
    {
        // SIGNAL_TIMING (city-config.js:707).
        public static const CYCLE:Number = 60;
        public static const AVENUE_AMBER:Number = 26;
        public static const AVENUE_RED:Number = 30;
        public static const STREET_AMBER:Number = 56;
        public static const WALK:Number = 7;

        // 'green', 'amber' or 'red' for an avenue head or a cross-street head at
        // `time` seconds. Batch 23's traffic controller reads this; the shaders
        // below evaluate the same comparisons in GLSL.
        public static function signalPhase(time:Number, isAvenue:Boolean):String
        {
            var t:Number = time % CYCLE;
            if (t < 0) t += CYCLE;
            if (isAvenue)
            {
                if (t < AVENUE_AMBER) return "green";
                if (t < AVENUE_RED) return "amber";
                return "red";
            }
            if (t < AVENUE_RED) return "red";
            if (t < STREET_AMBER) return "green";
            return "amber";
        }

        // WALK only in the first `walk` seconds of the avenue's green: the
        // cross-street walk phase starts `avenueRed` later in the same cycle.
        public static function walkSignal(time:Number, isAvenue:Boolean):Boolean
        {
            var t:Number = (time - (isAvenue ? 0 : AVENUE_RED)) % CYCLE;
            if (t < 0) t += CYCLE;
            return t < WALK;
        }

        // Vertex stage shared by the lens and walk meshes: the welded geometry is
        // in world space and never moves, so the lens height is just aPos.y.
        public static const VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out float vY;\n" +
            "void main() {\n" +
            "  vY = aPos.y;\n" +
            "  gl_Position = projectionMatrix * modelViewMatrix * vec4(aPos, 1.0);\n" +
            "}\n";

        // Lens colours after the baked ACES + sRGB curve (see the header).
        public static const LENS_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in float vY;\n" +
            "uniform float uClock;\n" +
            "uniform float uIsAvenue;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  float t = mod(uClock, 60.0);\n" +
            "  float isTopRed = step(5.60, vY);\n" +
            "  float isBottomGreen = 1.0 - step(5.24, vY);\n" +
            "  float isMidAmber = (1.0 - isTopRed) * (1.0 - isBottomGreen);\n" +
            "  float gAct = mix(step(30.0, t) * (1.0 - step(56.0, t)), 1.0 - step(26.0, t), uIsAvenue);\n" +
            "  float aAct = mix(step(56.0, t), step(26.0, t) * (1.0 - step(30.0, t)), uIsAvenue);\n" +
            "  float rAct = mix(1.0 - step(30.0, t), step(30.0, t), uIsAvenue);\n" +
            "  float litMask = isTopRed * rAct + isMidAmber * aAct + isBottomGreen * gAct;\n" +
            "  vec3 off = vec3(0.0182, 0.0271, 0.0446);\n" +
            "  vec3 cGreen = vec3(0.6866, 0.9246, 0.6557);\n" +
            "  vec3 cAmber = vec3(0.9492, 0.8006, 0.3135);\n" +
            "  vec3 cRed = vec3(1.0000, 0.2957, 0.2082);\n" +
            "  vec3 hue = mix(mix(cGreen, cAmber, isMidAmber), cRed, isTopRed);\n" +
            "  fragColor = vec4(mix(off, hue, litMask), 1.0);\n" +
            "}\n";

        // WALK / hand colours after the same curve: hand 0xff5518, walk 0xf4f9ff,
        // off 0x14181e.
        public static const WALK_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in float vY;\n" +
            "uniform float uClock;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  float t = mod(uClock, 60.0);\n" +
            "  float isWalk = 1.0 - step(7.0, t);\n" +
            "  float isFlashing = step(7.0, t) * (1.0 - step(26.0, t));\n" +
            "  float handLit = 1.0 - isFlashing * step(0.5, fract(t));\n" +
            "  vec3 off = vec3(0.0182, 0.0271, 0.0446);\n" +
            "  vec3 hand = mix(off, vec3(0.9641, 0.4041, 0.1376), handLit);\n" +
            "  vec3 col = mix(hand, vec3(0.8757, 0.8809, 0.8870), isWalk);\n" +
            "  fragColor = vec4(col, 1.0);\n" +
            "}\n";

        // One lens material per head kind. uClock is mutated in place every frame
        // by City.setSignalClock (no uniform key is ever added after the first
        // draw, so no plan-cache version bump is needed).
        public static function lensMaterial(isAvenue:Boolean):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = isAvenue ? "signal-lens-avenue" : "signal-lens-street";
            m.vertexShader = VS;
            m.fragmentShader = LENS_FS;
            m.side = Material.FrontSide;
            m.setUniformValue("uClock", 0.0);
            m.setUniformValue("uIsAvenue", isAvenue ? 1.0 : 0.0);
            return m;
        }

        public static function walkMaterial():ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = "signal-walk";
            m.vertexShader = VS;
            m.fragmentShader = WALK_FS;
            m.side = Material.FrontSide;
            m.setUniformValue("uClock", 0.0);
            return m;
        }
    }
}
