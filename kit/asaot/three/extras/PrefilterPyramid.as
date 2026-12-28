// asaot.three.extras.PrefilterPyramid -- one panorama's halving chain, shared by
// every level of a roughness ladder.
//
// Batch 17 (§35.8). EnvironmentPrefilter.blurFor(base, r) re-derived the whole
// downsample chain from the base for EVERY level, and re-measured the base's
// sphere mean every time. A ladder is always baked from one panorama, so the
// chain (o0 = base, o1 = halve(o0), ... up to MAX_OCTAVE) and the base sphere
// mean are level-INDEPENDENT state: build them once, let each level take the
// octave it needs. Per bake this replaces 13 downsample passes of the full base
// with 5 (one chain), and six base sphere means with one.
//
// The numbers themselves do not move: the same octave, the same blur, the same
// sphere-mean renormalisation as EnvironmentPrefilter.blurFor (E2 still holds
// exactly), so the ladder is texel-identical to the pre-Batch-17 bake.
package asaot.three.extras
{
    import asaot.three.textures.FloatPanorama;

    public class PrefilterPyramid
    {
        private var _octaves:Vector.<FloatPanorama>;
        private var _baseMean:Number;

        // Number of downsample() calls this pyramid actually performed. The probe
        // pins the reuse with it (one chain: 5, the old per-level derivation: 13).
        public var downsamples:int = 0;

        public function PrefilterPyramid(base:FloatPanorama)
        {
            if (base == null) throw new Error("PrefilterPyramid: null panorama");
            _octaves = new Vector.<FloatPanorama>();
            _octaves.push(base);
            _baseMean = EnvironmentPrefilter.sphereMean(base);
        }

        public function get base():FloatPanorama { return _octaves[0]; }

        public function get baseMean():Number { return _baseMean; }

        public function get builtOctaves():int { return _octaves.length; }

        // Octave m: the panorama halved m times (m is clamped to MAX_OCTAVE).
        // Halvings are performed lazily and kept, so the answer for a smaller m
        // is already there and a larger m extends the chain by the difference.
        public function octave(m:int):FloatPanorama
        {
            if (m < 0) m = 0;
            if (m > EnvironmentPrefilter.MAX_OCTAVE) m = EnvironmentPrefilter.MAX_OCTAVE;
            while (_octaves.length <= m)
            {
                _octaves.push(_octaves[_octaves.length - 1].downsample());
                this.downsamples++;
            }
            return _octaves[m];
        }

        // EnvironmentPrefilter.blurFor's exact arithmetic, against the cached
        // chain and the cached base sphere mean.
        public function blurFor(roughness:Number):FloatPanorama
        {
            var base:FloatPanorama = _octaves[0];
            var sigmaPx:Number = EnvironmentPrefilter.sigmaPixels(roughness, base.width);
            if (!(sigmaPx > 0.3)) return base;
            var m:int = EnvironmentPrefilter.octaveFor(sigmaPx);
            var src:FloatPanorama = this.octave(m);
            var out:FloatPanorama = EnvironmentPrefilter.blur(src, sigmaPx / (1 << m));
            // Conserve the light level BY CONSTRUCTION (same renormalisation as
            // EnvironmentPrefilter.blurFor: the truncation error of the separable
            // kernel is rescaled out against the base's sphere mean, E2).
            var target:Number = _baseMean;
            var got:Number = EnvironmentPrefilter.sphereMean(out);
            if (got > 0 && target > 0 && got != target)
            {
                var g:Number = target / got;
                var d:Vector.<Number> = out.data;
                var i:int;
                for (i = 0; i < d.length; i++) d[i] *= g;
            }
            return out;
        }
    }
}
