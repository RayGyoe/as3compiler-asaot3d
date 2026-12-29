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
    import asaot.three.materials.ShaderMaterial;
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
        // Batch 20: the three clock-driven street furniture materials
        // (CitySignals.lensMaterial x2 and walkMaterial). One float -- the
        // elapsed seconds -- drives every lens and walk panel through
        // setSignalClock(), the reference's signalClock uniform.
        public var signalMats:Vector.<ShaderMaterial> = new Vector.<ShaderMaterial>();
        // Batch 23: every signalised crossing centre (x, z pairs), pushed by
        // CityBuilder.buildStreetFurniture; RoadNetwork marks exactly these nodes signal.
        public var signalNodes:Vector.<Number> = new Vector.<Number>();
        private var _night:Number = 0;

        public var root:Object3D;
        public var data:CityData;

        // Facade materials, one per era bucket; the night value multiplies their
        // emissiveIntensity so the window texture is the only emissive source.
        public var facades:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        public var roofs:MeshStandardMaterial;
        // The three alpha-tested foliage materials CityBuilder creates for the midtown
        // trees. CityIsland reuses them so the outer island does not duplicate the three
        // leaf programs (batch 28: each duplicate cost ~1.3 ms per frame in the D3D12
        // program pool even at 256 slots, and the island shows the same leaf atlas).
        public var treeLeaves:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        // Batch 20: the cobra-head LED lens and the pedestrian post-top globe.
        // Unlit (MeshBasicMaterial, the native unlit channel) and recoloured in
        // setNight from the reference's uInteriorGlow curve.
        public var lampBulb:MeshBasicMaterial;
        public var pedGlobe:MeshBasicMaterial;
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

        // Batch 20: the six golden-hour canyon sun shafts. Same wiring as the
        // plume: NycM36 feeds it the FX clock and the sky tint, and setNight()
        // below drives its sunActive fade-in/out from the interior-glow value.
        public var godRays:CityGodRays;

        private var _igMode:Boolean = false;
        private var _igValue:Number = 0.24;

        public function setGlow(k:Number):void
        {
            glowScale = k < 0 ? 0 : (k > 4 ? 4 : k);
            if (_igMode) setInteriorGlow(_igValue);
            else setNight(_night);
        }

        // Batch 22: the reference feeds uInteriorGlow straight from the lighting
        // preset (0.24 midday .. 1.55 midnight); the 24 h rig derived the same
        // value from nightFactor (ig = 0.24 + value * 1.31). Invert that so
        // setNight()'s glow curves (facades / storefronts / lamps / god rays) are
        // driven by the preset's exact interiorGlow: golden 0.48 -> 0.183,
        // midday 0.24 -> 0, twilight 1.25 -> 0.771, midnight 1.55 -> 1.
        public function setInteriorGlow(ig:Number):void
        {
            // Lamps, pools, god-ray sun strength, billboards and the ground /
            // storefront washes keep the 24 h curve: invert ig = 0.24 + night * 1.31.
            var v:Number = (ig - 0.24) / 1.31;
            if (v < 0) v = 0; else if (v > 1) v = 1;
            setNight(v);
            _igMode = true;
            _igValue = ig;
            // Windows follow the reference's LINEAR uInteriorGlow:
            // glassEmission = interior * max(uInteriorGlow, 0.62), interior = lit *
            // (0.55 + fixture * 2.2), so the window glow at golden (0.48) is 31 %
            // of midnight (1.55) and at midday (0.24) 15 % -- not the 24 h rig's
            // pow(v, 1.9) hold-back. Rescale to ig / 1.55 of the midnight value.
            var k:Number = ig / 1.55 * glowScale;
            for (var i:int = 0; i < facades.length; i++)
            {
                facades[i].emissiveIntensity = k * 1.3;
            }
        }

        public function setNight(value:Number):void
        {
            night = value;
            _night = value;
            _igMode = false;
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
            // Batch 20: cobra-head lens and pedestrian globe follow the reference's
            // uInteriorGlow curve, mix(day, night, smoothstep(0.4, 1.1, glow)), with
            // uInteriorGlow = 0.24 + night * 1.31 (midday 0.24, midnight 1.55; the
            // sky rig's night factor is 0 at golden hour and 1 at midnight).
            // The endpoints are DISPLAY-referred: this path has no ACES (see
            // CityNative.UNLIT_FS), so the reference's day / lit colours are its
            // output AFTER ACES + sRGB:
            //   cobra 0x8f918c -> 0xfff1d6 * 2.1   (0.6216,0.6292,0.6099) -> (0.9516,0.9439,0.9267)
            //   globe 0xd4d2c8 -> 0xffe4b0 * 1.95  (0.8256,0.8221,0.8041) -> (0.9487,0.9297,0.8799)
            var ig:Number = 0.24 + value * 1.31;
            var gk:Number = (ig - 0.4) / 0.7;
            if (gk < 0) gk = 0;
            if (gk > 1) gk = 1;
            gk = gk * gk * (3 - 2 * gk);
            if (lampBulb != null)
            {
                lampBulb.color.setRGB(0.6216 + (0.9516 - 0.6216) * gk,
                                      0.6292 + (0.9439 - 0.6292) * gk,
                                      0.6099 + (0.9267 - 0.6099) * gk);
            }
            if (pedGlobe != null)
            {
                pedGlobe.color.setRGB(0.8256 + (0.9487 - 0.8256) * gk,
                                      0.8221 + (0.9297 - 0.8221) * gk,
                                      0.8041 + (0.8799 - 0.8041) * gk);
            }
            // God-ray sun strength: clamp(1.45 - uInteriorGlow * 0.95, 0.08, 1.0)
            // -- full at midday (1.0), nearly gone at midnight (0.08).
            if (godRays != null)
            {
                var sa:Number = 1.45 - ig * 0.95;
                if (sa < 0.08) sa = 0.08;
                if (sa > 1.0) sa = 1.0;
                godRays.setSunActive(sa);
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

        // Batch 20: one float drives every red/amber/green lens and every walk
        // panel (the reference's signalClock uniform, main.js:755). The key
        // already exists on each material, so this is a value write, not a
        // version bump.
        public function setSignalClock(t:Number):void
        {
            var i:int;
            for (i = 0; i < signalMats.length; i++) signalMats[i].setUniformValue("uClock", t);
        }

        public function blocked(x:Number, z:Number, pad:Number):Boolean
        {
            return data.blocked(x, z, pad);
        }
    }
}