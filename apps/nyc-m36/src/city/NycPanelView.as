// NycPanelView -- the control panel's description (asaotui, linked in place).
//
// The tree is DESCRIBED, not built: render() returns a fresh Node tree and
// asaot.ui reconciles it against the retained one, so widget instances (and their
// drag state) survive a re-description. Every control therefore carries a stable
// `key` -- without one the reconciler matches positionally and a click that
// inserted a row would re-create the slider under the pointer.
//
// WHERE IT SITS: the root is the full stage and the panel is pushed to the right
// edge, which leaves the top-left Stats HUD and the whole 3D view uncovered. That
// is the same split a three.js example makes between stats.js and lil-gui, and it
// is the seat asaot3d reserved for panels (README §8).
package city
{
    import asaot.ui.ButtonNode;
    import asaot.ui.Dirty;
    import asaot.ui.Node;
    import asaot.ui.View;
    import asaot.ui.button;
    import asaot.ui.checkbox;
    import asaot.ui.column;
    import asaot.ui.divider;
    import asaot.ui.row;
    import asaot.ui.select;
    import asaot.ui.slider;
    import asaot.ui.text;
    import asaot.ui.style.Length;

    public class NycPanelView extends View
    {
        public static const PANEL_W:Number = 268;
        public static const PANEL_PAD:Number = 14;
        public static const PANEL_GAP:Number = 8;

        private var state:NycPanelState;
        private var changed:Function;
        private var _stageW:Number = 1280;
        private var _stageH:Number = 720;

        // WHICH DROPDOWN IS OPEN, if any ("tone" or "view").
        //
        // `open` is AUTHOR-OWNED in asaotui's select: the widget only reports the
        // intent through onOpenChange and this view re-describes, which is what keeps
        // the dropdown a pure function of the model (SelectWidget.onClickAt calls
        // n.extra[OPEN_FN], a null function when the author passed no onOpenChange).
        // Without this wiring the caret is a picture of a menu that cannot open:
        // measured on the web page, clicking CAMERA did nothing at all -- no list, no
        // exception. OceanPanelView (ocean-m34) is the reference wiring.
        private var _openKey:String = null;

        public function NycPanelView(state:NycPanelState, changed:Function):void
        {
            super();
            this.state = state;
            this.changed = changed;
        }

        // Called from the app's createScene() and onViewportResize(). The width is
        // what the pointer guard needs; the height is kept for the same reason the
        // ocean panel keeps it (a staged future scroll view), not used yet.
        public function setStageSize(w:int, h:int):void
        {
            _stageW = w;
            _stageH = h;
        }

        // DOES THE PANEL OWN THIS POINTER? Read by `OrbitControls.pointerFilter`,
        // the AIR stand-in for the DOM layering that keeps three.js's GUI out of
        // the canvas's pointer stream: in AIR the panel's mouse-down bubbles to the
        // same `stage` listener that orbits the camera, so dragging a slider would
        // also rotate the city.
        //
        // It answers from LAYOUT, not from a hit test on a display object, because
        // an open dropdown is hoisted onto the stage container (SelectWidget.
        // liftForPopup) and is therefore not a descendant of the panel box. The
        // panel is full-height and right-aligned, so the answer is one compare.
        public function blocksPointer(x:Number, y:Number):Boolean
        {
            return x >= _stageW - PANEL_W;
        }

        public override function render():Node
        {
            var self:NycPanelView = this;
            var s:NycPanelState = this.state;
            var cb:Function = this.changed;

            return row({ flexDirection: "row", justifyContent: "flex-end",
                         size: [Length.pct(1), Length.pct(1)] }, [
                column({ key: "panel", width: Length.px(PANEL_W), height: Length.pct(1),
                         background: 0x0C1017, padding: PANEL_PAD, gap: PANEL_GAP,
                         borderWidths: [0, 0, 0, 1], borderColor: 0x1E2634,
                         text: { color: 0xC9D2E0 } }, [
                    text("SLOP NEW YORK", { text: { fontSize: 13, fontWeight: "bold",
                                                    color: 0xEDF2F8 } }),
                    text("asaotui · linked in place", { text: { fontSize: 10, color: 0x6E7A90 } }),
                    divider({ size: [Length.pct(1), Length.px(1)], background: 0x1E2634 }),

                    // ---- clock ------------------------------------------------
                    text("CLOCK", { text: { fontSize: 9, fontWeight: "bold", color: 0x5C6779 } }),
                    slider(timeLabel(s.hour), { key: "hour", value: s.hour01(),
                        onChange: function (v:Number):void { s.setHour01(v); cb(Dirty.ALL); } }),
                    // Batch 22: the four buttons are the reference's four TIME_PRESETS
                    // (golden 19:50 / midday 12:57 / twilight 20:55 / midnight 23:00),
                    // cross-faded over 2 s by NycM36. They write the model; applyPanel()
                    // moves the slider to the preset's hour and starts the transition.
                    // The slider above stays the free 24 h clock.
                    row({ key: "quickHour", gap: 4 }, [
                        button({ key: "lp0", label: "19:50",
                                 onClick: function ():void { s.lightPreset = 0; cb(Dirty.ALL); } }),
                        button({ key: "lp1", label: "12:57",
                                 onClick: function ():void { s.lightPreset = 1; cb(Dirty.ALL); } }),
                        button({ key: "lp2", label: "20:55",
                                 onClick: function ():void { s.lightPreset = 2; cb(Dirty.ALL); } }),
                        button({ key: "lp3", label: "23:00",
                                 onClick: function ():void { s.lightPreset = 3; cb(Dirty.ALL); } })
                    ]),
                    slider("Glow " + round2(s.glow), { key: "glow", value: s.glow01(),
                        onChange: function (v:Number):void { s.setGlow01(v); cb(Dirty.ALL); } }),

                    // ---- camera (view) ---------------------------------------
                    // ABOVE the other sections on purpose: asaotui's select opens its
                    // dropdown BELOW the trigger and the window edge is a real clip -- at
                    // the old bottom position only 2 of the 6 views were visible. The
                    // six-row list is 6 x 26 (OverlayChrome.MENU_ITEM) tall, so the trigger
                    // needs that much room below it.
                    // ---- camera ----------------------------------------------
                    text("CAMERA", { text: { fontSize: 9, fontWeight: "bold", color: 0x5C6779 } }),
                    select({ key: "view", value: NycPanelState.VIEWS[s.view],
                             options: NycPanelState.VIEWS, width: PANEL_W - 2 * PANEL_PAD,
                             open: _openKey == "view",
                             onOpenChange: function (o:Boolean):void { self.setOpen(o, "view"); },
                             onSelect: function (i:int):void {
                                 s.pickView(i);
                                 self.setOpen(false, "view");
                                 cb(Dirty.ALL);
                             } }),

                    // ---- street ----------------------------------------------
                    text("STREET", { text: { fontSize: 9, fontWeight: "bold", color: 0x5C6779 } }),
                    slider("Traffic " + int(s.traffic * 100) + "%", { key: "traffic",
                        value: s.traffic,
                        onChange: function (v:Number):void { s.traffic = v; cb(Dirty.ALL); } }),
                    slider("Pedestrians " + int(s.crowd * 100) + "%", { key: "crowd",
                        value: s.crowd,
                        onChange: function (v:Number):void { s.crowd = v; cb(Dirty.ALL); } }),

                    // ---- atmosphere ------------------------------------------
                    text("ATMOSPHERE", { text: { fontSize: 9, fontWeight: "bold", color: 0x5C6779 } }),
                    // Tone mapping sits at the TOP of the section: a six-row dropdown
                    // needs 164 px below its trigger, and at the section end the window
                    // edge (604 px canvas) clipped the last rows.
                    select({ key: "tone", value: NycPanelState.toneLabel(s.toneMode),
                             options: NycPanelState.TONE_LABELS, width: PANEL_W - 2 * PANEL_PAD,
                             open: _openKey == "tone",
                             onOpenChange: function (o:Boolean):void { self.setOpen(o, "tone"); },
                             onSelect: function (i:int):void {
                                 s.toneMode = NycPanelState.TONE_VALUES[i];
                                 self.setOpen(false, "tone");
                                 cb(Dirty.ALL);
                             } }),
                    checkbox({ key: "fog", label: "Haze", checked: s.fogOn,
                               onChange: function (v:Boolean):void { s.fogOn = v; cb(Dirty.ALL); } }),
                    slider("Visibility " + int(s.fogScale * 100) + "%", { key: "fogS",
                        value: s.fogScale01(),
                        onChange: function (v:Number):void { s.setFogScale01(v); cb(Dirty.ALL); } }),
                    checkbox({ key: "shadow", label: "Sun shadows",
                               checked: s.shadows,
                               onChange: function (v:Boolean):void { s.shadows = v; cb(Dirty.ALL); } }),
                    slider("Shadow strength " + int(s.shadowIntensity * 100) + "%", { key: "shInt",
                        value: s.shadowIntensity,
                        onChange: function (v:Number):void { s.shadowIntensity = v; cb(Dirty.ALL); } }),

                    // ---- audio -----------------------------------------------
                    text("AUDIO", { text: { fontSize: 9, fontWeight: "bold", color: 0x5C6779 } }),
                    checkbox({ key: "amb", label: "Ambience (S)",
                               checked: s.soundOn,
                               onChange: function (v:Boolean):void { s.soundOn = v; cb(Dirty.ALL); } }),
                    slider("Volume " + int(s.soundVol * 100) + "%", { key: "vol",
                        value: s.soundVol,
                        onChange: function (v:Number):void { s.soundVol = v; cb(Dirty.ALL); } }),

                    button({ key: "reset", label: "Reset",
                             onClick: function ():void { s.reset(); cb(Dirty.ALL); } })
                ])
            ]);
        }

        // Open or close one dropdown. Closing is unconditional (any key closes,
        // including the one being clicked) because two open menus at once is not a
        // state the widget set can express; opening is keyed so the OTHER one closes.
        public function setOpen(open:Boolean, key:String):void
        {
            var next:String = open ? key : null;
            if (this._openKey == next) return;
            this._openKey = next;
            this.changed(Dirty.ALL);
        }

        private static function round2(v:Number):String
        {
            return String(Math.round(v * 100) / 100);
        }

        // "18:30" -- the same clock the HUD prints, so the slider label and the HUD
        // cannot disagree about what hour it is.
        private static function timeLabel(h:Number):String
        {
            var hh:int = int(h);
            var mm:int = int((h - hh) * 60 + 0.5);
            if (mm >= 60) { mm -= 60; hh = (hh + 1) % 24; }
            var s:String = (mm < 10) ? ("0" + mm) : String(mm);
            return "Time " + hh + ":" + s;
        }
    }
}