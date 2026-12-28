// asaot.three.materials.RawShaderMaterial -- ShaderMaterial with NO prelude.
//
// Borrows src/materials/RawShaderMaterial.js (r187): when true, the renderer
// injects nothing at all into the source (three.js skips prefixVertex /
// prefixFragment: precision, attribute/varying rewrites, built-in uniforms).
//
// ON THIS BACKEND the ShaderMaterial path already injects no prelude -- the
// author's GLSL ES 3.00 goes to glslang as written (plus the material's own
// `defines`, which three.js also prepends to a raw material). The ONE edit the
// runtime would make is the silent `#version 310 es` upgrade for a source that
// has no version directive; RawShaderMaterial refuses that: both stages must
// name their own `#version 300 es`, or the draw fails with a diagnostic naming
// the material. That is the observable difference from ShaderMaterial here
// (three-api-design.md §37.8 / §53).
//
// glslVersion exists for three.js source compatibility: the only value this
// backend compiles is GLSL3 ('300 es'); null means "the source says it itself".
package asaot.three.materials
{
    public class RawShaderMaterial extends ShaderMaterial
    {
        // three.js GLSL3 constants value. Raw GLSL ES 3.00 is the only dialect
        // this backend compiles; GLSL1 (`attribute`/`varying`) is rejected by
        // glslang itself.
        public static const GLSL3:String = "300 es";

        public var glslVersion:String = null;

        public function RawShaderMaterial(parameters:Object = null)
        {
            super(null);
            // The flag is declared on ShaderMaterial (see there); a raw material
            // turns it on.
            this.isRawShaderMaterial = true;
            if (parameters != null) this.setValues(parameters);
        }

        override public function setValues(values:Object):void
        {
            if (values == null) return;
            for (var key:String in values)
            {
                if (key == "glslVersion")
                {
                    var v:* = values[key];
                    if (v != null && v != RawShaderMaterial.GLSL3)
                    {
                        throw new ArgumentError("RawShaderMaterial.glslVersion: only RawShaderMaterial.GLSL3 (\"300 es\") or null is supported (got '" + v + "')");
                    }
                    this.glslVersion = v;
                    continue;
                }
                super.setValues(singleEntry(key, values[key]));
            }
        }

        private static function singleEntry(key:String, value:*):Object
        {
            var o:Object = {};
            o[key] = value;
            return o;
        }
    }
}
