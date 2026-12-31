// LightPresets -- the reference's four time-of-day lighting presets
// (lighting.js TIME_PRESETS) and their post-processing looks
// (post-processing.js LOOKS), with the reference's 2 s cross-fade.
//
// The preset constants are the reference's, verbatim: sun / moon directions from
// skyDirection(elevation, bearing), light / hemisphere / sky / fog colours
// (hex -> linear, blended linear like THREE.Color), fogDensity, interiorGlow,
// roadWetness, envIntensity, canyonBounce, mieCoefficient, cloudCoverage,
// cloudDensity, skyExposure, nightFactor, glowZenith / glowHorizon, and the four
// LOOKS (exposure / contrast / saturation / balance / bloom / threshold).
//
// WHAT THIS PORT DOES WITH THEM (SkyRig.applyLightState + NycM36):
//   sun / moon direction + colour  -> DirectionalLight (intensity * SUN_K)
//   hemiSky / hemiGround / hemiIntensity -> AmbientLight + DirectionalLight fill
//     (the kit has no HemisphereLight) at hemiK(nightFactor) * hemiIntensity,
//     split 50/50; the night boost compensates for the missing ~240 dynamic
//     lights and IBL of the reference renderer (same reason the 24 h rig's
//     night ambient is ~6x its day value in linear terms)
//   skyTop / skyHorizon + glowZenith / glowHorizon -> the sky dome gradient
//   fogColor / fogDensity -> Fog colour; the linear fog far plane scales by
//     FOG_REF / fogDensity (reference is FogExp2 + height fog; ours is linear)
//   interiorGlow -> City.setInteriorGlow (windows / lamps / god-ray sunActive)
//   roadWetness -> CityNativeSet.reflectStrength (roadWetness * 2.14)
//   envIntensity -> CityNativeSet.probeStrength (envIntensity / 0.54)
//   cloudCoverage / cloudDensity -> the painted cirrus amount
//
// NOT HERE (threejs-gap.md §4): the look's balance / contrast / saturation /
// vignette / bloom and the log-blended skyExposure window need a screen-space
// post pass the present path does not have; the renderer keeps exposure 1.30
// and the reference exposure is folded into the calibrated light constants.
package shcity
{
    public class LightPresets
    {
        public static const GRID_BEARING:Number = 29.02;
        public static const COUNT:int = 4;
        public static const IDS:Array = ["golden", "midday", "twilight", "midnight"];
        public static const LABELS:Array = ["19:50 golden", "12:57 midday", "20:55 twilight", "23:00 midnight"];
        // The hour each preset represents (slider position while a preset is active).
        public static const HOURS:Array = [19.8333, 12.95, 20.9167, 23.0];

        // Calibration into this renderer's light units (the 24 h rig was tuned
        // with exposure 1.30, sun ~2.35 and ambient+fill ~1.3 at midday).
        public static const SUN_K:Number = 0.47;     // x lightIntensity
        public static const HEMI_DAY_K:Number = 0.82;
        public static const HEMI_NIGHT_K:Number = 5.0;
        public static const FOG_REF:Number = 0.00024;   // golden's fogDensity

        // Reference TIME_PRESETS (lighting.js:47-128) + LOOKS (post-processing.js:19-24).
        public static const PRESETS:Array = [
            { id:"golden", sunEl:6, sunBr:299, moonEl:0, moonBr:0,
              lightColor:0xffbb78, lightIntensity:5.0,
              hemiSky:0x9abbe6, hemiGround:0xc88a62, hemiIntensity:1.48,
              skyTop:0x2c568c, skyHorizon:0xebd1b5,
              fogColor:0xdcc5ae, fogDensity:0.00024,
              interiorGlow:0.48, roadWetness:0.28, envIntensity:0.54, canyonBounce:0.52,
              mie:0.03, cloudCoverage:0.36, cloudDensity:0.38, skyExposure:0.25,
              nightFactor:0.0, glowZenith:0x46588c, glowHorizon:0x7c7489,
              exposure:1.04, contrast:1.12, saturation:1.08, balance:[1.045, 1.00, 0.955],
              bloom:0.24, bloomThreshold:1.20 },
            { id:"midday", sunEl:71, sunBr:180, moonEl:0, moonBr:0,
              lightColor:0xfff5e8, lightIntensity:6.6,
              hemiSky:0xaad2ff, hemiGround:0xb89678, hemiIntensity:1.58,
              skyTop:0x225ea8, skyHorizon:0xc8dff5,
              fogColor:0xc6dcf2, fogDensity:0.00018,
              interiorGlow:0.24, roadWetness:0.08, envIntensity:0.58, canyonBounce:0.58,
              mie:0.02, cloudCoverage:0.32, cloudDensity:0.35, skyExposure:0.07,
              nightFactor:0.0, glowZenith:0x000000, glowHorizon:0x000000,
              exposure:0.42, contrast:1.10, saturation:1.06, balance:[1.015, 1.00, 0.985],
              bloom:0.18, bloomThreshold:1.35 },
            { id:"twilight", sunEl:-5, sunBr:305, moonEl:8, moonBr:125,
              lightColor:0x8cb0e8, lightIntensity:0.0,
              hemiSky:0x4c6ca8, hemiGround:0x6e5048, hemiIntensity:1.3,
              skyTop:0x102248, skyHorizon:0xb86b6c,
              fogColor:0x353c58, fogDensity:0.00032,
              interiorGlow:1.25, roadWetness:0.55, envIntensity:0.5, canyonBounce:0.32,
              mie:0.02, cloudCoverage:0.40, cloudDensity:0.42, skyExposure:6.0,
              nightFactor:0.0, glowZenith:0x22386e, glowHorizon:0x2e3a5e,
              exposure:1.06, contrast:1.10, saturation:1.08, balance:[1.025, 0.995, 1.015],
              bloom:0.28, bloomThreshold:1.05 },
            { id:"midnight", sunEl:-20, sunBr:335, moonEl:22, moonBr:165,
              lightColor:0x8cb0e8, lightIntensity:0.5,
              hemiSky:0x3b3a44, hemiGround:0x382e36, hemiIntensity:0.72,
              skyTop:0x10131a, skyHorizon:0x3a3029,
              fogColor:0x1a1816, fogDensity:0.0002,
              interiorGlow:1.55, roadWetness:0.62, envIntensity:0.30, canyonBounce:0.18,
              mie:0.025, cloudCoverage:0.22, cloudDensity:0.25, skyExposure:0.022,
              nightFactor:1.0, glowZenith:0x15171d, glowHorizon:0x524840,
              exposure:1.04, contrast:1.08, saturation:1.06, balance:[0.985, 1.00, 1.035],
              bloom:0.30, bloomThreshold:1.00 }
        ];

        // The reference's hemisphere-light calibration curve: the night preset is
        // pushed up to stand in for the dynamic lights and IBL the reference
        // renderer adds on top of the hemisphere light.
        public static function hemiK(nightFactor:Number):Number
        {
            return HEMI_DAY_K + (HEMI_NIGHT_K - HEMI_DAY_K) * nightFactor;
        }

        // lighting.js skyDirection(): elevation above the horizon and compass
        // bearing in degrees from true north, in the grid frame (north = -Z).
        public static function skyDirection(elevation:Number, bearing:Number):Array
        {
            var el:Number = elevation * Math.PI / 180;
            var az:Number = (bearing - GRID_BEARING) * Math.PI / 180;
            return [Math.cos(el) * Math.sin(az), Math.sin(el), -Math.cos(el) * Math.cos(az)];
        }

        public static function s2l(c:Number):Number
        {
            return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
        }

        public static function l2s(v:Number):Number
        {
            if (v <= 0) return 0;
            return v <= 0.0031308 ? v * 12.92 : 1.055 * Math.pow(v, 1.0 / 2.4) - 0.055;
        }

        private static function hexLin(hex:uint):Array
        {
            return [s2l(((hex >> 16) & 0xff) / 255.0),
                    s2l(((hex >> 8) & 0xff) / 255.0),
                    s2l((hex & 0xff) / 255.0)];
        }

        // Linear triple -> 0xRRGGBB (sRGB encoded, what the dome bitmap wants).
        public static function linearToHex(r:Number, g:Number, b:Number):uint
        {
            var ir:int = int(Math.round(l2s(r) * 255));
            var ig:int = int(Math.round(l2s(g) * 255));
            var ib:int = int(Math.round(l2s(b) * 255));
            if (ir < 0) ir = 0; else if (ir > 255) ir = 255;
            if (ig < 0) ig = 0; else if (ig > 255) ig = 255;
            if (ib < 0) ib = 0; else if (ib > 255) ib = 255;
            return (ir << 16) | (ig << 8) | ib;
        }

        // A fresh state object for preset i (same shape as blendStates' out).
        public static function presetState(i:int, out:Object):Object
        {
            if (out == null) out = {};
            var p:Object = PRESETS[i] as Object;
            var moon:Boolean = (p["moonEl"] != 0);
            out["moon"] = moon;
            out["sunDir"] = skyDirection(Number(p["sunEl"]), Number(p["sunBr"]));
            out["lightDir"] = moon ? skyDirection(Number(p["moonEl"]), Number(p["moonBr"]))
                                   : skyDirection(Number(p["sunEl"]), Number(p["sunBr"]));
            out["lightColor"] = hexLin(uint(p["lightColor"]));
            out["lightIntensity"] = Number(p["lightIntensity"]);
            out["hemiSky"] = hexLin(uint(p["hemiSky"]));
            out["hemiGround"] = hexLin(uint(p["hemiGround"]));
            out["hemiIntensity"] = Number(p["hemiIntensity"]);
            out["skyTop"] = hexLin(uint(p["skyTop"]));
            out["skyHorizon"] = hexLin(uint(p["skyHorizon"]));
            out["fogColor"] = hexLin(uint(p["fogColor"]));
            out["fogDensity"] = Number(p["fogDensity"]);
            out["interiorGlow"] = Number(p["interiorGlow"]);
            out["roadWetness"] = Number(p["roadWetness"]);
            out["envIntensity"] = Number(p["envIntensity"]);
            out["canyonBounce"] = Number(p["canyonBounce"]);
            out["mie"] = Number(p["mie"]);
            out["cloudCoverage"] = Number(p["cloudCoverage"]);
            out["cloudDensity"] = Number(p["cloudDensity"]);
            out["skyExposure"] = Number(p["skyExposure"]);
            out["nightFactor"] = Number(p["nightFactor"]);
            out["glowZenith"] = hexLin(uint(p["glowZenith"]));
            out["glowHorizon"] = hexLin(uint(p["glowHorizon"]));
            out["exposure"] = Number(p["exposure"]);
            out["contrast"] = Number(p["contrast"]);
            out["saturation"] = Number(p["saturation"]);
            out["bloom"] = Number(p["bloom"]);
            out["bloomThreshold"] = Number(p["bloomThreshold"]);
            var bal:Array = p["balance"] as Array;
            out["balance"] = [Number(bal[0]), Number(bal[1]), Number(bal[2])];
            return out;
        }

        public static function copyState(src:Object, dst:Object):Object
        {
            if (dst == null) dst = {};
            dst["moon"] = src["moon"];
            dst["sunDir"] = (src["sunDir"] as Array).concat();
            dst["lightDir"] = (src["lightDir"] as Array).concat();
            dst["lightColor"] = (src["lightColor"] as Array).concat();
            dst["hemiSky"] = (src["hemiSky"] as Array).concat();
            dst["hemiGround"] = (src["hemiGround"] as Array).concat();
            dst["skyTop"] = (src["skyTop"] as Array).concat();
            dst["skyHorizon"] = (src["skyHorizon"] as Array).concat();
            dst["fogColor"] = (src["fogColor"] as Array).concat();
            dst["glowZenith"] = (src["glowZenith"] as Array).concat();
            dst["glowHorizon"] = (src["glowHorizon"] as Array).concat();
            dst["balance"] = (src["balance"] as Array).concat();
            var keys:Array = ["lightIntensity", "hemiIntensity", "fogDensity", "interiorGlow",
                              "roadWetness", "envIntensity", "canyonBounce", "mie", "cloudCoverage",
                              "cloudDensity", "skyExposure", "nightFactor", "exposure", "contrast",
                              "saturation", "bloom", "bloomThreshold"];
            var i:int;
            for (i = 0; i < keys.length; i++) dst[keys[i]] = src[keys[i]];
            return dst;
        }

        private static function slerpDir(a:Array, b:Array, t:Number, out:Array):void
        {
            var d:Number = a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
            if (d > 1) d = 1;
            if (d < -1) d = -1;
            var ang:Number = Math.acos(d);
            var s:Number = Math.sin(ang);
            if (s < 1e-4)
            {
                var src:Array = t < 0.5 ? a : b;
                out[0] = src[0]; out[1] = src[1]; out[2] = src[2];
                return;
            }
            var ka:Number = Math.sin((1 - t) * ang) / s;
            var kb:Number = Math.sin(t * ang) / s;
            out[0] = a[0] * ka + b[0] * kb;
            out[1] = a[1] * ka + b[1] * kb;
            out[2] = a[2] * ka + b[2] * kb;
        }

        private static function lerp3(a:Array, b:Array, t:Number, out:Array):void
        {
            out[0] = a[0] + (b[0] - a[0]) * t;
            out[1] = a[1] + (b[1] - a[1]) * t;
            out[2] = a[2] + (b[2] - a[2]) * t;
        }

        // lighting.js blendStates(): colours and amounts lerp, the sky exposure
        // blends on a log scale, directions slerp; between sun and moon the direct
        // light fades out and back in instead of swinging round the sky.
        public static function blendStates(a:Object, b:Object, t:Number, out:Object):Object
        {
            if (out == null) out = {};
            if (out["sunDir"] == null)
            {
                out["sunDir"] = [0, 1, 0]; out["lightDir"] = [0, 1, 0];
                out["lightColor"] = [0, 0, 0]; out["hemiSky"] = [0, 0, 0]; out["hemiGround"] = [0, 0, 0];
                out["skyTop"] = [0, 0, 0]; out["skyHorizon"] = [0, 0, 0]; out["fogColor"] = [0, 0, 0];
                out["glowZenith"] = [0, 0, 0]; out["glowHorizon"] = [0, 0, 0]; out["balance"] = [1, 1, 1];
            }
            lerp3(a["lightColor"] as Array, b["lightColor"] as Array, t, out["lightColor"] as Array);
            lerp3(a["hemiSky"] as Array, b["hemiSky"] as Array, t, out["hemiSky"] as Array);
            lerp3(a["hemiGround"] as Array, b["hemiGround"] as Array, t, out["hemiGround"] as Array);
            lerp3(a["skyTop"] as Array, b["skyTop"] as Array, t, out["skyTop"] as Array);
            lerp3(a["skyHorizon"] as Array, b["skyHorizon"] as Array, t, out["skyHorizon"] as Array);
            lerp3(a["fogColor"] as Array, b["fogColor"] as Array, t, out["fogColor"] as Array);
            lerp3(a["glowZenith"] as Array, b["glowZenith"] as Array, t, out["glowZenith"] as Array);
            lerp3(a["glowHorizon"] as Array, b["glowHorizon"] as Array, t, out["glowHorizon"] as Array);
            lerp3(a["balance"] as Array, b["balance"] as Array, t, out["balance"] as Array);
            var keys:Array = ["lightIntensity", "hemiIntensity", "fogDensity", "interiorGlow", "roadWetness",
                              "envIntensity", "canyonBounce", "mie", "cloudCoverage", "cloudDensity",
                              "nightFactor", "exposure", "contrast", "saturation", "bloom", "bloomThreshold"];
            var i:int;
            for (i = 0; i < keys.length; i++)
            {
                var k:String = keys[i];
                out[k] = Number(a[k]) + (Number(b[k]) - Number(a[k])) * t;
            }
            out["skyExposure"] = Number(a["skyExposure"]) * Math.pow(Number(b["skyExposure"]) / Number(a["skyExposure"]), t);
            slerpDir(a["sunDir"] as Array, b["sunDir"] as Array, t, out["sunDir"] as Array);
            var aMoon:Boolean = Boolean(a["moon"]);
            var bMoon:Boolean = Boolean(b["moon"]);
            if (aMoon == bMoon)
            {
                slerpDir(a["lightDir"] as Array, b["lightDir"] as Array, t, out["lightDir"] as Array);
                out["lightIntensity"] = Number(a["lightIntensity"]) + (Number(b["lightIntensity"]) - Number(a["lightIntensity"])) * t;
                out["moon"] = bMoon;
            }
            else
            {
                var from:Object = t < 0.5 ? a : b;
                slerpDir(from["lightDir"] as Array, from["lightDir"] as Array, 0, out["lightDir"] as Array);
                var fade:Number = 1 - 2 * t;
                if (fade < 0) fade = -fade;
                out["lightIntensity"] = Number(from["lightIntensity"]) * fade;
                out["moon"] = Boolean(from["moon"]);
            }
            return out;
        }
    }
}
