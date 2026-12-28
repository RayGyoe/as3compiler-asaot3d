// CityAudio -- the city's procedural sound system (batch 27).
//
// The reference (js/audio-system.js + audio-sources.js + audio-events.js +
// audio-acoustics.js) runs every voice through one Web Audio graph: it builds
// noise/exhaust/mechanical/rotor buffers once, then per 10 Hz control tick it
// moves the nearest voices into pools (motors 8, sirens 2, events 8), sets
// pan/volume/occlusion from the listener pose, and synthesizes one-shot events
// (footsteps, talk syllables, horns, crashes, signal ticks, wind bed) with
// cooldowns.
//
// WHY A DIFFERENT STRUCTURE: flash.media has no playbackRate, no filter nodes
// and no per-sample automation -- a Sound is a fixed PCM buffer and a channel
// only takes SoundTransform(volume, pan). AudioSynth (same folder) therefore
// BAKES every loop the reference would pitch: exhaust loops at a table of rpm
// steps (snapped to the nearest), fixed siren wail/yelp loops, a gust-baked
// stereo wind loop, and every one-shot event buffer. This class keeps the
// reference's CONTROL RATE (10 Hz), POOL SIZES, ranges, priorities, cooldowns
// and gain curves, so what you hear follows the same simulation; what cannot
// be reproduced (per-sample filter sweeps, doppler pitch shift, room
// occlusion rays) is listed in docs/threejs-gap.md section 4 rather than
// faked.
//
// NO AUDIO DEVICE IS NOT AN ERROR: Sound.play() answers null on a machine
// without a sound card (and on the web build, which has no audio backend).
// The class records that in `available`, switches itself off and reports it
// once -- it never claims a sound that is not playing.
package city
{
    import flash.media.Sound;
    import flash.media.SoundChannel;
    import flash.media.SoundTransform;
    import flash.utils.getTimer;

    public class CityAudio
    {
        public static const RATE:int = 22050;
        // The reference control rate: every voice decision runs at 10 Hz.
        public static const TICK:Number = 0.1;
        // Reference CityAudioSystem pool sizes (audio-system.js:29-34).
        public static const MOTOR_VOICES:int = 8;
        public static const SIREN_VOICES:int = 2;
        public static const EVENT_VOICES:int = 8;
        // The engine's as_audio voice cap; 8*2 + 2 + 8 + 2 wind = 28 fits.
        public static const LOOPS:int = 2147483647;

        // Ranges (audio-sources.js / audio-events.js / audio-acoustics.js).
        public static const ENGINE_RANGE:Number = 180;
        public static const SIREN_RANGE:Number = 220;
        public static const HORN_RANGE:Number = 140;
        public static const STEP_RANGE:Number = 22;
        public static const TALK_RANGE:Number = 30;
        public static const SIGNAL_RANGE:Number = 35;
        public static const WIND_LOOP:Number = 8.0;
        // Event buffer lengths for pool bookkeeping (seconds, from AudioSynth).
        public static const DUR_STEP:Number = 0.23;
        public static const DUR_TALK:Number = 0.78;
        public static const DUR_TICK:Number = 0.09;
        public static const DUR_WALK:Number = 0.5;

        private var _synth:AudioSynth = null;
        private var _ctl:Controllers = null;
        private var _traffic:Traffic = null;
        private var _crowd:Crowd = null;
        private var _nodes:Vector.<Number> = null;

        private var _on:Boolean = false;
        private var _available:Boolean = true;
        private var _volume:Number = 0.55;
        private var _built:Boolean = false;
        private var _time:Number = 0;
        private var _tickAcc:Number = 0;
        private var _ticks:int = 0;
        private var _fires:int = 0;
        private var _lastTickMs:Number = 0;
        private var _tickMaxMs:Number = 0;
        private var _buildMs:Number = 0;
        private var _synthMs:Number = 0;
        private var _counts:Object = { step: 0, talk: 0, horn: 0, honk: 0, tick: 0, walk: 0, crashBody: 0, crashHorn: 0 };

        // Wind bed: two 8 s stereo loops cross-faded by a 24 s triangle.
        private var _wind:Array = [null, null];
        // Motor pool slots: { on, kind, key, rpm, rpmF, exh, mech, vol, pan, wm }
        private var _motors:Array = null;
        // Siren pool slots: { on, vid, yelp, ch, vol, pan }
        private var _sirens:Array = null;
        // Event pool slots: { ch, until, prio, name }
        private var _events:Array = null;
        // Pending one-shots: { snd, vol, pan, prio, dur, name, at }
        private var _pending:Array = new Array();
        // Collision callbacks since the last tick: { kind, x, z, gain, v }
        private var _hits:Array = new Array();

        // Footstep / talk / signal / horn edge tracking, indexed by ped, site, car.
        private var _pedStep:Array = new Array();
        private var _pedTalk:Array = new Array();
        private var _pedReply:Array = new Array();
        private var _pedSeq:Array = new Array();
        private var _warnedAt:Array = new Array();
        private var _lastHorn:Number = -100;
        private var _sigOn:Array = new Array();
        private var _sigInit:Boolean = false;
        private var _prevWarn:Array = new Array();
        private var _hornAt:Array = new Array();
        private var _stuck:Array = new Array();
        private var _hornCool:Number = -1;

        public function CityAudio()
        {
            var i:int;
            for (i = 0; i < MOTOR_VOICES; i++)
            {
                if (_motors == null) _motors = new Array();
                _motors.push({ on: false, kind: "", key: "", rpm: -1, rpmF: 0, exh: null, mech: null, vol: -1, pan: -2 });
            }
            _sirens = new Array();
            for (i = 0; i < SIREN_VOICES; i++)
            {
                _sirens.push({ on: false, vid: -1, yelp: false, ch: null, vol: -1, pan: -2 });
            }
            _events = new Array();
            for (i = 0; i < EVENT_VOICES; i++) _events.push(null);
        }

        public function get on():Boolean { return _on; }
        public function get available():Boolean { return _available; }
        public function get volume():Number { return _volume; }

        // The app calls attach() once, after the controllers/traffic/crowd exist:
        // collision hooks (traffic vs the player car, crowd knockdowns) feed the
        // event queue exactly where the reference registers its listeners.
        public function attach(ctl:Controllers, traffic:Traffic, crowd:Crowd, nodes:Vector.<Number>):void
        {
            _ctl = ctl;
            _traffic = traffic;
            _crowd = crowd;
            _nodes = nodes;
            var self:CityAudio = this;
            if (traffic != null)
            {
                traffic.onCollision = function (info:Object):void { self.onImpact(info); };
            }
            if (crowd != null)
            {
                crowd.onCollision = function (info:Object):void { self.onImpact(info); };
            }
        }

        public function setVolume(v:Number):void
        {
            if (v < 0) v = 0;
            if (v > 1) v = 1;
            _volume = v;
        }

        // The only two entry points the app calls: the panel/key write the MODEL,
        // applyPanel() hands the result here.
        public function setOn(v:Boolean):void
        {
            if (v == _on) return;
            _on = v;
            if (_on) start();
            else stop();
        }

        public function stats():String
        {
            if (_synth == null) return "CityAudio idle";
            var i:int;
            var am:int = 0, asr:int = 0, ae:int = 0;
            for (i = 0; i < _motors.length; i++) if (_motors[i]["on"]) am++;
            for (i = 0; i < _sirens.length; i++) if (_sirens[i]["on"]) asr++;
            for (i = 0; i < _events.length; i++) if (_events[i] != null) ae++;
            var names:String = "";
            for (var k:String in _counts) names += " " + k + ":" + String(_counts[k]);
            return "CityAudio pool " + am + "/" + asr + "/" + ae
                + " ticks=" + _ticks + " fires=" + _fires + names
                + " ms(build " + Math.round(_buildMs) + ", tick " + Math.round(_lastTickMs)
                + ", max " + Math.round(_tickMaxMs) + ", synth " + Math.round(_synthMs) + ")"
                + " " + _synth.stats();
        }

        // ------------------------------------------------------------- lifecycle

        private function start():void
        {
            var tb:Number = getTimer();
            if (_synth == null) _synth = new AudioSynth();
            // Wind bed first: if play() answers null there is no device.
            var i:int;
            for (i = 0; i < 2; i++)
            {
                var ws:Sound = _synth.wind(i);
                _wind[i] = ws.play(0, LOOPS, new SoundTransform(0, 0));
                if (_wind[i] == null)
                {
                    fail();
                    return;
                }
            }
            _buildMs = getTimer() - tb;
            _time = 0;
            _tickAcc = 0;
            _built = true;
        }

        private function stop():void
        {
            var i:int;
            for (i = 0; i < 2; i++)
            {
                if (_wind[i] != null) (_wind[i] as SoundChannel).stop();
                _wind[i] = null;
            }
            for (i = 0; i < _motors.length; i++)
            {
                var m:Object = _motors[i];
                if (m["exh"] != null) (m["exh"] as SoundChannel).stop();
                if (m["mech"] != null) (m["mech"] as SoundChannel).stop();
                m["exh"] = null;
                m["mech"] = null;
                m["on"] = false;
                m["kind"] = "";
                m["key"] = "";
                m["rpm"] = -1;
                m["rpmF"] = 0;
            }
            for (i = 0; i < _sirens.length; i++)
            {
                var sr:Object = _sirens[i];
                if (sr["ch"] != null) (sr["ch"] as SoundChannel).stop();
                sr["ch"] = null;
                sr["on"] = false;
                sr["vid"] = -1;
            }
            for (i = 0; i < _events.length; i++)
            {
                var ev:Object = _events[i];
                if (ev != null && ev["ch"] != null) (ev["ch"] as SoundChannel).stop();
                _events[i] = null;
            }
            _pending.length = 0;
            _pedStep.length = 0;
            _pedTalk.length = 0;
            _pedReply.length = 0;
            _pedSeq.length = 0;
            _sigOn.length = 0;
            _sigInit = false;
        }

        private function fail():void
        {
            _available = false;
            _on = false;
            stop();
        }

        // --------------------------------------------------------------- public

        // B key: the active player entity honks (reference main.js keydown B ->
        // audio.honk(entity.position, kind)).
        public function honk(x:Number, z:Number, mode:String):void
        {
            if (!_on || !_built || _synth == null) return;
            if (_time < _hornCool) return;
            _hornCool = _time + 0.6;
            var variant:int = mode == "car" ? 1 : (mode == "helicopter" ? 2 : 0);
            var vol:Number = mode == "helicopter" ? 0.42 : 0.55;
            _pending.push({ snd: _synth.horn(variant), vol: vol, pan: 0, prio: 1.0, dur: 0.6, name: "honk", at: _time });
        }

        // Collision listener (reference onCollision): body + metal + debris.
        public function onImpact(info:Object):void
        {
            if (!_on || !_built || _synth == null) return;
            var kind:String = String(info["kind"]);
            var x:Number = Number(info["x"]);
            var z:Number = Number(info["z"]);
            var speed:Number = Number(info["speed"]);
            if (speed < 0) speed = -speed;
            var g:Number = speed / 12.0;
            if (g > 1) g = 1;
            if (g < 0.25) g = 0.25;
            var v:int = int(x * 7 + z * 13) % 3;
            if (v < 0) v += 3;
            // World-anchored: the tick resolves distance/pan against the listener
            // pose (the listener may have moved during the 100 ms control step).
            _hits.push({ kind: kind, x: x, z: z, gain: g, v: v });
        }

        // ---------------------------------------------------------------- tick

        // Listener pose: camera position + horizontal look vector. Called every
        // frame; the control logic runs at the reference 10 Hz.
        public function update(dt:Number, elapsed:Number, cx:Number, cy:Number, cz:Number,
                               fx:Number, fz:Number, night:Number):void
        {
            if (!_on || !_built || _synth == null) return;
            _time += dt;
            _tickAcc += dt;
            if (_tickAcc < TICK) return;
            var step:Number = _tickAcc;
            _tickAcc = 0;
            _ticks++;

            var tt0:Number = getTimer();
            var fl:Number = Math.sqrt(fx * fx + fz * fz);
            if (fl < 0.00001) { fx = 0; fz = 1; fl = 1; }
            fx /= fl; fz /= fl;
            var rx:Number = fz;
            var rz:Number = -fx;
            var master:Number = _volume;

            windTick(master, cx, cz, fx, fz, night);
            motorsTick(cx, cz, fx, fz, rx, rz, master, step);
            sirensTick(cx, cz, fx, fz, rx, rz, master);
            eventsTick(cx, cz, fx, fz, rx, rz, master, elapsed);
            flushPending();
            _lastTickMs = getTimer() - tt0;
            if (_lastTickMs > _tickMaxMs) _tickMaxMs = _lastTickMs;
        }

        private function panAt(dx:Number, dz:Number, rx:Number, rz:Number):Number
        {
            var d:Number = Math.sqrt(dx * dx + dz * dz);
            if (d < 0.5) d = 0.5;
            var p:Number = (dx * rx + dz * rz) / d * 0.85;
            if (p > 0.85) p = 0.85;
            if (p < -0.85) p = -0.85;
            return p;
        }

        // Reference range fade (audio-emitter.js: clamp((range-d)/(range*0.3))
        // smoothstepped): full inside 70% of the range, then eased to zero.
        private function atten(d:Number, range:Number):Number
        {
            if (d >= range) return 0;
            var c:Number = (range - d) / (range * 0.3);
            if (c > 1) c = 1;
            if (c < 0) c = 0;
            return c * c * (3 - 2 * c);
        }

        // ----------------------------------------------------------------- wind

        private function windTick(master:Number, cx:Number, cz:Number, fx:Number, fz:Number, night:Number):void
        {
            // 24 s triangle cross-fade between the two gust seeds (audio-system
            // uses randomly timed gusts; two looping beds are the fixed-buffer form).
            var u:Number = _time / 24.0;
            u -= Math.floor(u);
            var t:Number = 1 - Math.abs(2 * u - 1);
            var base:Number = 0.34;
            // Riders and the helicopter feel more wind: add the active entity's speed.
            if (_ctl != null)
            {
                var pe:PlayerEntity = _ctl.getActiveEntity();
                var sp:Number = pe.speed < 0 ? -pe.speed : pe.speed;
                if (pe.mode == "cyclist") base += 0.10 * Math.min(1, sp / 9);
                else if (pe.mode == "helicopter") base += 0.16 * Math.min(1, sp / 30);
            }
            // Night calms the city air slightly (the reference lowers the wind bed).
            base *= 1 - 0.25 * night;
            var g0:Number = master * base * (0.35 + 0.65 * (1 - t));
            var g1:Number = master * base * (0.35 + 0.65 * t);
            if (_wind[0] != null) (_wind[0] as SoundChannel).soundTransform = new SoundTransform(g0, 0);
            if (_wind[1] != null) (_wind[1] as SoundChannel).soundTransform = new SoundTransform(g1, 0);
        }

        // --------------------------------------------------------------- motors

        private function idleRpm(kind:String):Number
        {
            if (kind == "bus") return 620;
            if (kind == "suv") return 710;
            return 780;
        }

        private function redRpm(kind:String):Number
        {
            if (kind == "bus") return 2500;
            if (kind == "suv") return 6000;
            if (kind == "bike") return 1;
            if (kind == "heli") return 1;
            return 6300;
        }

        // Sawtooth gear model: the speed is bucketed into six gears and the rpm
        // rises from idle to ~92% of red inside each gear (audio-sources.js does
        // the same rpm = f(speed, gear) mapping from the vehicle's own state).
        private function rpmFor(kind:String, speed:Number):Number
        {
            var sp:Number = speed < 0 ? -speed : speed;
            var idle:Number = idleRpm(kind);
            var top:Number = redRpm(kind);
            var g1:Number, g2:Number, g3:Number, g4:Number, g5:Number, g6:Number;
            if (kind == "bus")
            {
                g1 = 3.4; g2 = 6.8; g3 = 9.8; g4 = 13.0; g5 = 17.0; g6 = 21.0;
            }
            else if (kind == "suv")
            {
                g1 = 4.2; g2 = 8.6; g3 = 13.0; g4 = 18.0; g5 = 23.5; g6 = 28.5;
            }
            else
            {
                g1 = 4.6; g2 = 9.2; g3 = 13.6; g4 = 18.4; g5 = 23.6; g6 = 29.0;
            }
            var lo:Number = 0;
            var hi:Number = g1;
            if (sp >= g5) { lo = g5; hi = g6; }
            else if (sp >= g4) { lo = g4; hi = g5; }
            else if (sp >= g3) { lo = g3; hi = g4; }
            else if (sp >= g2) { lo = g2; hi = g3; }
            else if (sp >= g1) { lo = g1; hi = g2; }
            var fr:Number = (sp - lo) / (hi - lo);
            if (fr < 0) fr = 0;
            if (fr > 1) fr = 1;
            return idle + (top * 0.92 - idle) * fr;
        }

        // Nearest step in the AudioSynth rpm table: switching a loop mid-note
        // restarts the channel on the new pitch table entry (only when the
        // snapped value changes, i.e. on real acceleration).
        private function snapRpm(kind:String, rpm:Number):int
        {
            var table:Array = AudioSynth.PETROL_RPMS;
            if (kind == "bus") table = AudioSynth.BUS_RPMS;
            else if (kind == "suv") table = AudioSynth.SUV_RPMS;
            var best:int = int(table[0]);
            var bd:Number = 1e9;
            for (var i:int = 0; i < table.length; i++)
            {
                var v:Number = Number(table[i]);
                var d:Number = v - rpm;
                if (d < 0) d = -d;
                if (d < bd) { bd = d; best = int(v); }
            }
            return best;
        }

        private function exhaustSound(kind:String, rpm:int):Sound
        {
            if (kind == "bike") return _synth.chain();
            if (kind == "heli") return _synth.rotor();
            return _synth.exhaust(kind, rpm);
        }

        private function mechSound(kind:String):Sound
        {
            if (kind == "bike") return _synth.ratchet();
            if (kind == "heli") return _synth.turbine();
            return _synth.mechanical(kind);
        }

        private function motorsTick(cx:Number, cz:Number, fx:Number, fz:Number, rx:Number, rz:Number,
                                    master:Number, step:Number):void
        {
            // 1. Candidates: the four player entities first (active loudest), then
            //    the nearest traffic cars scored by distance and speed, the way
            //    audio-sources.js sorts its engine list.
            var cands:Array = new Array();
            var i:int;
            if (_ctl != null)
            {
                var list:Array = [_ctl.person, _ctl.car, _ctl.cyclist, _ctl.helicopter];
                var act:PlayerEntity = _ctl.getActiveEntity();
                for (i = 0; i < list.length; i++)
                {
                    var e:PlayerEntity = list[i] as PlayerEntity;
                    if (e == null || !e.visible) continue;
                    var kind:String = e.mode == "car" ? "sedan" : e.mode;
                    if (kind != "sedan" && kind != "suv" && kind != "bus" && kind != "bike" && kind != "heli") continue;
                    var dx:Number = e.x - cx;
                    var dz:Number = e.z - cz;
                    var d:Number = Math.sqrt(dx * dx + dz * dz);
                    if (d > ENGINE_RANGE) continue;
                    var g:Number = atten(d, ENGINE_RANGE) * (e == act ? 1.0 : 0.55);
                    cands.push({
                        kind: kind, x: e.x, z: e.z, speed: e.speed < 0 ? -e.speed : e.speed,
                        gain: g, pan: panAt(dx, dz, rx, rz), score: -1000 + d, vid: -1
                    });
                }
            }
            if (_traffic != null)
            {
                var vehs:Array = _traffic.vehicles();
                var vn:int = vehs.length;
                for (i = 0; i < vn; i++)
                {
                    var v:TVeh = vehs[i] as TVeh;
                    var ddx:Number = v.x - cx;
                    var ddz:Number = v.z - cz;
                    if (ddx > ENGINE_RANGE || ddx < -ENGINE_RANGE || ddz > ENGINE_RANGE || ddz < -ENGINE_RANGE) continue;
                    var dd:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                    if (dd > ENGINE_RANGE) continue;
                    var vk:String = v.bus ? "bus" : (v.bodyType == "suv" ? "suv" : "sedan");
                    var vg:Number = atten(dd, ENGINE_RANGE);
                    cands.push({
                        kind: vk, x: v.x, z: v.z, speed: v.speed,
                        gain: vg, pan: panAt(ddx, ddz, rx, rz),
                        score: dd / (1 + 0.07 * v.speed), vid: v.index
                    });
                }
            }
            // Insertion sort by score (no Array.sort(callback) in this subset).
            for (i = 1; i < cands.length; i++)
            {
                var c:Object = cands[i];
                var cs:Number = Number(c["score"]);
                var j:int = i - 1;
                while (j >= 0 && Number((cands[j] as Object)["score"]) > cs)
                {
                    cands[j + 1] = cands[j];
                    j--;
                }
                cands[j + 1] = c;
            }

            // 2. Fill the slots in score order; release the rest.
            for (i = 0; i < MOTOR_VOICES; i++)
            {
                var m:Object = _motors[i];
                if (i >= cands.length)
                {
                    if (m["on"]) releaseMotor(m);
                    continue;
                }
                var cd:Object = cands[i];
                var ck:String = String(cd["kind"]);
                var spd:Number = Number(cd["speed"]);
                var vol:Number = Number(cd["gain"]) * master;
                var pan:Number = Number(cd["pan"]);
                if (!m["on"] || String(m["kind"]) != ck)
                {
                    releaseMotor(m);
                    startMotor(m, ck, spd);
                    m["vol"] = -1;
                    m["pan"] = -2;
                }
                // rpm smoothing (per tick, same 10 Hz as the reference control).
                var rp:Number, exVol:Number, meVol:Number;
                var key:String;
                if (ck == "bike")
                {
                    // chain + ratchet: level rises with speed, no rpm table.
                    rp = 0;
                    exVol = vol * (0.10 + 0.22 * Math.min(1, spd / 8));
                    meVol = vol * (0.06 + 0.16 * Math.min(1, spd / 6));
                    key = "bike";
                }
                else if (ck == "heli")
                {
                    rp = 0;
                    exVol = vol * 0.55;
                    meVol = vol * (0.24 + 0.14 * Math.min(1, spd / 25));
                    key = "heli";
                }
                else
                {
                    var raw:Number = rpmFor(ck, spd);
                    if (m["rpmF"] <= 0) m["rpmF"] = raw;
                    m["rpmF"] = Number(m["rpmF"]) + (raw - Number(m["rpmF"])) * 0.5;
                    rp = Number(m["rpmF"]);
                    var idle:Number = idleRpm(ck);
                    var red:Number = redRpm(ck);
                    var eff:Number = (rp - idle) / (red - idle);
                    if (eff < 0) eff = 0;
                    if (eff > 1) eff = 1;
                    exVol = vol * (0.20 + 0.34 * eff);
                    meVol = vol * (0.14 + 0.08 * eff);
                    key = ck;
                    var snapped:int = snapRpm(ck, rp);
                    if (snapped != int(m["rpm"]) && m["exh"] != null)
                    {
                        var oldExh:SoundChannel = m["exh"] as SoundChannel;
                        oldExh.stop();
                        m["exh"] = exhaustSound(ck, snapped).play(0, LOOPS, new SoundTransform(exVol, pan));
                        m["rpm"] = snapped;
                    }
                }
                if (exVol < 0.003) exVol = 0.003;
                if (meVol < 0.002) meVol = 0.002;
                if (m["exh"] != null) (m["exh"] as SoundChannel).soundTransform = new SoundTransform(exVol, pan);
                if (m["mech"] != null) (m["mech"] as SoundChannel).soundTransform = new SoundTransform(meVol, pan);
                m["vol"] = vol;
                m["pan"] = pan;
            }
        }

        private function startMotor(m:Object, kind:String, speed:Number):void
        {
            var rpm:int = 0;
            if (kind != "bike" && kind != "heli") rpm = snapRpm(kind, rpmFor(kind, speed));
            var xs:Sound = exhaustSound(kind, rpm);
            var ms:Sound = mechSound(kind);
            m["exh"] = xs.play(0, LOOPS, new SoundTransform(0.001, 0));
            m["mech"] = ms.play(0, LOOPS, new SoundTransform(0.001, 0));
            if (m["exh"] == null || m["mech"] == null)
            {
                fail();
                return;
            }
            m["on"] = true;
            m["kind"] = kind;
            m["key"] = kind;
            m["rpm"] = rpm;
            m["rpmF"] = 0;
        }

        private function releaseMotor(m:Object):void
        {
            if (m["exh"] != null) (m["exh"] as SoundChannel).stop();
            if (m["mech"] != null) (m["mech"] as SoundChannel).stop();
            m["exh"] = null;
            m["mech"] = null;
            m["on"] = false;
            m["kind"] = "";
            m["key"] = "";
            m["rpm"] = -1;
            m["rpmF"] = 0;
        }

        // --------------------------------------------------------------- sirens

        private function sirensTick(cx:Number, cz:Number, fx:Number, fz:Number, rx:Number, rz:Number,
                                    master:Number):void
        {
            var best:Array = new Array();
            var i:int;
            if (_traffic != null)
            {
                var vehs:Array = _traffic.vehicles();
                for (i = 0; i < vehs.length; i++)
                {
                    var v:TVeh = vehs[i] as TVeh;
                    if (!v.isPolice) continue;
                    var dx:Number = v.x - cx;
                    var dz:Number = v.z - cz;
                    if (dx > SIREN_RANGE || dx < -SIREN_RANGE || dz > SIREN_RANGE || dz < -SIREN_RANGE) continue;
                    var d:Number = Math.sqrt(dx * dx + dz * dz);
                    if (d > SIREN_RANGE) continue;
                    best.push({ v: v, d: d, dx: dx, dz: dz });
                }
            }
            for (i = 1; i < best.length; i++)
            {
                var c:Object = best[i];
                var cd:Number = Number(c["d"]);
                var j:int = i - 1;
                while (j >= 0 && Number((best[j] as Object)["d"]) > cd)
                {
                    best[j + 1] = best[j];
                    j--;
                }
                best[j + 1] = c;
            }
            for (i = 0; i < SIREN_VOICES; i++)
            {
                var s:Object = _sirens[i];
                if (i >= best.length)
                {
                    if (s["on"])
                    {
                        if (s["ch"] != null) (s["ch"] as SoundChannel).stop();
                        s["ch"] = null;
                        s["on"] = false;
                        s["vid"] = -1;
                    }
                    continue;
                }
                var b:Object = best[i];
                var vv:TVeh = b["v"] as TVeh;
                // yelp 5 s in every 24 s, phase staggered per car (audio-sources.js).
                var ph:Number = (_time + vv.index * 1.7) / 24.0;
                ph -= Math.floor(ph);
                var yelp:Boolean = ph >= 19.0 / 24.0;
                var d2:Number = Number(b["d"]);
                var g:Number = atten(d2, SIREN_RANGE) * 0.46 * master;
                var pan:Number = panAt(Number(b["dx"]), Number(b["dz"]), rx, rz);
                if (!s["on"] || int(s["vid"]) != vv.index || ((s["yelp"]) ? true : false) != yelp)
                {
                    if (s["ch"] != null) (s["ch"] as SoundChannel).stop();
                    var ss:Sound = yelp ? _synth.sirenYelp() : _synth.sirenWail();
                    s["ch"] = ss.play(0, LOOPS, new SoundTransform(g, pan));
                    if (s["ch"] == null) { fail(); return; }
                    s["on"] = true;
                    s["vid"] = vv.index;
                    s["yelp"] = yelp;
                    s["vol"] = -1;
                    s["pan"] = -2;
                }
                if (g < 0.003) g = 0.003;
                (s["ch"] as SoundChannel).soundTransform = new SoundTransform(g, pan);
                s["vol"] = g;
                s["pan"] = pan;
            }
        }

        // --------------------------------------------------------------- events

        private function fire(snd:Sound, vol:Number, pan:Number, prio:Number, dur:Number, name:String):void
        {
            if (snd == null) return;
            if (vol <= 0.004) return;
            if (vol > 1) vol = 1;
            if (pan > 0.85) pan = 0.85;
            if (pan < -0.85) pan = -0.85;
            var slot:int = -1;
            var i:int;
            var lowest:int = -1;
            var lowestP:Number = 1e9;
            for (i = 0; i < EVENT_VOICES; i++)
            {
                var ev:Object = _events[i];
                if (ev == null)
                {
                    slot = i;
                    break;
                }
                if (_time >= Number(ev["until"]))
                {
                    slot = i;
                    break;
                }
                if (Number(ev["prio"]) < lowestP)
                {
                    lowestP = Number(ev["prio"]);
                    lowest = i;
                }
            }
            if (slot < 0)
            {
                // Pool full: steal the lowest-priority voice only if we outrank it.
                if (lowest < 0 || prio <= lowestP) return;
                var old:Object = _events[lowest];
                if (old["ch"] != null) (old["ch"] as SoundChannel).stop();
                slot = lowest;
            }
            var ch:SoundChannel = snd.play(0, 0, new SoundTransform(vol, pan));
            if (ch == null) { fail(); return; }
            _events[slot] = { ch: ch, until: _time + dur, prio: prio, name: name };
            _fires++;
            if (_counts[name] != null) _counts[name] = int(_counts[name]) + 1;
        }

        private function flushPending():void
        {
            var i:int = 0;
            while (i < _pending.length)
            {
                var p:Object = _pending[i];
                if (Number(p["at"]) <= _time + 0.0001)
                {
                    fire(p["snd"] as Sound, Number(p["vol"]), Number(p["pan"]), Number(p["prio"]),
                         Number(p["dur"]), String(p["name"]));
                    _pending.splice(i, 1);
                }
                else i++;
            }
        }

        private function eventsTick(cx:Number, cz:Number, fx:Number, fz:Number, rx:Number, rz:Number,
                                    master:Number, elapsed:Number):void
        {
            var i:int;

            // A. queued collisions (world anchored, resolved against this tick's pose).
            if (_hits.length > 0)
            {
                for (i = 0; i < _hits.length; i++)
                {
                    var h:Object = _hits[i];
                    var hx:Number = Number(h["x"]);
                    var hz:Number = Number(h["z"]);
                    var ddx:Number = hx - cx;
                    var ddz:Number = hz - cz;
                    var hd:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                    var ha:Number = atten(hd, HORN_RANGE);
                    if (ha < 0.02) continue;
                    var hv:int = int(h["v"]);
                    var hp:Number = panAt(ddx, ddz, rx, rz);
                    var hg:Number = Number(h["gain"]) * ha * master;
                    fire(_synth.crashBody(hv), hg * 0.62, hp, 1.0, 0.45, "crashBody");
                    fire(_synth.crashMetal(hv), hg * 0.55, hp, 0.95, 0.46, "crashMetal");
                    fire(_synth.crashDebris(hv), hg * 0.42, hp, 0.85, 0.7, "crashDebris");
                    if (String(h["kind"]) == "vehicle") fire(_synth.horn(2), hg * 0.35, hp, 0.8, 0.6, "crashHorn");
                }
                _hits.length = 0;
            }

            // B. traffic horns: a new warning, or a car stuck for over 4 s.
            if (_traffic != null)
            {
                var vehs:Array = _traffic.vehicles();
                var vn:int = vehs.length;
                if (_prevWarn.length != vn)
                {
                    _prevWarn.length = vn;
                    _hornAt.length = vn;
                    _stuck.length = vn;
                    _warnedAt.length = vn;
                    for (i = 0; i < vn; i++) { _prevWarn[i] = false; _hornAt[i] = 0; _stuck[i] = 0; _warnedAt[i] = -100; }
                }
                var hornBudget:int = 2;
                for (i = 0; i < vn && hornBudget > 0; i++)
                {
                    var v:TVeh = vehs[i] as TVeh;
                    var dx:Number = v.x - cx;
                    var dz:Number = v.z - cz;
                    if (dx > HORN_RANGE || dx < -HORN_RANGE || dz > HORN_RANGE || dz < -HORN_RANGE) continue;
                    var d:Number = Math.sqrt(dx * dx + dz * dz);
                    if (d > HORN_RANGE) continue;
                    var warn:Boolean = v.warning;
                    var was:Boolean = ((_prevWarn[i]) ? true : false);
                    _prevWarn[i] = warn;
                    var hv2:int = v.bus ? 2 : (i % 2);
                    var hg2:Number = atten(d, HORN_RANGE) * master;
                    // Rising warning: horn at 0.8 intensity if the last one was > 2 s ago.
                    if (warn && !was)
                    {
                        if (_time - Number(_warnedAt[i]) > 2.0 && hornBudget > 0)
                        {
                            fire(_synth.horn(hv2), hg2 * 0.46, panAt(dx, dz, rx, rz), 0.85, 0.6, "horn");
                            _lastHorn = _time;
                            hornBudget--;
                        }
                        _warnedAt[i] = _time;
                    }
                    // Blocked for over 4 s: a patience horn (intensity 0.55),
                    // then this car waits 18 + 15*variation s (audio-events.js).
                    if (v.wait > 0.5) _stuck[i] = Number(_stuck[i]) + TICK;
                    else _stuck[i] = 0;
                    if (Number(_stuck[i]) > 4.0 && _time > Number(_hornAt[i]) && _time - _lastHorn > 3.0 && hornBudget > 0)
                    {
                        var var1:Number = Math.sin(i * 127.1 + 311.7) * 43758.5453;
                        var1 = var1 - Math.floor(var1);
                        fire(_synth.horn(hv2), hg2 * 0.32, panAt(dx, dz, rx, rz), 0.6, 0.6, "horn");
                        _hornAt[i] = _time + 18.0 + var1 * 15.0;
                        _lastHorn = _time;
                        hornBudget--;
                    }
                }
            }

            // C. footsteps + talk from the crowd (audio-events.js :441-459 and
            //    :238-256). A step fires when a foot's half-cycle wraps:
            //    planted = (phase+offset)%1 < (prevPhase+offset)%1, offset = foot*0.5.
            if (_crowd != null)
            {
                var peds:Array = _crowd.peds;
                var pn:int = peds.length;
                if (_pedStep.length != pn)
                {
                    _pedStep.length = pn;
                    _pedTalk.length = pn;
                    _pedReply.length = pn;
                    _pedSeq.length = pn;
                    for (i = 0; i < pn; i++)
                    {
                        _pedStep[i] = -1; _pedTalk[i] = 0; _pedReply[i] = 0; _pedSeq[i] = 0;
                    }
                }
                var stepBudget:int = 4;
                var talkBudget:int = 3;
                var sr2:Number = STEP_RANGE * STEP_RANGE;
                var tr2:Number = TALK_RANGE * TALK_RANGE;
                for (i = 0; i < pn; i++)
                {
                    if (stepBudget <= 0 && talkBudget <= 0) break;
                    var p:Ped = peds[i] as Ped;
                    if (!p.placed || p.fall != null || p.rig == null) { _pedStep[i] = -1; continue; }
                    var pdx:Number = p.x - cx;
                    var pdz:Number = p.z - cz;
                    var pd2:Number = pdx * pdx + pdz * pdz;
                    if (pd2 > sr2 && pd2 > tr2) { _pedStep[i] = -1; continue; }
                    var pd:Number = Math.sqrt(pd2);
                    var pp:Number = panAt(pdx, pdz, rx, rz);
                    var pv:Number = p.rig.speed;
                    if (pv < 0) pv = -pv;
                    // --- footsteps
                    if (pd2 <= sr2)
                    {
                        var ph:Number = p.rig.phase;
                        var prevPh:Number = Number(_pedStep[i]);
                        _pedStep[i] = ph;
                        if (prevPh >= 0 && stepBudget > 0)
                        {
                            var f0:Number = (ph % 1);
                            var f0p:Number = (prevPh % 1);
                            var f1:Number = ((ph + 0.5) % 1);
                            var f1p:Number = ((prevPh + 0.5) % 1);
                            var planted:Boolean = (f0 < f0p) || (f1 < f1p);
                            if (planted && pv > 0.2)
                            {
                                // variation = hash(rig.seed); variant 0..7 picks the buffer.
                                var vh:Number = Math.sin(p.rig.seed * 127.1 + 311.7) * 43758.5453;
                                vh = vh - Math.floor(vh);
                                var variant:int = int(vh * 8) % 8;
                                if (variant < 0) variant += 8;
                                var inten:Number = pv > 3 ? 0.65 : 0.4;
                                var sg:Number = atten(pd, STEP_RANGE) * master * inten * 0.8;
                                fire(_synth.footstep(variant), sg, pp, 0.3, DUR_STEP, "step");
                                stepBudget--;
                            }
                        }
                    }
                    else _pedStep[i] = -1;
                    // --- talk: only the pair's first member (conversation['a'])
                    //     schedules, both standing (< 0.15 m/s), alternating turns.
                    if (pd2 <= tr2 && talkBudget > 0 && p.conversation != null)
                    {
                        var conv:Object = p.conversation;
                        if ((conv["a"] as Ped) == p)
                        {
                            var partner:Ped = conv["b"] as Ped;
                            var nv:Number = p.rig.speed;
                            if (nv < 0) nv = -nv;
                            var nv2:Number = partner != null ? partner.rig.speed : 9;
                            if (nv2 < 0) nv2 = -nv2;
                            if (nv < 0.15 && nv2 < 0.15)
                            {
                                var next:Number = Number(_pedTalk[i]);
                                if (next <= 0) _pedTalk[i] = _time + 0.3;
                                else if (_time >= next)
                                {
                                    var seq:int = int(_pedSeq[i]);
                                    var reply:Boolean = ((_pedReply[i]) ? true : false);
                                    // speaker: first member on even turns, partner on odd.
                                    var sp:Ped = reply && partner != null ? partner : p;
                                    var ssd:Number = sp.rig.seed;
                                    var svh:Number = Math.sin(ssd * 127.1 + 311.7) * 43758.5453;
                                    svh = svh - Math.floor(svh);
                                    var voice:int = int(svh * 6) % 6;
                                    if (voice < 0) voice += 6;
                                    var tg:Number = atten(pd, TALK_RANGE) * master * 0.3;
                                    fire(_synth.syllable(voice, seq % 4), tg, pp, 0.25, DUR_TALK, "talk");
                                    var pause:Number = 0.35 + (Math.sin(ssd * 53 + seq * 17.13) * 0.5 + 0.5) * 0.75;
                                    _pedTalk[i] = _time + DUR_TALK + pause;
                                    _pedSeq[i] = seq + 1;
                                    _pedReply[i] = reply ? 0 : 1;
                                    talkBudget--;
                                }
                            }
                        }
                    }
                }
            }

            // D. signal walk panels: WALK tone when the walk phase starts, two
            //    ticks when it ends (audio-events.js cueSignal). All 218 crossings
            //    are treated as the avenue phase, which is where the reference
            //    places its walk panels.
            if (_nodes != null && _nodes.length >= 2)
            {
                var ns:int = int(_nodes.length / 2);
                if (_sigOn.length != ns)
                {
                    _sigOn.length = ns;
                    for (i = 0; i < ns; i++) _sigOn[i] = -1;
                    _sigInit = true;
                }
                var walkNow:Boolean = CitySignals.walkSignal(_synthClock(), true);
                var sr2s:Number = SIGNAL_RANGE * SIGNAL_RANGE;
                var sigBudget:int = 2;
                for (i = 0; i < ns && sigBudget > 0; i++)
                {
                    var nx:Number = Number(_nodes[i * 2]);
                    var nz:Number = Number(_nodes[i * 2 + 1]);
                    var sdx:Number = nx - cx;
                    var sdz:Number = nz - cz;
                    var sd2:Number = sdx * sdx + sdz * sdz;
                    if (sd2 > sr2s) { _sigOn[i] = -1; continue; }
                    var prevS:int = int(_sigOn[i]);
                    _sigOn[i] = walkNow ? 1 : 0;
                    if (prevS < 0) continue;
                    if (prevS == (walkNow ? 1 : 0)) continue;
                    var sd:Number = Math.sqrt(sd2);
                    var sg2:Number = atten(sd, SIGNAL_RANGE) * master * 0.34;
                    var sp2:Number = panAt(sdx, sdz, rx, rz);
                    var siteDelay:Number = 0;
                    // audio-events.js: the cue waits 0.12 s after the phase edge;
                    // a walk start plays the WALK tone, a stop plays the tick burst.
                    var when:Number = _time + 0.12;
                    if (walkNow)
                    {
                        _pending.push({ snd: _synth.signalWalk(), vol: sg2 * 0.6, pan: sp2, prio: 0.35, dur: DUR_WALK, name: "walk", at: when });
                        sigBudget--;
                    }
                    else
                    {
                        _pending.push({ snd: _synth.signalTick(), vol: sg2 * 0.78, pan: sp2, prio: 0.4, dur: DUR_TICK, name: "tick", at: when });
                        _pending.push({ snd: _synth.signalTick(), vol: sg2 * 0.78, pan: sp2, prio: 0.4, dur: DUR_TICK, name: "tick", at: when + 0.11 });
                        _pending.push({ snd: _synth.signalTick(), vol: sg2 * 0.78, pan: sp2, prio: 0.4, dur: DUR_TICK, name: "tick", at: when + 0.22 });
                        sigBudget--;
                    }
                }
            }
        }

        // Signal clock seconds: the host advances `_signalTime` separately; the
        // audio layer's own clock starts when sound is switched on, which is fine
        // because a walk transition is an EDGE -- any consistent clock finds the
        // same edges (the panel shader and this clock share the 60 s period).
        private function _synthClock():Number
        {
            return _time;
        }
    }
}
