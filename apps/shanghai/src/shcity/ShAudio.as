// ShAudio.as -- procedural ship horn & plum-rain ambience via loadPCMFromByteArray.
//
// Uses the native PCM Sound backend (22050 Hz mono float ByteArray, Sound.play(start, loops, transform)).
// On platforms without an audio device/backend (including web where Sound.play returns null) it sets
// available=false and disables itself cleanly -- never throws or pretends sound is playing.

package shcity
{
    import flash.media.Sound;
    import flash.media.SoundChannel;
    import flash.media.SoundTransform;
    import flash.utils.ByteArray;

    public class ShAudio
    {
        public static const RATE:int = 22050;
        public var on:Boolean = false;

        private var _available:Boolean = true;
        private var _horn:Sound = null;
        private var _rain:Sound = null;
        private var _rainCh:SoundChannel = null;
        private var _rainPlaying:Boolean = false;
        private var _plays:int = 0;
        private var _lastHornMs:Number = 0;

        public function get available():Boolean { return _available; }
        public function get stats():String {
            return "ShAudio on=" + on + " available=" + _available + " plays=" + _plays;
        }

        public function setOn(v:Boolean):Boolean
        {
            on = v;
            if (!on) stopRain();
            return on;
        }

        private function buildHorn():Sound
        {
            if (_horn != null) return _horn;
            // Two-blast deep Huangpu ferry horn: long 1.85 s + 0.5 s pause + short 1.0 s
            var dur:Number = 4.2;
            var n:int = int(dur * RATE);
            var pcm:ByteArray = new ByteArray();
            var f0:Number = 82.4, f1:Number = 123.5; // E2 + B2 low brass chord
            var ph1:Number = 0, ph2:Number = 0;
            for (var i:int = 0; i < n; i++) {
                var t:Number = i / RATE;
                var env:Number = 0;
                var g:Number = 1.0;
                if (t >= 0.12 && t < 1.97) {
                    var u:Number = t - 0.12;
                    env = Math.min(1.0, u / 0.22) * Math.min(1.0, (1.85 - u) / 0.38);
                } else if (t >= 2.47 && t < 3.47) {
                    var u2:Number = t - 2.47;
                    env = Math.min(1.0, u2 / 0.14) * Math.min(1.0, (1.0 - u2) / 0.30);
                }
                ph1 += 6.283185307 * f0 / RATE;
                ph2 += 6.283185307 * f1 / RATE;
                // Fundamental + 2nd/3rd harmonics + slight breath flutter
                var s:Number = 0.52 * Math.sin(ph1) + 0.24 * Math.sin(ph2)
                             + 0.16 * Math.sin(ph1 * 2.0) + 0.08 * Math.sin(ph1 * 3.0 + 0.4)
                             + 0.04 * Math.sin(ph2 * 2.0);
                s *= env * (0.96 + 0.04 * Math.sin(t * 41.0));
                pcm.writeFloat(s);
            }
            pcm.position = 0;
            var snd:Sound = new Sound();
            snd.loadPCMFromByteArray(pcm, n, "float", false, RATE);
            _horn = snd;
            return _horn;
        }

        private function buildRain():Sound
        {
            if (_rain != null) return _rain;
            // 3 s seamless-looping soft rain hiss (one-pole lowpassed white noise, loop crossfade baked)
            var n:Number = RATE * 3;
            var raw:Vector.<Number> = new Vector.<Number>(int(n) + 4096, true);
            var seed:uint = 77731;
            var lp:Number = 0, lp2:Number = 0;
            for (var i:int = 0; i < int(n) + 4096; i++) {
                seed = ((seed * 1103515245) + 12345) & 0x7fffffff;
                var w:Number = ((seed & 0xffff) / 32768.0 - 1.0) * 0.32;
                lp += 0.18 * (w - lp);
                lp2 += 0.04 * (w - lp2);
                raw[i] = lp * 0.65 + lp2 * 0.55;
            }
            // Fold tail into head for click-free wrap
            var fade:int = 4096;
            var pcm:ByteArray = new ByteArray();
            for (var j:int = 0; j < n; j++) {
                var v:Number = raw[j];
                if (j < fade) {
                    var k:Number = j / fade;
                    v = raw[j] * k + raw[n + j] * (1 - k);
                }
                pcm.writeFloat(v * 0.55);
            }
            pcm.position = 0;
            var snd:Sound = new Sound();
            snd.loadPCMFromByteArray(pcm, int(n), "float", false, RATE);
            _rain = snd;
            return _rain;
        }

        public function playShipHorn(distanceM:Number):Boolean
        {
            if (!on || !_available) return false;
            var now:Number = new Date().getTime();
            if (now - _lastHornMs < 1200) return false;
            _lastHornMs = now;
            try {
                var vol:Number = Math.max(0.18, Math.min(0.88, 1.15 - distanceM / 1800.0));
                var ch:SoundChannel = buildHorn().play(0, 0, new SoundTransform(vol, 0));
                if (ch == null) { _available = false; on = false; stopRain(); return false; }
                _plays++;
                return true;
            } catch (e:Error) {
                _available = false;
                on = false;
                stopRain();
                return false;
            }
        }

        public function update(rainAmount:Number):void
        {
            if (!on || !_available) {
                stopRain();
                return;
            }
            if (rainAmount > 0.25) {
                if (!_rainPlaying) {
                    try {
                        _rainCh = buildRain().play(0, 2147483647, new SoundTransform(0.42, 0));
                        if (_rainCh == null) { _available = false; on = false; return; }
                        _rainPlaying = true;
                    } catch (e:Error) {
                        _available = false; on = false;
                    }
                }
            } else {
                stopRain();
            }
        }

        private function stopRain():void
        {
            if (_rainCh != null) {
                try { _rainCh.stop(); } catch (e:Error) {}
            }
            _rainCh = null;
            _rainPlaying = false;
        }
    }
}
