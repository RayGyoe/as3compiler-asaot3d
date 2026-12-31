// SkyRig -- the sun, the sky dome tint, the fog, and the day/night state.
//
// Everything a time-of-day change has to touch passes through this class, which
// is why it is one object and not fields scattered across the demo:
//
//   * the sun direction (a real solar position for 40.7 N, so shadows run the
//     way Manhattan's do rather than from a hand-picked angle),
//   * sun + fill + ambient colour and intensity,
//   * the sky dome's gradient (the dome is ONE 4x256 bitmap; a clock change
//     REPAINTS it in place and bumps the texture version, which is cheaper and
//     far better looking than tinting a fixed day gradient),
//   * the fog colour and range,
//   * the single `nightFactor` float the city uses for window emissive and lamp
//     heads.
//
// The kit has no HemisphereLight, and the standard program sums only
// MAX_DIR_LIGHTS = 2 directional lights, so "sky fill" is a second, shadowless
// directional light aimed down the -sun azimuth. That is also why night is lit
// by ambient + emissive windows rather than by 200 real street lamps: real lamp
// lighting is not a look decision here, it is unsupported.
package shcity
{
    import flash.display.BitmapData;
    // Imported, never spelled inline: `new flash.geom.Rectangle(...)` compiles
    // under mxmlc but dies at RUNTIME on AIR with #1065 "Variable flash is not
    // defined" -- the fully-qualified name becomes a multiname lookup on a
    // runtime object called `flash`, which does not exist. as-aot resolves it
    // statically and runs fine, so this only broke on the AIR arm.

    import flash.geom.Rectangle;

    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.lights.AmbientLight;
    import asaot.three.lights.DirectionalLight;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.math.Color;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Fog;
    import asaot.three.scenes.Scene;
    import asaot.three.textures.Texture;

    public class SkyRig
    {
        // Manhattan is 40.73 N; the fixture's axes are the commissioner's grid,
        // rotated 29.02 deg from true north. Rotating the sun vector by the same
        // angle is what makes shadows fall down the avenues at noon instead of
        // across them.
        public static const LATITUDE:Number = 40.73 * Math.PI / 180;
        public static const GRID_ROTATION:Number = 29.02 * Math.PI / 180;
        // Fixed solar declination (+15 deg, early May): the demo cycles the HOUR,
        // not the season.
        public static const DECLINATION:Number = 15 * Math.PI / 180;

        public var sun:DirectionalLight;
        public var fill:DirectionalLight;
        public var ambient:AmbientLight;
        public var dome:Mesh = null;
        public var domeMaterial:MeshBasicMaterial = null;

        public var hour:Number = 12;
        public var nightFactor:Number = 0;
        public var altitudeDeg:Number = 90;

        // Palette, exposed for the HUD/log.
        public var sunHex:uint = 0xffffff;
        public var skyZenithHex:uint = 0x2f6bb0;
        public var skyHorizonHex:uint = 0xb9d2e8;

        private var _scene:Scene;
        private var _dir:Vector3 = new Vector3(0, 1, 0);
        private var _focus:Vector3 = new Vector3(0, 0, 0);
        private var _extent:Number = 600;
        private var _fog:Fog;
        // Fog density factor from the sun's elevation (P0-D): low sun scatters
        // more, so the same camera extent fogs in ~25% sooner at golden hour.
        // setFocus() multiplies near/far by it every frame.
        private var _fogSun:Number = 1;
        // Panel knobs: a multiplier over the extent-derived range, and an on/off
        // that detaches the fog object entirely (three.js's `scene.fog = null`).
        public var fogScale:Number = 1;
        public var fogOn:Boolean = true;
        // Batch 22: lighting presets (city.LightPresets). When presetMode is on
        // the light / sky / fog values come from applyLightState() instead of
        // setHour(); the 24 h clock switches it back off.
        public var presetMode:Boolean = false;
        public var glowZenithHex:uint = 0x3b3630;
        public var glowHorizonHex:uint = 0x3b3630;
        public var glowWeight:Number = 0;       // paintSky blends the glow layer by this
        public var fogDensity:Number = 0.00024; // reference golden fogDensity; setFocus scales far by FOG_REF / this
        public var cloudCoverage:Number = 0.36;
        public var cloudDensity:Number = 0.38;
        private var _skyBmp:BitmapData = null;
        private var _skyTex:Texture = null;

        // The dome bitmap doubles as the environment probe (CityNative.FS samples
        // it with an equirect lookup), so the demo needs a read handle for it.
        public function get skyTexture():Texture { return _skyTex; }

        public function SkyRig(scene:Scene)
        {
            _scene = scene;

            sun = new DirectionalLight(0xffffff, 3.0);
            // castShadow STAYS FALSE -- deliberately, and permanently. The base
            // AGALRenderer shadow prepass packs depth into BGRA8 and binds it to AGAL
            // fs4; on D3D12 that binding never lands, so its lookup returns one
            // constant value everywhere (measured: bias and normalBias sweeps left
            // the frame byte-identical). nyc-m36's shadows are owned by CityShadow
            // instead -- a native R32F render target sampled by name in CityNative.FS
            // -- and the panel's `shadows` knob drives THAT pass. Setting this flag
            // true would only re-enable the broken AGAL prepass (and put AGAL draws
            // back into a frame that is otherwise calls=0). The bias/normalBias below
            // are still the tuning source: CityShadow reads them through sun.shadow.
            sun.castShadow = false;
            sun.shadow.mapSize.set(2048, 2048);
            sun.shadow.radius = 1.5;
            // normalBias is in WORLD units and the receivers here are 400 m walls,
            // so this is deliberately not the 0.02 a small prop scene uses: a
            // facade at a grazing sun angle needs a couple of decimetres of offset
            // to stay clean without detaching the contact shadow.
            sun.shadow.normalBias = 0.45;
            // bias is in NORMALISED depth, not metres: updateLightPositions()
            // keeps the light 1200 m past the focus with near/far 1/3000, so one
            // depth unit spans 2999 m and the old -0.0012 was 3.6 m of offset --
            // more than a car (1.5 m), a pedestrian (1.8 m) or a mailbox (1.25 m)
            // is tall, so none of them ever cast a shadow (R148). -0.0002 is
            // 0.6 m: contacts stay clean and the facades show no acne.
            sun.shadow.bias = -0.0002;
            scene.add(sun);
            scene.add(sun.target);

            fill = new DirectionalLight(0x8fb0d8, 0.55);
            fill.castShadow = false;
            scene.add(fill);
            scene.add(fill.target);

            ambient = new AmbientLight(0x9fb4d8, 0.5);
            scene.add(ambient);

            _fog = new Fog(0xb9d2e8, 330, 5100);
            scene.fog = _fog;

            setHour(12);
        }

        // The dome's bitmap and texture, handed in once by the demo (it owns the
        // geometry). SkyRig then repaints in place on every clock change.
        public function attachDome(dome:Mesh, texture:Texture, bmp:BitmapData):void
        {
            this.dome = dome;
            this.domeMaterial = dome.material as MeshBasicMaterial;
            _skyTex = texture;
            _skyBmp = bmp;
            paintSky();
        }

        // ---------------------------------------------------------------- clock

        public function setHour(h:Number):void
        {
            hour = h - Math.floor(h / 24) * 24;

            var H:Number = (hour - 12) * 15 * Math.PI / 180;   // hour angle
            var sinAlt:Number = Math.sin(LATITUDE) * Math.sin(DECLINATION)
                              + Math.cos(LATITUDE) * Math.cos(DECLINATION) * Math.cos(H);
            if (sinAlt > 1) sinAlt = 1;
            if (sinAlt < -1) sinAlt = -1;
            var alt:Number = Math.asin(sinAlt);
            // Azimuth from south, positive westward.
            var az:Number = Math.atan2(Math.sin(H),
                                       Math.cos(H) * Math.sin(LATITUDE)
                                       - Math.tan(DECLINATION) * Math.cos(LATITUDE));
            altitudeDeg = alt * 180 / Math.PI;

            // Sun direction in a frame where north is -Z and east is +X, then
            // rotated into the commissioner's grid.
            var azFromNorth:Number = az + Math.PI;
            var cosAlt:Number = Math.cos(alt);
            var sx:Number = cosAlt * Math.sin(azFromNorth);
            var sy:Number = Math.sin(alt);
            var sz:Number = -cosAlt * Math.cos(azFromNorth);
            var c:Number = Math.cos(GRID_ROTATION);
            var s:Number = Math.sin(GRID_ROTATION);
            _dir.set(sx * c + sz * s, sy, -sx * s + sz * c);

            // nightFactor ramps over the 12 deg around the horizon: full day above
            // +8, full night below -4.
            var night:Number = (8 - altitudeDeg) / 12;
            if (night < 0) night = 0;
            if (night > 1) night = 1;
            nightFactor = night;
            var day:Number = 1 - night;
            // Leaving preset mode: restore the 24 h rig's own glow / fog / cloud constants.
            presetMode = false;
            glowZenithHex = 0x3b3630;
            glowHorizonHex = 0x3b3630;
            glowWeight = nightFactor;
            fogDensity = 0.00024;
            cloudCoverage = 0.36;
            cloudDensity = 0.38;

            // Golden hour peaks at the horizon and is gone by +14 deg.
            var golden:Number = 1 - Math.min(1, Math.abs(altitudeDeg) / 14);
            if (altitudeDeg < -4) golden = 0;
            _fogSun = 1 - 0.25 * golden;

            // ---- sun
            if (altitudeDeg > 0)
            {
                // Gap batch P0-D: a touch warmer than 0xfff6e8 (the reference's day
                // light is a warm key, not white) -- still fades to near-white high up.
                sunHex = CityTextures.mixColor(0xffa04a, 0xffefd2, Math.min(1, altitudeDeg / 22));
                // 3.10 clipped every sun-facing wall to white (a midtown palisade read
                // as one pale mass from the ESB deck): with no shadow term the direct
                // light is the ONLY thing separating faces, so it has to stay inside
                // the highlight range instead of saturating it.
                sun.intensity = 0.30 + 2.05 * Math.min(1, altitudeDeg / 12);
            }
            else
            {
                // Below the horizon the key becomes the moon: enough to read roof
                // silhouettes without flattening the night.
                sunHex = 0x7d90b8;
                sun.intensity = 0.10 + 0.10 * night;
            }
            sun.color.setHex(sunHex);

            // ---- sky fill (the hemisphere light the kit does not have)
            fill.color.setHex(CityTextures.mixColor(0x8fb0d8, 0x1e2a44, night));
            // 0.18 + 0.72*day flattened every wall into the same tone: with the
            // shadow term inert on this backend, ambient+fill is the ONLY thing
            // that separates a sunlit facade from a shaded one, and too much of it
            // turns the city into an overcast massing model.
            // 0.40 -> 0.55 on the day term: a street canyon gets almost no direct
            // sun, so every facade in it is lit by these two numbers alone. At the
            // old value the whole avenue read as underexposed mud next to the
            // reference, whose hemisphere + env map does this job for free.
            fill.intensity = 0.15 + 0.46 * day;

            // ---- ambient: blue by day, warm at golden hour, sodium-grey at night.
            // The night colour is deliberately NOT navy (0x27314e): with no
            // environment map the ambient term is the only light a wall gets after
            // dark, and a navy ambient times a dark blue wall renders pure black --
            // the facades lost their silhouettes entirely. A warm grey is what a
            // city's own light pollution actually looks like.
            ambient.color.setHex(CityTextures.mixColor(
                CityTextures.mixColor(0xa8bcd6, 0xe0b493, golden), 0x6a7080, night));
            // The night ambient is ~6x the daylight value in INTENSITY terms, and
            // that is not a typo: material and light colours are converted sRGB ->
            // linear, so 0x6a7080 is 0.14 linear, and the road's asphalt is 0.11
            // linear albedo. 0.34 * 0.14 * 0.11 is 0.005 -- black. Total ambient
            // energy after dark is roughly a sixth of the sun's, which is what a
            // city's own light pollution is worth.
            // Sky ambient, not a mood light: this is what a real canyon bounces off
            // the sky and the pavement opposite. Raised with the fill above, and the
            // sum is kept <= ~1.0 so sunlit walls still separate from shaded ones.
            ambient.intensity = 0.24 + 0.44 * day + 2.05 * (1 - day);

            // ---- sky + fog
            skyZenithHex = CityTextures.mixColor(0x2f6bb0, 0x070c1c, night);
            var horizonDay:uint = CityTextures.mixColor(0xc2d8ea, 0xf6b67f, golden);
            skyHorizonHex = CityTextures.mixColor(horizonDay, 0x232a3a, night);

            // Gap batch P0-D (remaining): the fog used to BE the horizon colour, so
            // the far skyline dissolved into the same clean blue as the sky and read
            // as a flat cutout. Distance haze at a low sun is a little warm and
            // lifted: mix a dusty rose into the horizon colour while the sun is up
            // (strongest at golden hour) and leave the night fog untouched.
            var hazeHex:uint = CityTextures.mixColor(skyHorizonHex, 0xcbb4c2,
                                                     (0.22 + 0.26 * golden) * (1 - night));
            if (_fog != null)
            {
                _fog.color.setHex(hazeHex);
            }
            if (_scene.background is Color)
            {
                (_scene.background as Color).setHex(skyHorizonHex);
            }

            paintSky();
            updateLightPositions();
        }

        // Repaint the dome gradient: zenith -> horizon -> below-horizon haze. One
        // 256-row bitmap, so this is ~256 fillRect calls, i.e. free at clock-change
        // frequency.
        //
        // ROW ORDER: row 0 is the zenith. SphereGeometry's v = 0 is the north pole,
        // and what this backend's upload delivers is v = 0 -> bitmap row 0
        // (measured both ways: with the rows reversed, the sky over midtown came out
        // as the below-horizon haze colour, i.e. the gradient upside down).
        //
        // Two separate traps made this look like "the dome has no texture at all":
        //   * a MIP CHAIN on a sphere 12 km away samples the coarsest level, whose
        //     single texel is the average of the whole gradient -- a flat grey-blue
        //     sky that reads as white;
        //   * the row order above, which turns what is left of the gradient upside
        //     down.
        private function paintSky():void
        {
            if (_skyBmp == null) return;
            var bmp:BitmapData = _skyBmp;
            var h:int = bmp.height;
            var below:uint = CityTextures.mixColor(skyHorizonHex, 0x8a97a6, 0.35);
            var i:int;
            for (i = 0; i < h; i++)
            {
                var t:Number = i / (h - 1);   // row 0 = zenith, last row = nadir
                var col:uint;
                if (t < 0.46)
                {
                    col = CityTextures.mixColor(skyZenithHex, skyHorizonHex, Math.pow(t / 0.46, 1.35));
                }
                else if (t < 0.53)
                {
                    col = skyHorizonHex;
                }
                else
                {
                    var k:Number = Math.min(1, (t - 0.53) / 0.25);
                    col = CityTextures.mixColor(skyHorizonHex, below, k);
                }
                // Light pollution: the sky over Manhattan at night is never the
                // black of the zenith -- it lifts to a warm grey within ~15 deg of
                // the horizon, because that is 4 million windows' worth of glow.
                if (glowWeight > 0.01 && t > 0.30)
                {
                    var gk:Number = Math.min(1, (t - 0.30) / 0.22);
                    var g:Number = gk * glowWeight * 0.75;
                    // Batch 22: the glow layer is the reference's glowZenith ->
                    // glowHorizon gradient (midnight 0x15171d -> 0x524840); the
                    // 24 h clock sets both to 0x3b3630, the old flat lift.
                    col = CityTextures.mixColor(col, CityTextures.mixColor(glowZenithHex, glowHorizonHex, gk), g);
                }
                // Cirrus, as horizontal bands. The dome is painted row by row, so a
                // band is what this representation can express -- and at a street
                // camera looking up, a sky with nothing in it reads as a screenshot
                // of a shader. Three incommensurate sines keep the bands from
                // repeating in a visible rhythm.
                if (nightFactor < 0.98 && t < 0.52)
                {
                    var cw:Number = Math.sin(i * 0.131) * 0.5 + Math.sin(i * 0.047 + 1.7) * 0.32
                                  + Math.sin(i * 0.311 + 4.1) * 0.18;
                    cw = (cw + 1) * 0.5;
                    if (cw > 0.60)
                    {
                        // Fade out at the zenith and again as the sky meets the
                        // buildings: a band that reaches the horizon looks like a
                        // painted stripe on the glass. Gap batch P0-D: the fade used
                        // to close by t=0.50 with a 0.14-wide ramp, so from a street
                        // camera (t ~ 0.44-0.49) the sky was a clean gradient -- the
                        // band now runs to 0.52 with a tighter ramp and a stronger
                        // peak so cirrus actually shows at the horizon.
                        var fade:Number = Math.min(1, t / 0.10) * Math.min(1, (0.52 - t) / 0.07);
                        var amount:Number = Math.min(1, (cw - 0.60) / 0.30) * 0.62 * fade * (1 - nightFactor);
                        // Batch 22: preset cloudDensity scales the painted cirrus
                        // (the 24 h clock sets 0.38, the value this 0.62 was tuned at).
                        amount *= cloudDensity / 0.38;
                        col = CityTextures.mixColor(col, 0xeef2f7, amount);
                    }
                }
                bmp.fillRect(new Rectangle(0, i, bmp.width, 1), col);
            }
            if (_skyTex != null) _skyTex.needsUpdate = true;
        }

        // ---------------------------------------------------------- shadow extent

        public function setFog(on:Boolean, scale:Number):void
        {
            fogOn = on;
            fogScale = scale < 0.05 ? 0.05 : scale;
            if (_scene == null) return;
            _scene.fog = on ? _fog : null;
            setFocus(_focus.x, _focus.z, _extent);
        }

        // Where the shadow cascade is centred, and how wide it is. A street-level
        // camera wants 250 m of crisp shadow; a helicopter at 800 m wants the whole
        // grid and does not care about texel density. Called every frame.
        public function setFocus(x:Number, z:Number, extent:Number):void
        {
            _focus.set(x, 0, z);
            _extent = extent;
            if (_fog != null)
            {
                // Fog follows the shadow extent because both are really "how far can
                // this shot see": a street view is fogged in at 300 m, an aerial one
                // at 6 km. Tying them means one number per camera preset. The panel's
                // visibility knob multiplies that base rather than replacing it --
                // otherwise picking a preset would silently discard the knob.
                // Batch 22: reference fogDensity scales the linear fog range
                // (FogExp2 density -> our linear extent): golden 0.00024 is the
                // reference point (dk = 1), midday 0.00018 reaches 1.33x farther,
                // twilight 0.00032 0.75x, midnight 0.0002 1.2x.
                var dk:Number = LightPresets.FOG_REF / fogDensity;
                _fog.near = Math.max(60, extent * 0.55 * fogScale * _fogSun) * dk;
                _fog.far = extent * 8.5 * fogScale * _fogSun * dk;
            }
            updateLightPositions();
        }

        // ---------------------------------------------------------- presets (batch 22)

        // Apply one blended lighting state (city.LightPresets state object).
        // The preset constants are the reference's; SUN_K / hemiK / the fog-density
        // scale are this port's calibration into the simplified light rig (see the
        // LightPresets header comment).
        public function applyLightState(s:Object):void
        {
            presetMode = true;
            var ld:Array = s["lightDir"] as Array;
            _dir.set(Number(ld[0]), Number(ld[1]), Number(ld[2]));
            var dl:Number = Math.sqrt(_dir.x * _dir.x + _dir.y * _dir.y + _dir.z * _dir.z);
            if (dl > 1e-6)
            {
                _dir.set(_dir.x / dl, _dir.y / dl, _dir.z / dl);
            }
            var sy:Number = _dir.y;
            if (sy > 1) sy = 1;
            if (sy < -1) sy = -1;
            altitudeDeg = Math.asin(sy) * 180 / Math.PI;

            nightFactor = Number(s["nightFactor"]);
            var lc:Array = s["lightColor"] as Array;
            sun.color.setRGB(Number(lc[0]), Number(lc[1]), Number(lc[2]));
            sun.intensity = Number(s["lightIntensity"]) * LightPresets.SUN_K;
            sunHex = LightPresets.linearToHex(Number(lc[0]), Number(lc[1]), Number(lc[2]));

            var hs:Array = s["hemiSky"] as Array;
            var hg:Array = s["hemiGround"] as Array;
            var hi:Number = Number(s["hemiIntensity"]) * LightPresets.hemiK(nightFactor);
            ambient.color.setRGB(Number(hs[0]), Number(hs[1]), Number(hs[2]));
            ambient.intensity = hi * 0.5;
            fill.color.setRGB(Number(hg[0]), Number(hg[1]), Number(hg[2]));
            fill.intensity = hi * 0.5;

            var st:Array = s["skyTop"] as Array;
            var sh:Array = s["skyHorizon"] as Array;
            skyZenithHex = LightPresets.linearToHex(Number(st[0]), Number(st[1]), Number(st[2]));
            skyHorizonHex = LightPresets.linearToHex(Number(sh[0]), Number(sh[1]), Number(sh[2]));
            var gz:Array = s["glowZenith"] as Array;
            var gh:Array = s["glowHorizon"] as Array;
            glowZenithHex = LightPresets.linearToHex(Number(gz[0]), Number(gz[1]), Number(gz[2]));
            glowHorizonHex = LightPresets.linearToHex(Number(gh[0]), Number(gh[1]), Number(gh[2]));
            glowWeight = nightFactor;

            var fc:Array = s["fogColor"] as Array;
            var fogHex:uint = LightPresets.linearToHex(Number(fc[0]), Number(fc[1]), Number(fc[2]));
            fogDensity = Number(s["fogDensity"]);
            cloudCoverage = Number(s["cloudCoverage"]);
            cloudDensity = Number(s["cloudDensity"]);
            _fogSun = 1;
            if (_fog != null) _fog.color.setHex(fogHex);
            if (_scene.background is Color)
            {
                (_scene.background as Color).setHex(skyHorizonHex);
            }

            paintSky();
            setFocus(_focus.x, _focus.z, _extent);
        }

        private function updateLightPositions():void
        {
            // The light sits 1200 m along the sun direction from the focus point, so
            // the ortho depth range is fixed and the shadow camera never has to
            // chase the sun's absolute position.
            sun.position.set(_focus.x + _dir.x * 1200,
                             _focus.y + _dir.y * 1200,
                             _focus.z + _dir.z * 1200);
            sun.target.position.set(_focus.x, _focus.y, _focus.z);
            sun.target.matrixWorldNeedsUpdate = true;

            var cam:OrthographicCamera = sun.shadow.camera;
            cam.left = -_extent;
            cam.right = _extent;
            cam.top = _extent;
            cam.bottom = -_extent;
            cam.near = 1;
            cam.far = 3000;
            cam.updateProjectionMatrix();

            // Sky fill comes from the opposite azimuth, high up: the stand-in for the
            // hemisphere light.
            fill.position.set(_focus.x - _dir.x * 800, 620, _focus.z - _dir.z * 800);
            fill.target.position.set(_focus.x, _focus.y, _focus.z);
            fill.target.matrixWorldNeedsUpdate = true;
        }

        // The fog object itself, so the native material can read the same near/far
        // the AGAL path uses. `_fog.near/far` are rewritten by setFocus() on every
        // camera preset, so a copy taken at build time would be silently stale.
        public function get fog():Fog { return _fog; }

        public function get sunDirX():Number { return _dir.x; }
        public function get sunDirY():Number { return _dir.y; }
        public function get sunDirZ():Number { return _dir.z; }

        public function get shadowExtent():Number { return _extent; }
    }
}