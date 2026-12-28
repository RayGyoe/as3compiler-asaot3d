// NycPanelState -- the control panel's model.
//
// WHY A MODEL AT ALL (and not "the widget writes the scene"): a widget reports and
// then STOPS. The frame loop is the only code that reads this object and writes
// Scene / Light / Fog / Camera, so the panel and the shader can never disagree
// about the current value. `apps/panel-m24` is the reference for the split; the
// reason it matters here is that half of these knobs (hour, glow) drive state that
// is otherwise written by keyboard shortcuts, and two writers is exactly how a
// slider ends up showing 21.5 while the sky is at noon.
//
// Values are the AUTHOR's units (hours, metres, 0..1 density), never the widget's
// 0..1. The mapping lives in the two accessors next to each field, so no view and
// no renderer ever repeats the arithmetic.
package city
{
    public class NycPanelState
    {
        // Batch 25: the 11 camera presets of reference cameras.js, in CAMERA_PRESETS
        // order (the select hands back an index that indexes Cameras.PRESETS).
        public static const VIEWS:Array = [
            "1  3rd-Person Chase",
            "2  Low-Angle Action",
            "3  First-Person / Cockpit",
            "4  Central Park Oasis",
            "5  5th Ave & Empire State",
            "6  Times Square Crossroads",
            "7  42nd St · Chrysler & GCT",
            "8  Empire State 86th Deck",
            "9  Bryant Park & NYPL",
            "10 East River & Skyline",
            "11 Auto-Director Aerial"
        ];

        // Tone-mapping operators the panel offers. The select hands back an INDEX,
        // so the list of r187 values is kept next to the labels (the same reason
        // panel-m24 has TONE_VALUES / TONE_LABELS: 5 is skipped in r187). Default is
        // ACES filmic, the look the lighting rig was tuned with.
        public static const TONE_VALUES:Array = [4, 6, 7, 2, 3, 1];
        public static const TONE_LABELS:Array = ["ACES", "AgX", "Neutral", "Reinhard", "Cineon", "Linear"];

        public static function toneLabel(mode:int):String
        {
            for (var i:int = 0; i < TONE_VALUES.length; i++)
            {
                if (TONE_VALUES[i] == mode) return TONE_LABELS[i];
            }
            return "None";
        }

        public var hour:Number = 15.5;
        // Lighting preset (batch 22, reference TIME_PRESETS): 0 golden / 1 midday /
        // 2 twilight / 3 midnight; -1 = the free 24 h clock above. Set by the four
        // CLOCK buttons (NycPanelView), cleared by any slider move.
        public var lightPreset:int = -1;
        public var glow:Number = 1.0;        // multiplies the window/lamp emissive
        public var traffic:Number = 1.0;     // 0..1 of the 900 cars actually drawn
        public var crowd:Number = 1.0;       // 0..1 of the 384 pedestrians
        public var fogOn:Boolean = true;
        public var fogScale:Number = 1.0;    // multiplies the extent-derived fog range
        // ON by default: the sun shadow cascade is now a native R32F shadow map
        // (CityShadow) sampled in CityNative.FS, which is what gives the street its
        // canyon shading. TRAP: this field is the MODEL and the frame loop is the
        // sole scene writer -- it drives CityShadow, NOT sun.castShadow (that flag
        // stays false so AGALRenderer's broken-on-D3D12 shadow prepass never runs).
        // Editing SkyRig's `sun.castShadow` alone does nothing.
        public var shadows:Boolean = true;
        // Sun shadow strength = DirectionalLightShadow.intensity (M42): 1 = full
        // shadow, 0 = lit. Written to sun.shadow.intensity by the frame loop and
        // read straight into CityNative's uShadowIntensity (mix(1.0, sh, it)).
        public var shadowIntensity:Number = 1.0;
        // Tone-mapping operator, r187 numbering (4 ACES default, 6 AgX, 7 Neutral,
        // 2 Reinhard, 3 Cineon, 1 Linear). The panel select lists TONE_VALUES.
        public var toneMode:int = 4;
        // Ambience (CitySound): a synthesized 4 s city bed. OFF by default --
        // an unsolicited looping sound at launch is not something a demo should do,
        // and the S key / panel checkbox is the one way to turn it on.
        public var soundOn:Boolean = false;
        public var soundVol:Number = 0.55;   // 0..1 channel volume
        public var view:int = 0;
        // Bumped by `view` and `reset` so the app knows to re-run the camera rig
        // even when the select is re-picked with the same index (the one gesture a
        // user makes after dragging the camera away).
        public var viewRequest:int = 0;

        public function hour01():Number { return hour / 24; }
        public function setHour01(v:Number):void { hour = v * 24; }

        public function glow01():Number { return glow / 3; }
        public function setGlow01(v:Number):void { glow = v * 3; }

        public function fogScale01():Number { return fogScale / 2.5; }
        public function setFogScale01(v:Number):void { fogScale = 0.15 + v * 2.35; }

        public function pickView(i:int):void
        {
            view = i;
            viewRequest++;
        }

        public function reset():void
        {
            hour = 15.5;
            lightPreset = -1;
            glow = 1.0;
            traffic = 1.0;
            crowd = 1.0;
            fogOn = true;
            fogScale = 1.0;
            shadows = true;
            shadowIntensity = 1.0;
            toneMode = 4;
            soundOn = false;
            soundVol = 0.55;
            view = 0;
            viewRequest++;
        }
    }
}