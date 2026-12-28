// AudioSynth -- the city's sound-recipe library: every effect is PCM synthesized in
// code. No audio asset file, no sample playback, no audio device touched here.
//
// WHAT THIS IS: a self-contained port of the vintage reference audio engine's
// synthesis recipes (slop-newyork js/audio-synthesis.js + js/audio-events.js, which
// drove a live Web Audio graph) into fixed 22050 Hz float PCM buffers handed to
// flash.media.Sound via loadPCMFromByteArray. This engine has no playbackRate, no
// BiquadFilterNode chain and no control-rate automation, so everything the reference
// did at runtime is BAKED here:
//
//   * combustion banks (exhaust, mechanical) -- twenty four-stroke cycles at the
//     requested rpm, one loop per rpm, instead of one loop re-pitched by a voice;
//   * rotor / turbine / ratchet / chain -- the reference's loop buffers, unchanged;
//   * noise -- white noise, two 7000 Hz low-pass passes, pre-warmed so the loop wraps;
//   * siren -- the reference's wail/yelp graph baked as a 5 s (wail) or 1 s (yelp)
//     seamless loop, because a fixed buffer cannot be pitch-swept by a control signal;
//   * wind -- the reference's per-channel air/rumble chain times its Catmull-Rom
//     gust control signal, L/R decorrelated, as an 8 s stereo loop;
//   * one-shot events (footstep, syllable, horn, crash body/metal/debris, walk
//     signal) -- the reference's makeBuffer recipe: DC removal, 2 ms / 12 ms endpoint
//     fades, then a PEAK normalisation (event buffers are peak targets, loop banks
//     are RMS targets with a peak ceiling -- that split is the reference's).
//
// EVERY CONSTANT IS THE REFERENCE'S. Per-sample one-pole coefficients the reference
// writes as `1 - exp(-2*pi*f/rate)` are evaluated here at RATE = 22050, which is
// exactly what the reference computes at its own sample rate: they are NOT retuned.
// The three biquads the reference's wind and siren graphs carried are real RBJ
// biquads at the same cutoff / Q / gain (see biquadCoefs).
//
// Each public method lazily builds ONE Sound and caches it; the constructor creates
// nothing, so an unused recipe costs neither memory nor synthesis time. Sounds come
// back already normalised: the caller only plays them (Sound.play), and volume/pan
// are the caller's SoundTransform business.
//
// Determinism: every generator re-seeds its own LCG, so the same call always yields
// the same PCM -- there is no Math.random anywhere in this file.
package city
{
    import flash.media.Sound;
    import flash.utils.ByteArray;

    public class AudioSynth
    {
        public static const RATE:int = 22050;

        // Engine-speed tables the caller picks a target rpm from (see exhaust()).
        public static const PETROL_RPMS:Array = [780, 1000, 1250, 1500, 1800, 2200, 2600, 3000, 3600, 4200, 5000, 5800, 6600];
        public static const SUV_RPMS:Array = [710, 1000, 1300, 1600, 1900, 2300, 2700, 3200, 3800, 4400, 5200, 6000];
        public static const BUS_RPMS:Array = [620, 850, 1100, 1400, 1700, 2000, 2400, 2700, 2900];

        // The three combustionBuffers() instances of audio-synthesis.js.
        private static const SEDAN_SEED:uint = 0x73656461;
        private static const SUV_SEED:uint = 0x73757631;
        private static const BUS_SEED:uint = 0x64696573;

        // Speaker table of audio-events.js createEventResources: fundamental (Hz),
        // formant scale, breathiness.
        private static const SPK_PITCH:Array = [99, 119, 143, 166, 191, 216];
        private static const SPK_FORMANT:Array = [0.88, 0.94, 1.00, 1.04, 1.10, 1.14];
        private static const SPK_BREATH:Array = [0.06, 0.10, 0.08, 0.12, 0.09, 0.13];

        // vowel formant triples F1/F2/F3 (speechFragment)
        private static const VOWELS:Array = [
            600, 1170, 2380, 470, 1740, 2460, 340, 2010, 2650,
            470, 890, 2300, 420, 1450, 2350
        ];

        private static const TAU:Number = Math.PI * 2;

        private static const FILT_LOWPASS:int = 0;
        private static const FILT_HIGHPASS:int = 1;
        private static const FILT_PEAKING:int = 2;

        // Per-category caches: a Sound is synthesized on first request and then reused.
        private var _exhaust:Object = {};
        private var _mech:Object = {};
        private var _steps:Object = {};
        private var _syllables:Object = {};
        private var _horns:Object = {};
        private var _crashBody:Object = {};
        private var _crashMetal:Object = {};
        private var _crashDebris:Object = {};
        private var _winds:Object = {};
        private var _noiseLoop:Sound = null;
        private var _rotor:Sound = null;
        private var _turbine:Sound = null;
        private var _ratchet:Sound = null;
        private var _chain:Sound = null;
        private var _sirenWail:Sound = null;
        private var _sirenYelp:Sound = null;
        private var _signalTick:Sound = null;
        private var _signalWalk:Sound = null;

        // Two LCG streams; every generator re-seeds the ones it uses (seedSeq / seedSrc).
        private var _s1:uint = 0;
        private var _s2:uint = 0;

        // Clatter sink that synthCombustion() fills while baking the mechanical bank.
        private var _clatter:Vector.<Number> = null;

        // Bookkeeping for stats(): buffers built, and the per-channel frames in them.
        private var _built:int = 0;
        private var _samples:int = 0;

        public function AudioSynth()
        {
            // Deliberately builds nothing: each Sound is synthesized on first use and
            // cached, so an unused recipe costs no memory and no synthesis time.
        }

        public function stats():String
        {
            return "AudioSynth buffers=" + _built + " samples=" + _samples;
        }

        // --------------------------------------------------------------- engine banks

        // One exhaust loop per snapped rpm: twenty engine cycles, `cycles*cylinders`
        // firing pulses, RMS-normalised to 0.30 (the reference exhaust bank).
        public function exhaust(kind:String, rpm:int):Sound
        {
            var k:String = bankKind(kind);
            var snapped:int = snapRpm(k, rpm);
            var key:String = k + "|" + snapped;
            var cached:Sound = _exhaust[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = monoToSound(synthCombustion(k, snapped, false));
            _exhaust[key] = made;
            return made;
        }

        // The reference's 1200-rpm `mechanical` buffer: the same firing schedule read
        // through the clatter/valve path, RMS 0.22 diesel / 0.18 petrol, ceiling 0.85.
        public function mechanical(kind:String):Sound
        {
            var k:String = bankKind(kind);
            var cached:Sound = _mech[k] as Sound;
            if (cached != null) return cached;
            synthCombustion(k, 1200, true);      // fills _clatter
            var data:Vector.<Number> = _clatter;
            _clatter = null;
            var made:Sound = monoToSound(data);
            _mech[k] = made;
            return made;
        }

        // ------------------------------------------------------------------ loop beds

        // Two seconds of white noise through two 7000 Hz one-pole low-pass passes,
        // RMS 0.30 / ceiling 0.95.
        public function noiseLoop():Sound
        {
            if (_noiseLoop != null) return _noiseLoop;
            var n:int = Math.round(RATE * 2);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            seedSeq(0x6e796361);
            var i:int;
            for (i = 0; i < n; i++) data[i] = rnd() * 2 - 1;
            // Warm each filter with one complete cycle before writing: its state then
            // wraps with the buffer, so the loop boundary is an ordinary noise sample
            // transition rather than a restart of the filter (audio-synthesis.js).
            var coefficient:Number = Math.exp(-TAU * 7000 / RATE);
            var k:Number = 1 - coefficient;
            for (var pass:int = 0; pass < 2; pass++)
            {
                var previous:Number = 0;
                for (i = 0; i < n; i++) previous += (data[i] - previous) * k;
                for (i = 0; i < n; i++)
                {
                    previous += (data[i] - previous) * k;
                    data[i] = previous;
                }
            }
            normalizeLoop(data, 0.30, 0.95);
            _noiseLoop = monoToSound(data);
            return _noiseLoop;
        }

        // Helicopter rotor: 16 revolutions at 5.2 rev/s, 4 blades, RMS 0.29. The
        // reference also bakes a rotor-envelope loop for the helicopter voice's wash
        // modulation; this engine has no helicopter voice, so only the pressure loop
        // is built (it consumes no random numbers, so the recipe is untouched).
        public function rotor():Sound
        {
            if (_rotor != null) return _rotor;
            var revolutions:int = 16;
            var blades:int = 4;
            var perSecond:Number = 5.2;
            var n:int = Math.round(RATE * revolutions / perSecond);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            seedSeq(0x726f746f);
            var strengths:Array = [1, 0.73, 0.96, 0.76];
            var interval:Number = n / (revolutions * blades);
            var events:int = revolutions * blades;
            for (var blade:int = 0; blade < events; blade++)
            {
                var index:int = Math.round((blade + (rnd() - 0.5) * 0.012) * interval);
                index = (index + n) % n;
                var s0:Number = strengths[blade % blades];
                var strength:Number = s0 * (0.94 + rnd() * 0.12);
                var turbulence:Number = 0;
                for (var i:int = 0; i < RATE * 0.085; i++)
                {
                    var t:Number = i / RATE;
                    turbulence += (rnd() * 2 - 1 - turbulence) * 0.24;
                    var attack:Number = 1 - Math.exp(-t / 0.0003);
                    var pressure:Number = (1 - t / 0.0032) * Math.exp(-t / 0.0032);
                    var body:Number = Math.sin(t * TAU * 52) * Math.exp(-t / 0.021) * 0.32;
                    var slapTime:Number = t - 0.005;
                    var slap:Number = 0;
                    if (slapTime > 0) slap = (1 - slapTime / 0.0008) * Math.exp(-slapTime / 0.0008) * 0.24;
                    var wash:Number = attack * Math.exp(-t / 0.016);
                    data[index] += strength * (pressure * attack + body + slap + turbulence * wash * 0.42);
                    index++;
                    if (index == n) index = 0;
                }
            }
            normalizeLoop(data, 0.29, 0.9);
            _rotor = monoToSound(data);
            return _rotor;
        }

        // Two seconds of turbine: two close tones (1580 / 1593 Hz) beating under a
        // 23 Hz flutter, plus a 3160 Hz partial, a 790 Hz gearbox tone and a breath of
        // high-passed noise. RMS 0.22 / ceiling 0.8.
        public function turbine():Sound
        {
            if (_turbine != null) return _turbine;
            var n:int = Math.round(RATE * 2);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            seedSeq(0x74757262);
            var lowNoise:Number = 0;
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var white:Number = rnd() * 2 - 1;
                lowNoise += (white - lowNoise) * 0.18;
                // Integer cycles and periodic phase modulation wrap continuously; the
                // reference bakes this once instead of stacking oscillators per voice.
                var flutter:Number = Math.sin(TAU * 23 * t) * 0.12;
                data[i] = Math.sin(TAU * 1580 * t + flutter) * 0.30
                    + Math.sin(TAU * 1593 * t - flutter) * 0.24
                    + Math.sin(TAU * 3160 * t + flutter * 2) * 0.12
                    + Math.sin(TAU * 790 * t) * 0.08 + (white - lowNoise) * 0.25;
            }
            normalizeLoop(data, 0.22, 0.8);
            _turbine = monoToSound(data);
            return _turbine;
        }

        // Bicycle freewheel ratchet: 120 teeth in two seconds (sixty pawl contacts per
        // second at rate 1), RMS 0.15 / ceiling 0.85.
        public function ratchet():Sound
        {
            if (_ratchet != null) return _ratchet;
            var n:int = Math.round(RATE * 2);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            seedSeq(0x7061776c);
            var teeth:int = 120;
            for (var tooth:int = 0; tooth < teeth; tooth++)
            {
                var index:int = Math.round((tooth + (rnd() - 0.5) * 0.18) / teeth * n);
                index = (index + n) % n;
                var strength:Number = 0.65 + rnd() * 0.35;
                var decay:Number = 0.00035 + rnd() * 0.0002;
                var previous:Number = 0;
                for (var i:int = 0; i < RATE * 0.0024; i++)
                {
                    var t:Number = i / RATE;
                    var noise:Number = rnd() * 2 - 1;
                    // Each pawl makes a dry, slightly different impact rather than a
                    // repeating pressure pulse.
                    var click:Number = noise - previous * 0.8;
                    previous = noise;
                    data[index] += click * strength * (1 - Math.exp(-t / 0.00004)) * Math.exp(-t / decay);
                    index++;
                    if (index == n) index = 0;
                }
            }
            normalizeLoop(data, 0.15, 0.85);
            _ratchet = monoToSound(data);
            return _ratchet;
        }

        // Chain: one crank revolution at 60 rpm (22050 samples), 48 alternating links
        // with two unequal power strokes, RMS 0.16 / ceiling 0.8.
        public function chain():Sound
        {
            if (_chain != null) return _chain;
            var n:int = RATE;
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            seedSeq(0x63686169);
            var teeth:int = 48;
            for (var tooth:int = 0; tooth < teeth; tooth++)
            {
                var phase:Number = tooth / teeth * Math.PI * 2;
                var effort:Number = 0.72 - Math.cos(phase * 2) * 0.18 + Math.sin(phase) * 0.06;
                var link:Number = (tooth % 2) != 0 ? 0.88 : 1;
                var strength:Number = effort * link * (0.92 + rnd() * 0.16);
                var index:int = Math.round((tooth + (rnd() - 0.5) * 0.1) / teeth * n);
                index = (index + n) % n;
                var previous:Number = 0;
                for (var i:int = 0; i < RATE * 0.003; i++)
                {
                    var t:Number = i / RATE;
                    var noise:Number = rnd() * 2 - 1;
                    var friction:Number = noise - previous * 0.65;
                    previous = noise;
                    data[index] += friction * strength * (1 - Math.exp(-t / 0.00006)) * Math.exp(-t / 0.00045);
                    index++;
                    if (index == n) index = 0;
                }
            }
            normalizeLoop(data, 0.16, 0.8);
            _chain = monoToSound(data);
            return _chain;
        }

        // ---------------------------------------------------------------- siren voice

        // Wail: the reference's siren graph baked as one 5.0 s seamless loop with the
        // sweep control wave at 0.2 Hz (exactly one cycle in 5 s), RMS 0.09.
        public function sirenWail():Sound
        {
            if (_sirenWail != null) return _sirenWail;
            _sirenWail = buildSiren(5.0, 0.2);
            return _sirenWail;
        }

        // Yelp: the same voice with the sweep at 3 Hz, one second (three sweeps).
        public function sirenYelp():Sound
        {
            if (_sirenYelp != null) return _sirenYelp;
            _sirenYelp = buildSiren(1.0, 3.0);
            return _sirenYelp;
        }

        // ------------------------------------------------------------- one-shot events

        // 0.23 s footstep, peak 0.55. Variants 0..7 use seeds 1..8.
        public function footstep(variant:int):Sound
        {
            var v:int = clampInt(variant, 0, 7);
            var key:String = "" + v;
            var cached:Sound = _steps[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthFootstep(v + 1);
            _steps[key] = made;
            return made;
        }

        // A spoken babble syllable: voice 0..5 (the speaker table), variant 0..3,
        // seed voice*4 + variant + 20, duration 0.57..0.85 s, peak 0.5.
        public function syllable(voice:int, variant:int):Sound
        {
            var vo:int = clampInt(voice, 0, 5);
            var va:int = clampInt(variant, 0, 3);
            var key:String = vo + "|" + va;
            var cached:Sound = _syllables[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthSyllable(vo, va);
            _syllables[key] = made;
            return made;
        }

        // Car horn: durations [0.22, 0.37, 0.55] s, seeds 17..19, peak 0.7.
        public function horn(variant:int):Sound
        {
            var v:int = clampInt(variant, 0, 2);
            var key:String = "" + v;
            var cached:Sound = _horns[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthHorn(v);
            _horns[key] = made;
            return made;
        }

        // Crash body: seeds 301..303, 0.42 s, peak 0.7.
        public function crashBody(variant:int):Sound
        {
            var v:int = clampInt(variant, 0, 2);
            var key:String = "" + v;
            var cached:Sound = _crashBody[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthCrashBody(v);
            _crashBody[key] = made;
            return made;
        }

        // Crash metal: seeds 401..403, 0.43 s, peak 0.65.
        public function crashMetal(variant:int):Sound
        {
            var v:int = clampInt(variant, 0, 2);
            var key:String = "" + v;
            var cached:Sound = _crashMetal[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthCrashMetal(v);
            _crashMetal[key] = made;
            return made;
        }

        // Crash debris: seeds 501..503, 0.67 s, peak 0.55.
        public function crashDebris(variant:int):Sound
        {
            var v:int = clampInt(variant, 0, 2);
            var key:String = "" + v;
            var cached:Sound = _crashDebris[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = synthCrashDebris(v);
            _crashDebris[key] = made;
            return made;
        }

        // Pedestrian signal: one 0.09 s tick for DON'T WALK, peak 0.45.
        public function signalTick():Sound
        {
            if (_signalTick != null) return _signalTick;
            _signalTick = synthSignal(false);
            return _signalTick;
        }

        // Pedestrian signal: four 0.125 s ticks in 0.5 s for WALK, peak 0.45.
        public function signalWalk():Sound
        {
            if (_signalWalk != null) return _signalWalk;
            _signalWalk = synthSignal(true);
            return _signalWalk;
        }

        // ---------------------------------------------------------------- wind ambience

        // Stereo 8 s seamless wind loop (see buildWind for the graph and the seam).
        public function wind(seed:int):Sound
        {
            var key:String = "" + seed;
            var cached:Sound = _winds[key] as Sound;
            if (cached != null) return cached;
            var made:Sound = buildWind(seed);
            _winds[key] = made;
            return made;
        }

        // ------------------------------------------------------------- noise / helpers

        // Deterministic LCG, ported without Math.imul. audio-events.js mixes its seeds
        // through Math.imul(state, 2654435761) etc.; that product overflows the exact
        // double range (2^53), and this compiler's uint arithmetic is double arithmetic
        // that only wraps on store, so imul32() multiplies in 16-bit halves (every
        // intermediate stays exact) and lets the uint store apply the mod-2^32 wrap
        // that the reference's `>>> 0` applies.
        private static function imul32(a:uint, b:uint):uint
        {
            var aLo:uint = a & 0xFFFF;
            var aHi:uint = a >>> 16;
            var bLo:uint = b & 0xFFFF;
            var bHi:uint = b >>> 16;
            var lo:Number = aLo * bLo;                        // < 2^32, exact
            var mid:Number = aLo * bHi + aHi * bLo;           // < 2^33, exact
            var total:Number = lo + (mid % 65536) * 65536.0;  // low 32 bits, < 2^33
            return total;                                     // uint store = mod 2^32
        }

        // randomSource(seed) from audio-events.js: scramble the seed, then run the LCG.
        private static function hashSeed(seed:uint):uint
        {
            var st:uint = imul32(seed, 0x9E3779B1);
            st = imul32(st ^ (st >>> 16), 0x7FEB352D);
            st = imul32(st ^ (st >>> 15), 0x846CA68B);
            return (st ^ (st >>> 16)) >>> 0;
        }

        // randomSequence(seed) (audio-synthesis.js): the raw seed IS the LCG state.
        private function seedSeq(seed:uint):void
        {
            _s1 = seed >>> 0;
        }

        private function seedSeq2(seed:uint):void
        {
            _s2 = seed >>> 0;
        }

        // randomSource(seed) (audio-events.js): the seed is scrambled first.
        private function seedSrc(seed:uint):void
        {
            _s1 = hashSeed(seed);
        }

        // One LCG step: state / 4294967296 in [0, 1). The product stays below 2^53, so
        // the double arithmetic the compiler emits is exact and `>>> 0` reproduces
        // the reference's Math.imul-based step bit for bit.
        private function rnd():Number
        {
            _s1 = (_s1 * 1664525 + 1013904223) >>> 0;
            return _s1 / 4294967296.0;
        }

        private function rnd2():Number
        {
            _s2 = (_s2 * 1664525 + 1013904223) >>> 0;
            return _s2 / 4294967296.0;
        }

        private static function clampInt(v:int, lo:int, hi:int):int
        {
            if (v < lo) return lo;
            if (v > hi) return hi;
            return v;
        }

        // smoothstep(clamp(v)) from audio-events.js.
        private static function smoothstep(v:Number):Number
        {
            var x:Number = v;
            if (x < 0) x = 0;
            if (x > 1) x = 1;
            return x * x * (3 - 2 * x);
        }

        // Math.tanh is not in this compiler's Math subset; the closed form is the same
        // function, clamped so exp() cannot overflow.
        private static function tanhOf(x:Number):Number
        {
            if (x > 20) return 1;
            if (x < -20) return -1;
            var e2:Number = Math.exp(2 * x);
            return (e2 - 1) / (e2 + 1);
        }

        // normalizeLoop(buffer, rms, ceiling) from audio-synthesis.js: remove the DC
        // mean, then scale by whichever is tighter -- the peak ceiling or the RMS
        // target. Loop beds use this; one-shot events use finishBuffer() instead.
        private static function normalizeLoop(data:Vector.<Number>, rms:Number, ceiling:Number):void
        {
            var n:int = data.length;
            var i:int;
            var mean:Number = 0;
            for (i = 0; i < n; i++) mean += data[i];
            mean /= n;
            var energy:Number = 0;
            var peak:Number = 0;
            for (i = 0; i < n; i++)
            {
                var v:Number = data[i] - mean;
                data[i] = v;
                energy += v * v;
                var a:Number = v < 0 ? -v : v;
                if (a > peak) peak = a;
            }
            var pk:Number = peak > 0.0001 ? peak : 0.0001;
            var r:Number = Math.sqrt(energy / n);
            var rn:Number = r > 0.0001 ? r : 0.0001;
            var byPeak:Number = ceiling / pk;
            var byRms:Number = rms / rn;
            var scale:Number = byPeak < byRms ? byPeak : byRms;
            for (i = 0; i < n; i++) data[i] = data[i] * scale;
        }

        // makeBuffer()'s tail from audio-events.js: subtract the mean, apply the
        // 2 ms head / 12 ms tail endpoint fades (a short fade removes clicks even when
        // a pitched component ends between zero crossings), then peak-normalise.
        private static function finishBuffer(data:Vector.<Number>, peak:Number):void
        {
            var n:int = data.length;
            var i:int;
            var mean:Number = 0;
            for (i = 0; i < n; i++) mean += data[i];
            mean /= n;
            var maximum:Number = 0;
            var fadeInLen:Number = RATE * 0.002;
            var fadeOutLen:Number = RATE * 0.012;
            for (i = 0; i < n; i++)
            {
                var head:Number = i / fadeInLen;
                var tail:Number = (n - 1 - i) / fadeOutLen;
                var fade:Number = 1;
                if (head < fade) fade = head;
                if (tail < fade) fade = tail;
                var v:Number = (data[i] - mean) * fade;
                data[i] = v;
                var a:Number = v < 0 ? -v : v;
                if (a > maximum) maximum = a;
            }
            var scale:Number = maximum > 0 ? peak / maximum : 0;
            for (i = 0; i < n; i++) data[i] = data[i] * scale;
        }

        // --------------------------------------------------------------- biquad stages

        // Web Audio's BiquadFilterNode coefficients (the RBJ cookbook, which is what
        // the spec's formulas are): normalised so a0 = 1. type is FILT_*; gainDb is
        // only read for FILT_PEAKING. The reference's cutoffs are used verbatim at
        // RATE = 22050 -- they are filter frequencies, not sample-rate-dependent
        // coefficients, so nothing needs re-evaluating.
        private static function biquadCoefs(out:Vector.<Number>, type:int, freq:Number, q:Number, gainDb:Number):void
        {
            var w0:Number = TAU * freq / RATE;
            var cw:Number = Math.cos(w0);
            var sw:Number = Math.sin(w0);
            var alphaQ:Number = sw / (2 * q);
            var b0:Number = 1;
            var b1:Number = 0;
            var b2:Number = 0;
            var a0:Number = 1;
            var a1:Number = 0;
            var a2:Number = 0;
            if (type == FILT_LOWPASS)
            {
                b0 = (1 - cw) / 2;
                b1 = 1 - cw;
                b2 = (1 - cw) / 2;
                a0 = 1 + alphaQ;
                a1 = -2 * cw;
                a2 = 1 - alphaQ;
            }
            else if (type == FILT_HIGHPASS)
            {
                b0 = (1 + cw) / 2;
                b1 = -(1 + cw);
                b2 = (1 + cw) / 2;
                a0 = 1 + alphaQ;
                a1 = -2 * cw;
                a2 = 1 - alphaQ;
            }
            else
            {
                var amp:Number = Math.pow(10, gainDb / 40);
                b0 = 1 + alphaQ * amp;
                b1 = -2 * cw;
                b2 = 1 - alphaQ * amp;
                a0 = 1 + alphaQ / amp;
                a1 = -2 * cw;
                a2 = 1 - alphaQ / amp;
            }
            out[0] = b0 / a0;
            out[1] = b1 / a0;
            out[2] = b2 / a0;
            out[3] = a1 / a0;
            out[4] = a2 / a0;
        }

        // One Direct Form I biquad sample. c = biquadCoefs() output, st = [x1,x2,y1,y2].
        private static function biquadStep(c:Vector.<Number>, st:Vector.<Number>, x:Number):Number
        {
            var y:Number = c[0] * x + c[1] * st[0] + c[2] * st[1] - c[3] * st[2] - c[4] * st[3];
            st[1] = st[0];
            st[0] = x;
            st[3] = st[2];
            st[2] = y;
            return y;
        }

        // ------------------------------------------------------------- sound emission

        // Hand a finished mono buffer to flash.media.Sound. loadPCMFromByteArray reads
        // from the ByteArray's CURRENT position (the contract CitySound follows after
        // writing its tone), so the cursor is rewound first.
        private function monoToSound(data:Vector.<Number>):Sound
        {
            var n:int = data.length;
            var pcm:ByteArray = new ByteArray();
            pcm.length = n * 4;
            pcm.position = 0;
            for (var i:int = 0; i < n; i++) pcm.writeFloat(data[i]);
            pcm.position = 0;
            var s:Sound = new Sound();
            s.loadPCMFromByteArray(pcm, n, "float", false, RATE);
            _built++;
            _samples += n;
            return s;
        }

        // ------------------------------------------------------------------- combustion

        // The bank's name is also its identity: anything unknown falls back to "sedan",
        // matching the reference's three combustionBuffers() instances.
        private static function bankKind(kind:String):String
        {
            if (kind == "suv") return "suv";
            if (kind == "bus") return "bus";
            return "sedan";
        }

        private static function cylindersOf(kind:String):int
        {
            return kind == "sedan" ? 4 : 6;
        }

        private static function dieselOf(kind:String):Boolean
        {
            return kind == "bus";
        }

        private static function bankSeed(kind:String):uint
        {
            if (kind == "suv") return SUV_SEED;
            if (kind == "bus") return BUS_SEED;
            return SEDAN_SEED;
        }

        // Nearest table entry: the caller asks for an rpm, the bank only exists at the
        // table's rpms (PETROL_RPMS for sedan, SUV_RPMS for suv, BUS_RPMS for bus).
        private static function snapRpm(kind:String, rpm:int):int
        {
            var table:Array = PETROL_RPMS;
            if (kind == "suv") table = SUV_RPMS;
            else if (kind == "bus") table = BUS_RPMS;
            var best:int = int(table[0]);
            var bestD:Number = -1;
            for (var i:int = 0; i < table.length; i++)
            {
                var v:int = int(table[i]);
                var d:Number = v - rpm;
                if (d < 0) d = -d;
                if (bestD < 0 || d < bestD)
                {
                    bestD = d;
                    best = v;
                }
            }
            return best;
        }

        // combustionBuffers() + exhaustBuffer() from audio-synthesis.js, one bank at a
        // time. `withClatter` runs the mechanical side: the pressure pulses still go
        // into the returned exhaust loop (the reference writes them to the exhaust
        // buffer as a side effect of the same loop), and the clatter/valve terms fill
        // _clatter, which is always the 1200-rpm buffer length.
        private function synthCombustion(kind:String, rpm:int, withClatter:Boolean):Vector.<Number>
        {
            var cylinders:int = cylindersOf(kind);
            var diesel:Boolean = dieselOf(kind);
            var seed:uint = bankSeed(kind);
            var cycles:int = 20;               // twenty complete four-stroke cycles
            var referenceRPM:int = 1200;
            var lengthN:int = Math.round(cycles * 120 / rpm * RATE);
            var data:Vector.<Number> = new Vector.<Number>(lengthN, false);
            _clatter = null;
            if (withClatter)
            {
                _clatter = new Vector.<Number>(Math.round(cycles * 120 / referenceRPM * RATE), false);
            }

            // Cylinder balance is drawn once per bank, in the reference's order:
            // strengths, then firing delays, then the shared resonance.
            seedSeq(seed);
            var cylinderStrength:Vector.<Number> = new Vector.<Number>(cylinders, false);
            var cylinderDelay:Vector.<Number> = new Vector.<Number>(cylinders, false);
            var c:int;
            for (c = 0; c < cylinders; c++) cylinderStrength[c] = 0.83 + rnd() * 0.34;
            for (c = 0; c < cylinders; c++) cylinderDelay[c] = (rnd() - 0.5) * 0.035;
            var baseRes:Number = diesel ? 93 : (cylinders == 6 ? 118 : 145);
            var resonance:Number = baseRes * (0.97 + rnd() * 0.06);
            var duration:int = Math.round(RATE * (diesel ? 0.062 : 0.048));

            // Separate timing from sample noise so both RPM banks share the same firing
            // phases and cylinder balance (audio-synthesis.js exhaustBuffer).
            seedSeq(seed);
            seedSeq2((seed ^ 0x65786861) >>> 0);
            var interval:Number = lengthN / (cycles * cylinders);
            var firings:int = cycles * cylinders;
            for (var firing:int = 0; firing < firings; firing++)
            {
                var cylinder:int = firing % cylinders;
                // Keep the exhaust's resonance and decay in seconds as the firing
                // frequency rises: pitching one idle loop across the rev range would
                // shrink every pulse into a thin, high-pitched buzz.
                var index:int = Math.round((firing + cylinderDelay[cylinder] + (rnd() - 0.5) * 0.012) * interval);
                index = (index + lengthN) % lengthN;
                var strength:Number = cylinderStrength[cylinder] * (0.92 + rnd() * 0.16);
                var decay:Number = (diesel ? 0.019 : 0.012) * (0.95 + rnd() * 0.1);
                var lowNoise:Number = 0;
                for (var i:int = 0; i < duration; i++)
                {
                    var t:Number = i / RATE;
                    var white:Number = rnd2() * 2 - 1;
                    lowNoise += (white - lowNoise) * 0.16;
                    var attack:Number = 1 - Math.exp(-t / 0.00065);
                    var tail:Number = Math.exp(-t / decay);
                    var release:Number = Math.exp(-t / 0.0022) - 0.36 * Math.exp(-t / 0.009);
                    var body:Number = Math.sin(TAU * resonance * t) * tail * 0.34;
                    data[index] += strength * attack * (release + body + lowNoise * tail * (diesel ? 0.5 : 0.28));
                    if (withClatter && index < _clatter.length)
                    {
                        // Injector/valve impacts carry far more noise than ring, with a
                        // separate delayed tappet click (the reference's `valve`).
                        var valve:Number = 0;
                        if (t > 0.009)
                        {
                            var valveTime:Number = t - 0.009;
                            valve = Math.exp(-valveTime / 0.0016) * (white * 0.65 + Math.sin(valveTime * 14900) * 0.12);
                        }
                        _clatter[index] += strength * (white * attack * Math.exp(-t / (diesel ? 0.0036 : 0.0022)) + valve * 0.35);
                    }
                    index++;
                    if (index == lengthN) index = 0;
                }
            }
            normalizeLoop(data, 0.30, 0.9);
            if (withClatter) normalizeLoop(_clatter, diesel ? 0.22 : 0.18, 0.85);
            return data;
        }

        // -------------------------------------------------------------------- the siren

        // The reference's siren voice is an oscillator on the periodic wave built from
        // harmonics [0, 1, 0.13, 0.29, 0.055, 0.11, 0.025, 0.045, 0.012, 0.018] at
        // 1125 Hz, its frequency swept by +-425 Hz from a 0.2 Hz (wail) or 3 Hz (yelp)
        // control oscillator, then highpass 480 (Q 0.7) -> peaking 1750 (Q 1.1,
        // +3.5 dB) -> lowpass 4200 (Q 0.65) -> sirenGain, whose own level is
        // 0.09 + 0.01 * the same control wave. A fixed buffer cannot be swept by a
        // control signal, so both variants are baked instead:
        //
        //   sirenWail: 5.0 s, sweep 0.2 Hz  -> exactly one sweep cycle in the loop
        //   sirenYelp: 1.0 s, sweep 3.0 Hz  -> exactly three sweep cycles in the loop
        //
        // The control wave is the reference's soft triangle -- ramp up over 0.46 of the
        // cycle, down over 0.54, `triangle * 0.88 + sin(triangle * pi/2) * 0.12` -- the
        // closed form the reference's 24-harmonic PeriodicWave is the Fourier series of,
        // and it is evaluated directly here.
        //
        // SEAMLESS: over one loop the sweep completes a whole number of cycles and the
        // carrier completes 1125 * seconds whole cycles (5625 and 1125), and the
        // sampled control wave has an exactly zero mean on this grid, so the total
        // phase advance is integral and sample N-1 flows into sample 0 like any other
        // step. The filter chain is then warmed with one whole loop before writing, so
        // its state wraps with the buffer too, and the gain envelope (0.09 + 0.01 * the
        // same wave) is periodic by construction. Normalised to RMS 0.09 / ceiling 0.9.
        private function buildSiren(seconds:Number, sweepHz:Number):Sound
        {
            var n:int = Math.round(RATE * seconds);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            // harmonics[0] is the (zero) DC term; 1..9 are the sine partials.
            var harm:Vector.<Number> = new Vector.<Number>(10, false);
            harm[0] = 0;
            harm[1] = 1;
            harm[2] = 0.13;
            harm[3] = 0.29;
            harm[4] = 0.055;
            harm[5] = 0.11;
            harm[6] = 0.025;
            harm[7] = 0.045;
            harm[8] = 0.012;
            harm[9] = 0.018;
            var cHp:Vector.<Number> = new Vector.<Number>(5, false);
            var cPeak:Vector.<Number> = new Vector.<Number>(5, false);
            var cLp:Vector.<Number> = new Vector.<Number>(5, false);
            biquadCoefs(cHp, FILT_HIGHPASS, 480, 0.7, 0);
            biquadCoefs(cPeak, FILT_PEAKING, 1750, 1.1, 3.5);
            biquadCoefs(cLp, FILT_LOWPASS, 4200, 0.65, 0);
            var stHp:Vector.<Number> = new Vector.<Number>(4, false);
            var stPk:Vector.<Number> = new Vector.<Number>(4, false);
            var stLp:Vector.<Number> = new Vector.<Number>(4, false);
            var i:int;
            for (var pass:int = 0; pass < 2; pass++)
            {
                // Pass 0 warms the filter chain over one whole loop (output discarded);
                // pass 1 writes the steady-state loop. The carrier phase restarts at 0
                // so both passes see the identical waveform.
                var phase:Number = 0;
                for (i = 0; i < n; i++)
                {
                    var sw:Number = sweepAt(sweepHz * i / RATE);
                    var w:Number = 0;
                    for (var k:int = 1; k <= 9; k++)
                    {
                        var amp:Number = harm[k];
                        w += amp * Math.sin(TAU * k * phase);
                    }
                    phase += (1125 + 425 * sw) / RATE;
                    if (phase >= 1) phase -= 1;
                    var y:Number = biquadStep(cHp, stHp, w);
                    y = biquadStep(cPeak, stPk, y);
                    y = biquadStep(cLp, stLp, y);
                    if (pass == 1) data[i] = y * (0.09 + 0.01 * sw);
                }
            }
            normalizeLoop(data, 0.09, 0.9);
            return monoToSound(data);
        }

        // The siren control wave (cycles in, -1..1 out): the reference's soft triangle.
        private static function sweepAt(p:Number):Number
        {
            var q:Number = p - Math.floor(p);
            var ramp:Number = q < 0.46 ? q / 0.46 : (1 - q) / 0.54;
            var triangle:Number = 2 * ramp - 1;
            return triangle * 0.88 + Math.sin(triangle * Math.PI / 2) * 0.12;
        }

        // ----------------------------------------------------------------------- wind

        // The reference wind voice (createWindVoice, audio-events.js): per channel a
        // looping noise buffer through highpass 80 (Q 0.5) -> lowpass 1550 (Q 0.4),
        // the "air" layer at gain 0.010, with the highpass also feeding lowpass 480
        // (Q 0.5) as the "rumble" layer at gain 0.006; both layers are multiplied by
        // the gust control signal. The voice's live update() (speed / altitude /
        // night / traffic / enclosure) has no caller in this engine, so the baked loop
        // keeps the node's own initial gains -- air 0.010 and rumble 0.006, which is
        // the air/rumble balance that actually shapes the sound.
        //
        // Eight seconds, stereo, seamless: both channels' filters are warmed with one
        // full loop before writing (so the filter state wraps with the buffer, exactly
        // like the reference's noise bake) and the gust control signal completes
        // exactly one cycle over the loop. The reference decorrelated L/R by starting
        // the same noise buffer at a 0.43-buffer offset and running channel 1's gust
        // at rate 0.79; a seeded per-channel noise stream is the same idea and still
        // wraps, while the 0.79 gust rate could not, so both channels share one gust
        // phase. The finished stereo pair is scaled by ONE common factor to peak 0.35.
        private function buildWind(seed:int):Sound
        {
            var n:int = RATE * 8;
            var left:Vector.<Number> = new Vector.<Number>(n, false);
            var right:Vector.<Number> = new Vector.<Number>(n, false);
            var gust:Vector.<Number> = new Vector.<Number>(n, false);
            buildGust(gust);
            var cHp:Vector.<Number> = new Vector.<Number>(5, false);
            var cLp:Vector.<Number> = new Vector.<Number>(5, false);
            var cRum:Vector.<Number> = new Vector.<Number>(5, false);
            biquadCoefs(cHp, FILT_HIGHPASS, 80, 0.5, 0);
            biquadCoefs(cLp, FILT_LOWPASS, 1550, 0.4, 0);
            biquadCoefs(cRum, FILT_LOWPASS, 480, 0.5, 0);
            var i:int;
            for (var ch:int = 0; ch < 2; ch++)
            {
                var out:Vector.<Number> = ch == 0 ? left : right;
                seedSrc(349 + seed * 7919 + ch * 7919);
                for (i = 0; i < n; i++) out[i] = rnd() * 2 - 1;
                var stHp:Vector.<Number> = new Vector.<Number>(4, false);
                var stLp:Vector.<Number> = new Vector.<Number>(4, false);
                var stRum:Vector.<Number> = new Vector.<Number>(4, false);
                for (var pass:int = 0; pass < 2; pass++)
                {
                    for (i = 0; i < n; i++)
                    {
                        // Pass 0 reads the white noise and discards its output; pass 1
                        // reads the same white sample and overwrites it in place.
                        var white:Number = out[i];
                        var hp:Number = biquadStep(cHp, stHp, white);
                        var airV:Number = biquadStep(cLp, stLp, hp) * 0.010;
                        var rumV:Number = biquadStep(cRum, stRum, hp) * 0.006;
                        if (pass == 1) out[i] = (airV + rumV) * gust[i];
                    }
                }
            }
            var peak:Number = 0;
            for (i = 0; i < n; i++)
            {
                var la:Number = left[i] < 0 ? -left[i] : left[i];
                if (la > peak) peak = la;
                var ra:Number = right[i] < 0 ? -right[i] : right[i];
                if (ra > peak) peak = ra;
            }
            var scale:Number = peak > 0 ? 0.35 / peak : 0;
            var pcm:ByteArray = new ByteArray();
            pcm.length = n * 2 * 4;
            pcm.position = 0;
            for (i = 0; i < n; i++)
            {
                pcm.writeFloat(left[i] * scale);
                pcm.writeFloat(right[i] * scale);
            }
            pcm.position = 0;
            var s:Sound = new Sound();
            s.loadPCMFromByteArray(pcm, n, "float", true, RATE);
            _built++;
            _samples += n;
            return s;
        }

        // gustBuffer() from audio-events.js: 48 "fast" + 12 "slow" random knots from
        // randomSource(349), joined by a wrapping Catmull-Rom spline and mapped to
        // 0.38 + 0.54 * clamp(...). The reference bakes it at 8 kHz over 24 s and loops
        // it; here it is evaluated once per output frame over the loop, so it completes
        // exactly one cycle and wraps at the seam.
        private function buildGust(gust:Vector.<Number>):void
        {
            var fastN:int = 48;
            var slowN:int = 12;
            var fast:Vector.<Number> = new Vector.<Number>(fastN, false);
            var slow:Vector.<Number> = new Vector.<Number>(slowN, false);
            seedSrc(349);
            var k:int;
            for (k = 0; k < fastN; k++) fast[k] = rnd();
            for (k = 0; k < slowN; k++) slow[k] = rnd();
            var n:int = gust.length;
            for (var i:int = 0; i < n; i++)
            {
                var phase:Number = i / n;
                var v:Number = catmull(fast, phase * fastN) * 0.36 + catmull(slow, phase * slowN) * 0.64;
                if (v < 0) v = 0;
                if (v > 1) v = 1;
                gust[i] = 0.38 + 0.54 * v;
            }
        }

        // The reference's wrapping Catmull-Rom interpolator over a knot ring.
        private static function catmull(knots:Vector.<Number>, position:Number):Number
        {
            var len:int = knots.length;
            var index:int = Math.floor(position);
            var t:Number = position - index;
            var a:Number = knots[(index + len - 1) % len];
            var b:Number = knots[index % len];
            var c:Number = knots[(index + 1) % len];
            var d:Number = knots[(index + 2) % len];
            return 0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (-a + 3 * b - 3 * c + d) * t * t * t);
        }

        // ------------------------------------------------------------------ event recipes

        // footstep() from audio-events.js, 0.23 s, peak 0.55: three one-pole bands at
        // 180 / 1050 / 4600 Hz, a heel contact, a sole roll and a concrete scuff, plus
        // five irregular grit fragments. No pitched kick.
        private function synthFootstep(seed:int):Sound
        {
            seedSrc(seed);
            var soleTime:Number = 0.024 + rnd() * 0.035;
            var scuffTime:Number = soleTime + 0.025 + rnd() * 0.025;
            var cTime:Vector.<Number> = new Vector.<Number>(5, false);
            var cDecay:Vector.<Number> = new Vector.<Number>(5, false);
            var cLevel:Vector.<Number> = new Vector.<Number>(5, false);
            var c:int;
            for (c = 0; c < 5; c++)
            {
                cTime[c] = rnd() * 0.10;
                cDecay[c] = 170 + rnd() * 300;
                cLevel[c] = 0.025 + rnd() * 0.075;
            }
            // 1 - exp(-2*pi*f/RATE) at 180 / 1050 / 4600 Hz (0.0500 / 0.2586 / 0.7304)
            var k0:Number = 1 - Math.exp(-TAU * 180 / RATE);
            var k1:Number = 1 - Math.exp(-TAU * 1050 / RATE);
            var k2:Number = 1 - Math.exp(-TAU * 4600 / RATE);
            var b0:Number = 0;
            var b1:Number = 0;
            var b2:Number = 0;
            var n:int = Math.ceil(0.23 * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var noise:Number = rnd() * 2 - 1;
                b0 += (noise - b0) * k0;
                b1 += (noise - b1) * k1;
                b2 += (noise - b2) * k2;
                var body:Number = b1 - b0;
                var grit:Number = b2 - b1;
                var heel:Number = (1 - Math.exp(-t * 1900)) * Math.exp(-t * 105);
                var sole:Number = t - soleTime;
                if (sole < 0) sole = 0;
                var roll:Number = (1 - Math.exp(-sole * 1100)) * Math.exp(-sole * 58);
                var scuff:Number = t - scuffTime;
                if (scuff < 0) scuff = 0;
                var drag:Number = (1 - Math.exp(-scuff * 130)) * Math.exp(-scuff * 38);
                var fragments:Number = 0;
                for (c = 0; c < 5; c++)
                {
                    if (t > cTime[c]) fragments += Math.exp(-(t - cTime[c]) * cDecay[c]) * cLevel[c];
                }
                data[i] = (b0 * 0.25 + body * 0.9 + grit * 0.55) * heel
                    + (b0 * 0.3 + body * 0.65 + grit * 0.15) * roll
                    + (grit * 0.22 + (noise - b2) * 0.035) * drag + grit * fragments;
            }
            finishBuffer(data, 0.55);
            return monoToSound(data);
        }

        // speechFragment() from audio-events.js: 2..4 weighted segments, each a vowel
        // (three formant resonators with bandwidths 95 / 135 / 190 Hz) or a nasal plus
        // one of five consonants, driven by an asymmetric glottal flow with per-cycle
        // jitter and shimmer. Duration 0.57 + r * 0.28 s, peak 0.5.
        private function synthSyllable(voice:int, variant:int):Sound
        {
            var speakerPitch:Number = SPK_PITCH[voice];
            var speakerFormants:Number = SPK_FORMANT[voice];
            var speakerBreath:Number = SPK_BREATH[voice];

            seedSrc(variant + voice * 4 + 20);
            var duration:Number = 0.57 + rnd() * 0.28;
            var count:int = 2 + Math.floor(rnd() * 3);
            var segVowel:Vector.<Number> = new Vector.<Number>(count, false);
            var segWeight:Vector.<Number> = new Vector.<Number>(count, false);
            var segCons:Vector.<Number> = new Vector.<Number>(count, false);
            var segTrans:Vector.<Number> = new Vector.<Number>(count, false);
            var segStress:Vector.<Number> = new Vector.<Number>(count, false);
            var segPitch:Vector.<Number> = new Vector.<Number>(count, false);
            var s:int;
            var totalWeight:Number = 0;
            for (s = 0; s < count; s++)
            {
                segVowel[s] = Math.floor(rnd() * 5);
                segWeight[s] = 0.65 + rnd() * 0.7;
                segCons[s] = Math.floor(rnd() * 5);
                segTrans[s] = 0.028 + rnd() * 0.038;
                segStress[s] = 0.62 + rnd() * 0.38;
                segPitch[s] = 0.96 + rnd() * 0.1;
                totalWeight += segWeight[s];
            }
            var segStart:Vector.<Number> = new Vector.<Number>(count, false);
            var segDur:Vector.<Number> = new Vector.<Number>(count, false);
            var cursor:Number = 0;
            for (s = 0; s < count; s++)
            {
                segStart[s] = cursor;
                segDur[s] = duration * segWeight[s] / totalWeight;
                cursor += segDur[s];
            }
            // Resonators: radius = exp(-pi * bw / RATE) (0.98656 / 0.98096 / 0.97329).
            var resRadius:Vector.<Number> = new Vector.<Number>(3, false);
            var resA:Vector.<Number> = new Vector.<Number>(3, false);
            var resB:Vector.<Number> = new Vector.<Number>(3, false);
            var resGain:Vector.<Number> = new Vector.<Number>(3, false);
            var resFreq:Vector.<Number> = new Vector.<Number>(3, false);
            var resY1:Vector.<Number> = new Vector.<Number>(3, false);
            var resY2:Vector.<Number> = new Vector.<Number>(3, false);
            var r:int;
            for (r = 0; r < 3; r++)
            {
                var bw:Number = r == 0 ? 95 : (r == 1 ? 135 : 190);
                var radius:Number = Math.exp(-Math.PI * bw / RATE);
                resRadius[r] = radius;
                resA[r] = 0;
                resB[r] = radius * radius;
                resGain[r] = (1 - radius) * (r == 0 ? 1 : (r == 1 ? 0.8 : 0.36));
                var f0:Number = VOWELS[int(segVowel[0]) * 3 + r];
                resFreq[r] = f0 * speakerFormants;
            }
            var pitchFall:Number = 0.08 + rnd() * 0.10;
            var open:Number = 0.52 + speakerBreath * 0.5;
            var closing:Number = 0.19;
            var breathCoef:Number = 1 - Math.exp(-TAU * 1600 / RATE);      // 0.3659
            var outCoef:Number = 1 - Math.exp(-TAU * 2900 / RATE);         // 0.5623
            var formantSmooth:Number = 1 - Math.exp(-32 / (RATE * 0.022)); // 0.06383
            var prosodySmooth:Number = 1 - Math.exp(-1 / (RATE * 0.025));  // 0.001812
            var phase:Number = rnd();     // the reference draws the initial phase here
            var lastFlow:Number = 0;
            var breath:Number = 0;
            var low:Number = 0;
            var output:Number = 0;
            var segIndex:int = 0;
            var jitter:Number = 1;
            var shimmer:Number = 1;
            var pitch:Number = speakerPitch;
            var stress:Number = segStress[0];
            var n:int = Math.ceil(duration * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                while (segIndex + 1 < count && t >= segStart[segIndex + 1]) segIndex++;
                var prevIdx:int = segIndex > 0 ? segIndex - 1 : 0;
                var local:Number = t - segStart[segIndex];
                var art:Number = smoothstep(local / segTrans[segIndex]);
                var cons:int = int(segCons[segIndex]);
                var voiced:Number = cons == 0 ? 0.35 + art * 0.65 : (cons == 1 ? 0.7 + art * 0.3 : art);
                // Formant targets are refreshed every 32 samples, not per sample.
                if (i % 32 == 0)
                {
                    for (r = 0; r < 3; r++)
                    {
                        var nasal:Number = r == 0 ? 250 : (r == 1 ? 1180 : 2250);
                        var from:Number = cons == 0 ? nasal : VOWELS[int(segVowel[prevIdx]) * 3 + r];
                        var target:Number = (from + (VOWELS[int(segVowel[segIndex]) * 3 + r] - from) * art) * speakerFormants;
                        var nf:Number = resFreq[r] + (target - resFreq[r]) * formantSmooth;
                        resFreq[r] = nf;
                        resA[r] = 2 * resRadius[r] * Math.cos(TAU * nf / RATE);
                    }
                }
                var noise:Number = rnd() * 2 - 1;
                breath += (noise - breath) * breathCoef;
                low += (noise - low) * 0.025;
                var pitchTarget:Number = speakerPitch * segPitch[segIndex] * (1.06 - pitchFall * t / duration);
                pitch += (pitchTarget - pitch) * prosodySmooth;
                stress += (segStress[segIndex] - stress) * prosodySmooth;
                var fundamental:Number = pitch * jitter * (1 + 0.014 * Math.sin(t * 21) + 0.008 * Math.sin(t * 37));
                phase += fundamental / RATE;
                if (phase >= 1)
                {
                    phase -= 1;
                    jitter = 0.991 + rnd() * 0.018;
                    shimmer = 0.94 + rnd() * 0.12;
                }
                // Asymmetric glottal flow: open phase, closing phase, then closed.
                var flow:Number = 0;
                if (phase < open) flow = 0.5 - 0.5 * Math.cos(Math.PI * phase / open);
                else if (phase < open + closing) flow = Math.cos(Math.PI * 0.5 * (phase - open) / closing);
                var pulse:Number = (flow - lastFlow) * RATE / (speakerPitch * 8);
                lastFlow = flow;
                var excitation:Number = pulse * shimmer * voiced + breath * speakerBreath * voiced;
                var vowel:Number = 0;
                for (r = 0; r < 3; r++)
                {
                    var yv:Number = excitation + resA[r] * resY1[r] - resB[r] * resY2[r];
                    resY2[r] = resY1[r];
                    resY1[r] = yv;
                    vowel += yv * resGain[r];
                }
                var fricative:Number = 0;
                if (cons == 2)
                {
                    fricative = (breath - low) * 0.10 * (1 - art);
                }
                else if (cons == 3)
                {
                    var lt:Number = local - 0.012;
                    if (lt < 0) lt = 0;
                    fricative = (noise - breath) * 0.10 * Math.exp(-lt * 180);
                }
                else if (cons == 4)
                {
                    fricative = breath * 0.055 * (1 - art);
                }
                var envelope:Number = smoothstep(t / 0.025) * smoothstep((duration - t) / 0.085);
                output += ((vowel * stress + fricative) * envelope - output) * outCoef;
                data[i] = output;
            }
            finishBuffer(data, 0.5);
            return monoToSound(data);
        }

        // horn() from audio-events.js, peak 0.7: two reeds (365+r*45 and 465+r*55 Hz)
        // through a shared 7-harmonic buzz with a settling pitch, a noise flutter and a
        // decaying chatter, released over the last 45 ms.
        private function synthHorn(variant:int):Sound
        {
            var duration:Number = variant == 0 ? 0.22 : (variant == 1 ? 0.37 : 0.55);
            seedSrc(17 + variant);
            var freq0:Number = 365 + rnd() * 45;
            var freq1:Number = 465 + rnd() * 55;
            var ph0:Number = rnd();
            var ph1:Number = rnd();
            var delay:Number = 0.006 + rnd() * 0.009;
            var harm:Vector.<Number> = new Vector.<Number>(7, false);
            harm[0] = 0.52;
            harm[1] = 1;
            harm[2] = 0.65;
            harm[3] = 0.37;
            harm[4] = 0.24;
            harm[5] = 0.14;
            harm[6] = 0.085;
            var flutter:Number = 0;
            var air:Number = 0;
            var n:int = Math.ceil(duration * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var noise:Number = rnd() * 2 - 1;
                flutter += (noise - flutter) * 0.008;
                air += (noise - air) * 0.24;
                var tone:Number = 0;
                for (var reed:int = 0; reed < 2; reed++)
                {
                    var local:Number = t - reed * delay;
                    if (local < 0) local = 0;
                    var attack:Number = 1 - Math.exp(-local * (reed == 1 ? 160 : 230));
                    var settling:Number = 1 - 0.065 * Math.exp(-local * 65);
                    var base:Number = reed == 0 ? freq0 : freq1;
                    var step:Number = base * (settling + flutter * 0.045 + Math.sin(local * 71 + reed) * 0.0025) / RATE;
                    if (reed == 0) ph0 += step;
                    else ph1 += step;
                    var p:Number = reed == 0 ? ph0 : ph1;
                    var buzz:Number = 0;
                    for (var k:int = 0; k < 7; k++) buzz += Math.sin(TAU * p * (k + 1)) * harm[k];
                    tone += buzz * attack * (reed == 1 ? 0.83 : 1);
                }
                var release:Number = smoothstep((duration - t) / 0.045);
                var chatter:Number = (noise - air) * Math.exp(-t * 55) * 0.6;
                data[i] = (tone * (0.95 + flutter * 0.6) + air * 0.17 + chatter) * release;
            }
            finishBuffer(data, 0.7);
            return monoToSound(data);
        }

        // crashBody() from audio-events.js, 0.42 s, peak 0.7: a low chassis band plus
        // two pressure envelopes (initial crunch and rebound), no pitched tone.
        private function synthCrashBody(variant:int):Sound
        {
            seedSrc(301 + variant);
            // bands at [35, 200 + r*60, 800] Hz: 0.009925 / 0.0554 / 0.2038 at RATE
            var midHz:Number = 200 + rnd() * 60;
            var k0:Number = 1 - Math.exp(-TAU * 35 / RATE);
            var k1:Number = 1 - Math.exp(-TAU * midHz / RATE);
            var k2:Number = 1 - Math.exp(-TAU * 800 / RATE);
            var rebound:Number = 0.022 + rnd() * 0.028;
            var decay:Number = 0.055 + rnd() * 0.020;
            var b0:Number = 0;
            var b1:Number = 0;
            var b2:Number = 0;
            var n:int = Math.ceil(0.42 * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var noise:Number = rnd() * 2 - 1;
                b0 += (noise - b0) * k0;
                b1 += (noise - b1) * k1;
                b2 += (noise - b2) * k2;
                var contact:Number = (1 - Math.exp(-t * 1600)) * Math.exp(-t / decay);
                var second:Number = t - rebound;
                if (second < 0) second = 0;
                var compression:Number = (1 - Math.exp(-second * 700)) * Math.exp(-second / 0.045);
                // Broad chassis pressure lasts through the initial crunch; the rebound
                // gives the impact weight without a tone.
                data[i] = (b1 - b0) * (contact * 2.1 + compression * 0.8)
                    + (b2 - b1) * (contact * 0.75 + compression * 0.28);
            }
            finishBuffer(data, 0.7);
            return monoToSound(data);
        }

        // crashMetal() from audio-events.js, 0.43 s, peak 0.65: 10 crumpling creases and
        // a fixed pressure burst excite 4 damped panel modes, and a saturating
        // high-passed noise burst carries the fold.
        private function synthCrashMetal(variant:int):Sound
        {
            seedSrc(401 + variant);
            var crTime:Vector.<Number> = new Vector.<Number>(10, false);
            var crDecay:Vector.<Number> = new Vector.<Number>(10, false);
            var crLevel:Vector.<Number> = new Vector.<Number>(10, false);
            var c:int;
            for (c = 0; c < 10; c++)
            {
                crTime[c] = 0.008 + Math.pow(rnd(), 1.25) * 0.22;
                crDecay[c] = 0.010 + rnd() * 0.026;
                crLevel[c] = 0.25 + rnd() * 0.65;
            }
            var modeHz:Array = [180, 350, 650, 1050];
            var modeW:Array = [1, 0.85, 0.6, 0.3];
            var mA:Vector.<Number> = new Vector.<Number>(4, false);
            var mB:Vector.<Number> = new Vector.<Number>(4, false);
            var mG:Vector.<Number> = new Vector.<Number>(4, false);
            var mY1:Vector.<Number> = new Vector.<Number>(4, false);
            var mY2:Vector.<Number> = new Vector.<Number>(4, false);
            for (c = 0; c < 4; c++)
            {
                // radius = exp(-1 / (RATE * (0.004 + r * 0.005))); the angle is jittered
                // +-15 % of the mode frequency, and the gain compensates for frequency
                // so the lower, heavily damped modes do not become a hollow ringing note.
                var radius:Number = Math.exp(-1 / (RATE * (0.004 + rnd() * 0.005)));
                var mf:Number = modeHz[c];
                var angle:Number = TAU * mf * (0.85 + rnd() * 0.3) / RATE;
                var wgt:Number = modeW[c];
                mA[c] = 2 * radius * Math.cos(angle);
                mB[c] = radius * radius;
                mG[c] = 2 * (1 - radius) * Math.sin(angle) * wgt;
            }
            // LPs at 140 and 2400 Hz (0.03911 / 0.4955 at RATE)
            var lowCoef:Number = 1 - Math.exp(-TAU * 140 / RATE);
            var highCoef:Number = 1 - Math.exp(-TAU * 2400 / RATE);
            var low:Number = 0;
            var high:Number = 0;
            var n:int = Math.ceil(0.43 * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var noise:Number = rnd() * 2 - 1;
                low += (noise - low) * lowCoef;
                high += (noise - high) * highCoef;
                var pressure:Number = (1 - Math.exp(-t * 1800)) * Math.exp(-t / 0.025);
                for (c = 0; c < 10; c++)
                {
                    var local:Number = t - crTime[c];
                    if (local > 0)
                    {
                        pressure += (1 - Math.exp(-local * 2200)) * Math.exp(-local / crDecay[c]) * crLevel[c];
                    }
                }
                var excitation:Number = noise * pressure;
                var panel:Number = 0;
                for (c = 0; c < 4; c++)
                {
                    var y:Number = excitation + mA[c] * mY1[c] - mB[c] * mY2[c];
                    mY2[c] = mY1[c];
                    mY1[c] = y;
                    panel += y * mG[c];
                }
                // Uneven folds and short saturated noise bursts dominate; panel
                // vibration is only a quiet undertone.
                data[i] = panel * 0.35 + tanhOf((high - low) * 2.4) * pressure * 0.75;
            }
            finishBuffer(data, 0.65);
            return monoToSound(data);
        }

        // crashDebris() from audio-events.js, 0.67 s, peak 0.55: 14 grains, each a
        // windowed noise burst plus a two-partial ring (f and 1.71 f), through a
        // 1100 Hz low-pass (0.2689 at RATE).
        private function synthCrashDebris(variant:int):Sound
        {
            seedSrc(501 + variant);
            var gTime:Vector.<Number> = new Vector.<Number>(14, false);
            var gFreq:Vector.<Number> = new Vector.<Number>(14, false);
            var gDecay:Vector.<Number> = new Vector.<Number>(14, false);
            var gLevel:Vector.<Number> = new Vector.<Number>(14, false);
            var g:int;
            for (g = 0; g < 14; g++)
            {
                var gt:Number = 0.015 + Math.pow(rnd(), 1.7) * 0.51;
                gTime[g] = gt;
                gFreq[g] = 1400 + rnd() * 4300;
                gDecay[g] = 0.003 + rnd() * 0.010;
                gLevel[g] = (0.25 + rnd() * 0.75) * (1 - gt * 0.9);
            }
            var coef:Number = 1 - Math.exp(-TAU * 1100 / RATE);
            var low:Number = 0;
            var n:int = Math.ceil(0.67 * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var noise:Number = rnd() * 2 - 1;
                low += (noise - low) * coef;
                var fragments:Number = 0;
                for (g = 0; g < 14; g++)
                {
                    var local:Number = t - gTime[g];
                    if (local <= 0) continue;
                    var gd:Number = gDecay[g];
                    if (local > gd * 7) continue;
                    var gf:Number = gFreq[g];
                    var envelope:Number = (1 - Math.exp(-local * 3500)) * Math.exp(-local / gd) * gLevel[g];
                    var ring:Number = Math.sin(TAU * gf * local) + Math.sin(TAU * gf * 1.71 * local) * 0.3;
                    fragments += ((noise - low) * 0.7 + ring * 0.16) * envelope;
                }
                data[i] = fragments;
            }
            finishBuffer(data, 0.55);
            return monoToSound(data);
        }

        // signal() from audio-events.js, peak 0.45: the APS tick -- a decaying 880 Hz
        // tone plus its 1760 Hz partial, with a breath of noise, silenced after 55 ms
        // of each 125 ms slot. WALK is four rapid ticks in 0.5 s; DON'T WALK is a
        // single 0.09 s tick.
        private function synthSignal(walk:Boolean):Sound
        {
            seedSrc(84);
            var duration:Number = walk ? 0.5 : 0.09;
            var n:int = Math.ceil(duration * RATE);
            var data:Vector.<Number> = new Vector.<Number>(n, false);
            for (var i:int = 0; i < n; i++)
            {
                var t:Number = i / RATE;
                var local:Number = walk ? t % 0.125 : t;
                if (local > 0.055)
                {
                    // Silent: the reference returns before drawing noise, so the random
                    // stream advances only on the sounded samples.
                    data[i] = 0;
                    continue;
                }
                var attack:Number = 1 - Math.exp(-local * 2500);
                var tone:Number = Math.sin(TAU * 880 * local) + Math.sin(TAU * 1760 * local) * 0.27;
                data[i] = (tone * 0.8 + (rnd() * 2 - 1) * 0.15) * attack * Math.exp(-local * (walk ? 105 : 85));
            }
            finishBuffer(data, 0.45);
            return monoToSound(data);
        }
    }
}
