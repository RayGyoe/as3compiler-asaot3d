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
        // The same six viewpoints the number keys select. Kept here as well
        // because the select must show a label, and a label list that does not
        // line up with the app's PRESET_NAMES is a silent off-by-one.
        public static const VIEWS:Array = [
            "1  Fifth Ave / ESB",
            "2  Times Square",
            "3  ESB observation deck",
            "4  Bryant Park",
            "5  Helicopter",
            "6  Central Park south"
        ];

        public var hour:Number = 15.5;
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
            glow = 1.0;
            traffic = 1.0;
            crowd = 1.0;
            fogOn = true;
            fogScale = 1.0;
            shadows = true;
            view = 0;
            viewRequest++;
        }
    }
}