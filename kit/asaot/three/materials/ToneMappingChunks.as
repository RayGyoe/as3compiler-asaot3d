// asaot.three.materials.ToneMappingChunks -- the three.js r187 tone-mapping
// operators as GLSL ES 3.00 source for ShaderMaterial (the native shader
// channel). three-api-design.md §47.
//
// The native channel does NOT tone-map for the author: a ShaderMaterial is raw
// GLSL, and whatever the fragment writes is what lands in the target. Before
// this file every native-channel app that wanted the same operator as the AGAL
// path copied the formula into its own shader string (nyc-m36 carries its own
// copy of ACES in CityNative.as). PARS is the shared copy: concatenate it into
// a `#version 300 es` fragment shader (after `precision highp float;`) and call
//
//   fragColor = vec4( NeutralToneMapping( color ), 1.0 );   // color is linear
//
// It mirrors r187 tonemapping_pars_fragment.glsl.js name for name -- including
// the `toneMappingExposure` uniform and `saturate()` written out as
// `clamp(x, 0.0, 1.0)` (no macro; GLSL preprocessor use is kept out of the
// chunk so it works with any shader front-end). Each operator returns LINEAR
// display-encoded radiance in 0..1 exactly like three.js: the sRGB OETF is a
// separate step (three.js outputColorSpace) and is NOT part of PARS.
//
// Unlike three.js (where the renderer picks the operator through a #define),
// nothing here selects the function: the caller writes the call. `apply` /
// `functionFor` turn the same numeric constants the AGALRenderer uses into
// that call text, so a shader builder can carry ONE mode value across both
// channels:
//
//   fragmentShader = HEAD + ToneMappingChunks.PARS + BODY.replace(
//       "$TONE", ToneMappingChunks.apply( mode, "uColor" ) );
//   material.setUniformValue( "toneMappingExposure", exposure );
//
// Numeric values are three.js r187's and must equal AGALRenderer's.
package asaot.three.materials
{
    public class ToneMappingChunks
    {
        public static const NoToneMapping:int = 0;
        public static const LinearToneMapping:int = 1;
        public static const ReinhardToneMapping:int = 2;
        public static const CineonToneMapping:int = 3;
        public static const ACESFilmicToneMapping:int = 4;
        public static const AgXToneMapping:int = 6;
        public static const NeutralToneMapping:int = 7;

        // The uniform every operator in PARS reads (three.js's name).
        public static const EXPOSURE_UNIFORM:String = "toneMappingExposure";

        // GLSL ES 3.00 function definitions (no #version, no precision, no
        // in/out). r187 tonemapping_pars_fragment.glsl.js, verbatim apart from
        // `saturate(x)` -> `clamp(x, 0.0, 1.0)`.
        public static const PARS:String =
            "uniform float toneMappingExposure;\n" +
            "vec3 LinearToneMapping( vec3 color ) {\n" +
            "    return clamp( toneMappingExposure * color, 0.0, 1.0 );\n" +
            "}\n" +
            "vec3 ReinhardToneMapping( vec3 color ) {\n" +
            "    color *= toneMappingExposure;\n" +
            "    return clamp( color / ( vec3( 1.0 ) + color ), 0.0, 1.0 );\n" +
            "}\n" +
            "vec3 CineonToneMapping( vec3 color ) {\n" +
            "    color *= toneMappingExposure;\n" +
            "    color = max( vec3( 0.0 ), color - 0.004 );\n" +
            "    return pow( ( color * ( 6.2 * color + 0.5 ) ) / ( color * ( 6.2 * color + 1.7 ) + 0.06 ), vec3( 2.2 ) );\n" +
            "}\n" +
            "vec3 RRTAndODTFit( vec3 v ) {\n" +
            "    vec3 a = v * ( v + 0.0245786 ) - 0.000090537;\n" +
            "    vec3 b = v * ( 0.983729 * v + 0.4329510 ) + 0.238081;\n" +
            "    return a / b;\n" +
            "}\n" +
            "vec3 ACESFilmicToneMapping( vec3 color ) {\n" +
            "    const mat3 ACESInputMat = mat3(\n" +
            "        vec3( 0.59719, 0.07600, 0.02840 ),\n" +
            "        vec3( 0.35458, 0.90834, 0.13383 ),\n" +
            "        vec3( 0.04823, 0.01566, 0.83777 )\n" +
            "    );\n" +
            "    const mat3 ACESOutputMat = mat3(\n" +
            "        vec3(  1.60475, -0.10208, -0.00327 ),\n" +
            "        vec3( -0.53108,  1.10813, -0.07276 ),\n" +
            "        vec3( -0.07367, -0.00605,  1.07602 )\n" +
            "    );\n" +
            "    color *= toneMappingExposure / 0.6;\n" +
            "    color = ACESInputMat * color;\n" +
            "    color = RRTAndODTFit( color );\n" +
            "    color = ACESOutputMat * color;\n" +
            "    return clamp( color, 0.0, 1.0 );\n" +
            "}\n" +
            "const mat3 LINEAR_REC2020_TO_LINEAR_SRGB = mat3(\n" +
            "    vec3( 1.6605, - 0.1246, - 0.0182 ),\n" +
            "    vec3( - 0.5876, 1.1329, - 0.1006 ),\n" +
            "    vec3( - 0.0728, - 0.0083, 1.1187 )\n" +
            ");\n" +
            "const mat3 LINEAR_SRGB_TO_LINEAR_REC2020 = mat3(\n" +
            "    vec3( 0.6274, 0.0691, 0.0164 ),\n" +
            "    vec3( 0.3293, 0.9195, 0.0880 ),\n" +
            "    vec3( 0.0433, 0.0113, 0.8956 )\n" +
            ");\n" +
            "vec3 agxDefaultContrastApprox( vec3 x ) {\n" +
            "    vec3 x2 = x * x;\n" +
            "    vec3 x4 = x2 * x2;\n" +
            "    return + 15.5 * x4 * x2\n" +
            "        - 40.14 * x4 * x\n" +
            "        + 31.96 * x4\n" +
            "        - 6.868 * x2 * x\n" +
            "        + 0.4298 * x2\n" +
            "        + 0.1191 * x\n" +
            "        - 0.00232;\n" +
            "}\n" +
            "vec3 AgXToneMapping( vec3 color ) {\n" +
            "    const mat3 AgXInsetMatrix = mat3(\n" +
            "        vec3( 0.856627153315983, 0.137318972929847, 0.11189821299995 ),\n" +
            "        vec3( 0.0951212405381588, 0.761241990602591, 0.0767994186031903 ),\n" +
            "        vec3( 0.0482516061458583, 0.101439036467562, 0.811302368396859 )\n" +
            "    );\n" +
            "    const mat3 AgXOutsetMatrix = mat3(\n" +
            "        vec3( 1.1271005818144368, - 0.1413297634984383, - 0.14132976349843826 ),\n" +
            "        vec3( - 0.11060664309660323, 1.157823702216272, - 0.11060664309660294 ),\n" +
            "        vec3( - 0.016493938717834573, - 0.016493938717834257, 1.2519364065950405 )\n" +
            "    );\n" +
            "    const float AgxMinEv = - 12.47393;\n" +
            "    const float AgxMaxEv = 4.026069;\n" +
            "    color *= toneMappingExposure;\n" +
            "    color = LINEAR_SRGB_TO_LINEAR_REC2020 * color;\n" +
            "    color = AgXInsetMatrix * color;\n" +
            "    color = max( color, 1e-10 );\n" +
            "    color = log2( color );\n" +
            "    color = ( color - AgxMinEv ) / ( AgxMaxEv - AgxMinEv );\n" +
            "    color = clamp( color, 0.0, 1.0 );\n" +
            "    color = agxDefaultContrastApprox( color );\n" +
            "    color = AgXOutsetMatrix * color;\n" +
            "    color = pow( max( vec3( 0.0 ), color ), vec3( 2.2 ) );\n" +
            "    color = LINEAR_REC2020_TO_LINEAR_SRGB * color;\n" +
            "    color = clamp( color, 0.0, 1.0 );\n" +
            "    return color;\n" +
            "}\n" +
            "vec3 NeutralToneMapping( vec3 color ) {\n" +
            "    const float StartCompression = 0.8 - 0.04;\n" +
            "    const float Desaturation = 0.15;\n" +
            "    color *= toneMappingExposure;\n" +
            "    float x = min( color.r, min( color.g, color.b ) );\n" +
            "    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;\n" +
            "    color -= offset;\n" +
            "    float peak = max( color.r, max( color.g, color.b ) );\n" +
            "    if ( peak < StartCompression ) return color;\n" +
            "    float d = 1. - StartCompression;\n" +
            "    float newPeak = 1. - d * d / ( peak + d - StartCompression );\n" +
            "    color *= newPeak / peak;\n" +
            "    float g = 1. - 1. / ( Desaturation * ( peak - newPeak ) + 1. );\n" +
            "    return mix( color, vec3( newPeak ), g );\n" +
            "}\n";

        // The GLSL function name for a tone-mapping constant, or "" for
        // NoToneMapping (no call). Throws for a value PARS has no operator for
        // -- three.js's CustomToneMapping (5) is a user-defined function, so
        // the caller writes the call itself rather than getting a silent no-op.
        public static function functionFor(mode:int):String
        {
            if (mode == NoToneMapping) return "";
            if (mode == LinearToneMapping) return "LinearToneMapping";
            if (mode == ReinhardToneMapping) return "ReinhardToneMapping";
            if (mode == CineonToneMapping) return "CineonToneMapping";
            if (mode == ACESFilmicToneMapping) return "ACESFilmicToneMapping";
            if (mode == AgXToneMapping) return "AgXToneMapping";
            if (mode == NeutralToneMapping) return "NeutralToneMapping";
            throw new ArgumentError("ToneMappingChunks: " + mode + " has no GLSL operator (0, 1, 2, 3, 4, 6, 7)");
        }

        // "NeutralToneMapping( expr )", or `expr` itself for NoToneMapping.
        public static function apply(mode:int, colorExpr:String):String
        {
            var fn:String = functionFor(mode);
            return (fn == "") ? colorExpr : fn + "( " + colorExpr + " )";
        }
    }
}
