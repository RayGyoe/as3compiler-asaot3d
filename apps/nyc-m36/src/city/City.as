// City -- handles handed back by CityBuilder, plus the state that is global to the
// whole city (geometry, materials, ground level).
//
// Two things live here rather than in the builder because they are read EVERY
// frame and would otherwise have to be re-found by walking the scene graph:
// `setNight()` (one float drives every facade's emissiveIntensity and the lamp
// heads' colour) and `blocked()` (walk-mode collision against the building
// boxes).
package city
{
    import asaot.three.core.Object3D;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.math.Color;

    public class City
    {
        public static const SIDEWALK_Y:Number = 0.15;

        // Multiplies the night emissive (windows, lamps, screens). A panel knob,
        // so it has to be re-applied WITHOUT re-running the clock: setGlow() below
        // re-runs the same expression setNight() does, from the night value that is
        // already stored here.
        public var glowScale:Number = 1;
        // Ground-floor shop strips: emissive follows the street lamps (linear
        // night), not the window glow curve -- a shop does not switch on twice.
        public var storefronts:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        // Signal lenses: the only emissive that is NOT a window, so it keeps its
        // own ramp (a lens has to stay legible at midnight without lighting the
        // pavement the way a shop window does).
        public var signals:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        private var _night:Number = 0;

        public var root:Object3D;
        public var data:CityData;

        // Facade materials, one per era bucket; the night value multiplies their
        // emissiveIntensity so the window texture is the only emissive source.
        public var facades:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        public var roofs:MeshStandardMaterial;
        // P1: a lit sodium head (MeshStandardMaterial), driven by emissiveIntensity
        // in setNight -- no longer an unlit MeshBasicMaterial recoloured at dusk.
        public var lampHead:MeshStandardMaterial;
        // Batch 14: additive night ground pools under the street lamps. Unlit
        // (MeshBasicMaterial + lampPool alpha mask, AdditiveBlending); opacity
        // follows the night factor, 0 by day.
        public var lampPool:MeshBasicMaterial;
        public var billboards:Vector.<MeshBasicMaterial> = new Vector.<MeshBasicMaterial>();
        // The Empire State lantern: floodlit after dark, pale concrete by day.
        public var crown:MeshBasicMaterial;
        // Ground materials (asphalt plane, block sidewalks, park lawns). Night
        // gives them an emissive floor: with no environment map and no point
        // lights, a 7% albedo road lit only by ambient renders (12,16,22) --
        // Times Square's roadway should be one of the BRIGHTER things in frame,
        // because what lights it is the signage. A dark sodium emissive scaled by
        // the night factor is that light, at one uniform per material.
        public var grounds:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();

        // Scene-wide counts, for the HUD line and for the acceptance log.
        public var wallTriangles:int = 0;
        public var drawMeshes:int = 0;

        public var night:Number = 0;

        // Batch 18: the ConEd steam stacks' billowing plume (instanced sprites,
        // own ShaderMaterial). NycM36 feeds it the frame clock and the sky tint.
        public var steam:Steam;

        public function setGlow(k:Number):void
        {
            glowScale = k < 0 ? 0 : (k > 4 ? 4 : k);
            setNight(_night);
        }

        public function setNight(value:Number):void
        {
            night = value;
            _night = value;
            var i:int;
            // Windows do not switch on at dusk the way the sky darkens: at 18:48
            // the solar altitude is already 1 degree (nightFactor 0.59), and a
            // linear ramp lit 59% of the windows while the sky was still glowing --
            // the golden-hour shot came out looking like midnight. The exponent
            // holds the glow back until the sky is actually dark.
            var glow:Number = Math.pow(value, 1.9) * glowScale;
            for (i = 0; i < facades.length; i++)
            {
                facades[i].emissiveIntensity = glow * 1.3;
            }
            for (i = 0; i < grounds.length; i++)
            {
                grounds[i].emissiveIntensity = value * glowScale * 0.62;
            }
            for (i = 0; i < storefronts.length; i++)
            {
                storefronts[i].emissiveIntensity = value * 0.62;
            }
            // Signal lenses: a fixed 0.35 by day (a lens is a lens in daylight too)
            // rising to ~2.2 at night, so a red light is readable from a block away
            // without lighting the pavement the way a shop window does.
            var sg:int;
            for (sg = 0; sg < signals.length; sg++)
            {
                signals[sg].emissiveIntensity = 0.35 + value * 1.85;
            }
            if (lampHead != null)
            {
                // P1: emissive ramp instead of recolouring an unlit material:
                // 0.15 by day (a fixture that still catches the sun) -> 2.65 at
                // full night (a sodium head that reads as a light source).
                lampHead.emissiveIntensity = 0.35 + value * 2.5;
            }
            if (lampPool != null)
            {
                // The pool is linear in night so it comes on with the head; the
                // 0.5 ceiling keeps the additive core from clipping to white on
                // the already-lit Times Square roadway.
                lampPool.opacity = value * 0.5;
            }
            // Screens stay legible by day (an LED wall is bright at noon too) and
            // saturate to full at night.
            for (i = 0; i < billboards.length; i++)
            {
                billboards[i].opacity = 0.82 + 0.18 * value;
            }
            if (crown != null)
            {
                var w:uint = CityTextures.mixColor(0xb9b2a4, 0xffc98a, value);
                crown.color.setHex(w);
            }
        }

        public function blocked(x:Number, z:Number, pad:Number):Boolean
        {
            return data.blocked(x, z, pad);
        }
    }
}