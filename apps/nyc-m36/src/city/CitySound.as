// CitySound -- the city's ambience bed, synthesized in code (no asset file).
//
// WHY SYNTHESIZED: the brief for this demo has no audio assets (the reference
// "Slop New York" runs an audio engine; the port had none). flash.media is a real
// API in this toolchain, and Sound.loadPCMFromByteArray is the path a dynamically
// generated sound takes -- so the whole loop is built here at first play:
//
//   * 4.0 s stereo loop, 22050 Hz, 32-bit float PCM (88 200 frames a channel);
//   * brown-noise traffic rumble (two independent noise streams: L/R decorrelated);
//   * airy hiss = white minus low-pass, amplitude under a 0.25 Hz LFO;
//   * four passing-car swells per loop: low-passed noise under a gaussian envelope,
//     the pan sweeping across the carriageway;
//   * a 52 + 78 Hz hum. Both are integer cycles in 4 s, so the hum is periodic over
//     the loop exactly;
//   * the noise layers are made seamless by an OVERLAP cross-fade: the loop is the
//     first N frames of N+X, and the head blends with the tail, so frame N-1 flows
//     into frame 0 the same way any other step does (prototype check: seam step
//     0.037 against a 0.127 max sample-to-sample step, peak 0.71, rms 0.20).
//
// NO AUDIO DEVICE IS NOT AN ERROR: Sound.play() answers null on a machine without
// a sound card (and in a build with no audio backend at all), exactly as AIR does.
// The class records that in `available` and the app logs it once; it never fakes a
// playing channel. Switching the ambience on before the device refuses is a no-op
// for everything else in the scene.
//
// The build layer picks the backend: importing flash.media makes --air-app link
// vendor/audio_glue.c (miniaudio) with ASC_HAVE_AUDIO=1 -- see src/air-app.ts
// detectAudio. A web build has no audio backend yet and says so at build time.
package city
{
    import flash.media.Sound;
    import flash.media.SoundChannel;
    import flash.media.SoundTransform;
    import flash.utils.ByteArray;

    public class CitySound
    {
        public static const RATE:int = 22050;
        public static const SECONDS:Number = 4.0;
        private static const XFADE:int = 4410;       // 0.2 s overlap at the seam
        private static const LOOPS:int = 2147483647; // AIR: repeats after the first pass

        private var _sound:Sound = null;
        private var _channel:SoundChannel = null;
        private var _on:Boolean = false;
        private var _volume:Number = 0.55;
        private var _available:Boolean = true;
        private var _seed:uint = 0x2f6e2b1;

        // Deterministic LCG noise in [-1, 1): no Math.random, so every run and the
        // offline prototype produce the same loop.
        private function noise():Number
        {
            _seed = _seed * 1664525 + 1013904223;
            return _seed / 2147483648.0 - 1.0;
        }

        public function get on():Boolean { return _on; }
        public function get available():Boolean { return _available; }
        public function get volume():Number { return _volume; }

        public function setVolume(v:Number):void
        {
            if (v < 0) v = 0;
            if (v > 1) v = 1;
            _volume = v;
            if (_channel != null) _channel.soundTransform = new SoundTransform(_volume, 0);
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

        private function start():void
        {
            if (_sound == null) build();
            if (_sound == null)
            {
                _available = false;
                _on = false;
                return;
            }
            _channel = _sound.play(0, LOOPS, new SoundTransform(_volume, 0));
            if (_channel == null)
            {
                // No device / no backend: honest "could not play", not a fake channel.
                _available = false;
                _on = false;
            }
        }

        private function stop():void
        {
            if (_channel != null)
            {
                _channel.stop();
                _channel = null;
            }
        }

        // Build the loop once, on first play. Written in one pass over N+X frames
        // and cross-faded at the head, so the ByteArray holds the final N frames.
        private function build():void
        {
            var n:int = Math.round(RATE * SECONDS);
            var total:int = n + XFADE;
            var l:Vector.<Number> = new Vector.<Number>(total, false);
            var r:Vector.<Number> = new Vector.<Number>(total, false);

            // Swell centres (seconds) and the layers' filter states.
            var t0:Array = [0.35, 1.55, 2.6, 3.35];
            var bL:Number = 0, bR:Number = 0;
            var aL:Number = 0, aR:Number = 0;
            var pL:Number = 0, pR:Number = 0;

            for (var i:int = 0; i < total; i++)
            {
                var t:Number = i / RATE;
                // 1. brown-noise traffic rumble
                bL = bL * 0.9985 + noise() * 0.022;
                bR = bR * 0.9985 + noise() * 0.022;
                // 2. airy hiss (white minus its low-pass), slow LFO
                var wL:Number = noise();
                var wR:Number = noise();
                aL = aL * 0.86 + wL * 0.14;
                aR = aR * 0.86 + wR * 0.14;
                var lfo:Number = 0.6 + 0.4 * Math.sin(2 * Math.PI * 0.25 * t + 0.7);
                // 3. passing-car swell
                pL = pL * 0.93 + wL * 0.07;
                pR = pR * 0.93 + wR * 0.07;
                var e:Number = 0;
                var pan:Number = 0;
                for (var k:int = 0; k < t0.length; k++)
                {
                    var d:Number = (t - t0[k]) / 0.3;
                    var g:Number = Math.exp(-d * d);
                    if (g > e)
                    {
                        e = g;
                        pan = (t - t0[k]) / 0.45;
                    }
                }
                if (pan > 0.85) pan = 0.85;
                if (pan < -0.85) pan = -0.85;
                var gl:Number = 1 - 0.5 * (pan + 1) * 0.7;
                var gr:Number = 1 - 0.5 * (1 - pan) * 0.7;
                // 4. low hum: 52 Hz and 78 Hz, integer cycles in 4 s
                var hum:Number = 0.5 * Math.sin(2 * Math.PI * 52 * t)
                               + 0.25 * Math.sin(2 * Math.PI * 78 * t);

                l[i] = bL * 0.7 + (wL - aL) * 0.05 * lfo + pL * 0.5 * e * gl + hum * 0.018;
                r[i] = bR * 0.7 + (wR - aR) * 0.05 * lfo + pR * 0.5 * e * gr + hum * 0.018;
            }

            // Overlap cross-fade: the head blends out of the tail so frame n-1
            // connects to frame 0 like any other sample step.
            var pcm:ByteArray = new ByteArray();
            pcm.length = n * 2 * 4;
            pcm.position = 0;
            for (var j:int = 0; j < n; j++)
            {
                var vL:Number = l[j];
                var vR:Number = r[j];
                if (j < XFADE)
                {
                    var a:Number = j / XFADE;
                    vL = l[j] * a + l[n + j] * (1 - a);
                    vR = r[j] * a + r[n + j] * (1 - a);
                }
                pcm.writeFloat(vL);
                pcm.writeFloat(vR);
            }

            // loadPCMFromByteArray reads from the CURRENT position (the same contract
            // examples/audio.as follows after writing its tone), so rewind first --
            // the write loop above left the cursor at the end of the data.
            pcm.position = 0;
            _sound = new Sound();
            _sound.loadPCMFromByteArray(pcm, n, "float", true, RATE);
        }
    }
}
