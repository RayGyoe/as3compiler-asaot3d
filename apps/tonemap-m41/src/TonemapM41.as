// TonemapM41.as -- M41: the three.js r187 tone-mapping family on BOTH channels
// (AGAL path: AGALRenderer; native path: ToneMappingChunks.PARS), checked by
// PIXELS / float readback against an independent AS3 transcription of r187.
//
// three-api-design.md §47. Before M41 the AGAL path had No / Linear / ACES only
// (and numbered ACES as 2, which is Reinhard in three.js); the native channel
// had no shared GLSL at all (nyc-m36 copies ACES into its own shader string).
//
//   A. AGAL path, 7 operators x 7 HDR colours x 2 exposures: the centre pixel of
//      a full-screen MeshBasicMaterial quad equals
//      sRGB-encode(clamp01(operator(colour * exposure))) to within 2/255.
//   B. native path (ShaderMaterial + ToneMappingChunks.PARS), same matrix of
//      inputs: the 32F target's texel equals operator(colour * exposure) in
//      LINEAR space (PARS does not encode) to within 1e-3.
//   C. the constants: AGALRenderer's and ToneMappingChunks' numeric values agree
//      and are three.js r187's; the AGAL snippets have their pinned instruction
//      counts; three.js's CustomToneMapping (5) is refused on both sides.
//
// Run (from asaot3d/):
//   node ../as3compiler/src/index.ts --air-app apps/tonemap-m41/TonemapM41-app.xml \
//     --main-class TonemapM41 --as-class-path seam --as-class-path kit \
//     --features native-shader --extra-roots asaot.three.NativeShaderRenderer
//   apps/tonemap-m41/TonemapM41.exe
package
{
    import flash.desktop.NativeApplication;
    import flash.display.BitmapData;

    import asaot.three.AGALRenderer;
    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.Camera;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.ToneMappingChunks;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class TonemapM41 extends Stage3DApp
    {
        private static const VS_QUAD:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 position;\n" +
            "void main() { gl_Position = vec4(position.xy, 0.0, 1.0); }\n";

        private static const FS_BLANK:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(0.0, 0.0, 0.0, 1.0); }\n";

        // Packs one channel of `uSrc` into two 8-bit channels (hi = floor(c*255),
        // lo = the fraction) so the 8-bit back buffer readback carries ~16 bits:
        // value = (hi + lo/255) / 255. uPair 0/1/2 picks the R/G/B channel, written as
        // (.r = hi, .g = lo): the back buffer alpha is not readable through an
        // opaque BitmapData, so every channel gets its own draw.
        private static const FS_PACK:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp int;\n" +
            "uniform sampler2D uSrc;\n" +
            "uniform ivec2 uTexel;\n" +
            "uniform int uPair;\n" +
            "uniform float uScale;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  vec3 c = clamp(texelFetch(uSrc, uTexel, 0).rgb, 0.0, uScale) * (255.0 / uScale);\n" +
            "  vec3 hi = floor(c);\n" +
            "  vec3 lo = c - hi;\n" +
            "  float h = uPair == 0 ? hi.r : (uPair == 1 ? hi.g : hi.b);\n" +
            "  float l = uPair == 0 ? lo.r : (uPair == 1 ? lo.g : lo.b);\n" +
            "  fragColor = vec4(h / 255.0, l, 0.0, 1.0);\n" +
            "}\n";

        private static const MODES:Array = [0, 1, 2, 3, 4, 6, 7];
        private static const MODE_NAMES:Array = ["No", "Linear", "Reinhard", "Cineon", "ACES", "AgX", "Neutral"];

        // HDR linear inputs: grey, white, a warm highlight, a very hot grey, black,
        // a saturated red, and a dark toe value (Neutral's x < 0.08 branch).
        private static const COLORS:Array = [
            [0.18, 0.18, 0.18],
            [1.0, 1.0, 1.0],
            [4.0, 2.0, 0.5],
            [10.0, 10.0, 10.0],
            [0.0, 0.0, 0.0],
            [0.7, 0.05, 0.3],
            [0.02, 0.025, 0.01]
        ];
        private static const EXPOSURES:Array = [1.0, 1.75];

        private static const AGAL_TOL:int = 2;          // 8-bit code values
        private static const NATIVE_TOL:Number = 1e-3;  // linear, float32 GPU vs double

        private var _quad:Mesh;
        private var _mBlank:ShaderMaterial;
        private var _mPack:ShaderMaterial;
        private var _failed:int = 0;
        private var _nativeRan:String = "AGAL path only";
        private var _frames:int = 0;
        private var _ran:Boolean = false;

        override protected function createScene():void
        {
            _scene = new Scene();
            _camera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
            _camera.position.set(0, 0, 2);

            _mBlank = new ShaderMaterial();
            _mBlank.vertexShader = VS_QUAD;
            _mBlank.fragmentShader = FS_BLANK;
            _mBlank.toneMapped = false;
            // Not the quad's material during the per-frame walk: every uniform key
            // a ShaderMaterial reads must be set before its first draw (the native
            // plan cache freezes the key set -- three-api-design.md §46 R132).
            _mPack = new ShaderMaterial();
            _mPack.vertexShader = VS_QUAD;
            _mPack.fragmentShader = FS_PACK;
            _mPack.toneMapped = false;

            _quad = new Mesh(new PlaneGeometry(2, 2), _mBlank);
            _quad.frustumCulled = false;
            if (RendererFactory.hasNativeChannel()) _scene.add(_quad);
        }

        override protected function afterFrame(elapsedMs:Number):void
        {
            _frames++;
            if (_ran) return;
            if (_frames < 2) return;
            _ran = true;

            this.checkConstants();
            this.runAgal();
            if (RendererFactory.hasNativeChannel() && _renderer is NativeShaderRenderer)
            {
                this.runNative();
                _nativeRan = "AGAL + native";
            }
            else
            {
                logLine("tonemap-m41 NO-CHANNEL: " + RendererFactory.describe() +
                    " (native ToneMappingChunks checks skipped)");
            }

            if (_failed == 0) logLine("tonemap-m41 OK: 7 operators x 7 HDR colours x 2 exposures (" + _nativeRan + ")");
            this.finish();
        }

        // ---- C. constants, snippet sizes, refusals -------------------------
        private function checkConstants():void
        {
            this.check("C1 AGALRenderer constants are three.js r187's (0,1,2,3,4,6,7)",
                AGALRenderer.NoToneMapping == 0 && AGALRenderer.LinearToneMapping == 1 &&
                AGALRenderer.ReinhardToneMapping == 2 && AGALRenderer.CineonToneMapping == 3 &&
                AGALRenderer.ACESFilmicToneMapping == 4 && AGALRenderer.AgXToneMapping == 6 &&
                AGALRenderer.NeutralToneMapping == 7);
            this.check("C2 ToneMappingChunks constants equal AGALRenderer's",
                ToneMappingChunks.NoToneMapping == AGALRenderer.NoToneMapping &&
                ToneMappingChunks.LinearToneMapping == AGALRenderer.LinearToneMapping &&
                ToneMappingChunks.ReinhardToneMapping == AGALRenderer.ReinhardToneMapping &&
                ToneMappingChunks.CineonToneMapping == AGALRenderer.CineonToneMapping &&
                ToneMappingChunks.ACESFilmicToneMapping == AGALRenderer.ACESFilmicToneMapping &&
                ToneMappingChunks.AgXToneMapping == AGALRenderer.AgXToneMapping &&
                ToneMappingChunks.NeutralToneMapping == AGALRenderer.NeutralToneMapping);
            var nReinhard:int = countInstr(AGALRenderer.reinhardToneMapSnippet("ft4", "ft8", "ft9", "ft10"));
            var nCineon:int = countInstr(AGALRenderer.cineonToneMapSnippet("ft4", "ft8", "ft9", "ft10"));
            var nAgx:int = countInstr(AGALRenderer.agxToneMapSnippet("ft4", "ft8", "ft9", "ft10"));
            var nNeutral:int = countInstr(AGALRenderer.neutralToneMapSnippet("ft4", "ft8", "ft9", "ft10"));
            var nAces:int = countInstr(AGALRenderer.acesToneMapSnippet("ft4", "ft8", "ft9", "ft10"));
            this.check("C3 snippet instruction counts: Reinhard 5, Cineon 15, Neutral 33, AgX 40, ACES " + nAces +
                " (got " + nReinhard + "/" + nCineon + "/" + nNeutral + "/" + nAgx + ")",
                nReinhard == 5 && nCineon == 15 && nNeutral == 33 && nAgx == 40 && nAces == 17);
            this.check("C4 tone2CountFor: 0/1/4/2/6/20 for No/Linear+Cineon/Neutral/Reinhard/AgX",
                AGALRenderer.tone2CountFor(0) == 0 && AGALRenderer.tone2CountFor(1) == 0 &&
                AGALRenderer.tone2CountFor(4) == 0 && AGALRenderer.tone2CountFor(2) == 2 &&
                AGALRenderer.tone2CountFor(3) == 4 && AGALRenderer.tone2CountFor(7) == 6 &&
                AGALRenderer.tone2CountFor(6) == 20);
            var threw:Boolean = false;
            try
            {
                ToneMappingChunks.functionFor(5);
            }
            catch (err:ArgumentError)
            {
                threw = true;
            }
            this.check("C5 ToneMappingChunks refuses CustomToneMapping (5) with ArgumentError", threw);
            this.check("C6 ToneMappingChunks.apply(0, x) is the identity text",
                ToneMappingChunks.apply(0, "uColor") == "uColor");
            this.check("C7 ToneMappingChunks.apply(6, x) is the AgX call",
                ToneMappingChunks.apply(6, "uColor") == "AgXToneMapping( uColor )");
        }

        // ---- A. AGAL path: MeshBasicMaterial quad -> sRGB-encoded pixels ----
        private function runAgal():void
        {
            var agal:AGALRenderer = new AGALRenderer(_context);
            var scene:Scene = new Scene();
            var mat:MeshBasicMaterial = new MeshBasicMaterial();
            mat.color.setRGB(1, 1, 1);
            var quad:Mesh = new Mesh(new PlaneGeometry(2, 2), mat);
            quad.frustumCulled = false;
            scene.add(quad);
            var cam:OrthographicCamera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
            cam.position.set(0, 0, 2);
            cam.lookAt(0, 0, 0);

            var shot:BitmapData = new BitmapData(stage.stageWidth, stage.stageHeight, false, 0);
            var cx:int = shot.width >> 1;
            var cy:int = shot.height >> 1;

            var m:int;
            var e:int;
            var c:int;
            for (m = 0; m < MODES.length; m++)
            {
                var mode:int = int(MODES[m]);
                agal.toneMapping = mode;
                var maxDiff:int = 0;
                var worst:String = "";
                var samples:int = 0;
                for (e = 0; e < EXPOSURES.length; e++)
                {
                    var expo:Number = Number(EXPOSURES[e]);
                    agal.toneMappingExposure = expo;
                    for (c = 0; c < COLORS.length; c++)
                    {
                        var col:Array = COLORS[c];
                        var r:Number = Number(col[0]);
                        var g:Number = Number(col[1]);
                        var b:Number = Number(col[2]);
                        mat.color.setRGB(r, g, b);
                        _context.clear(0, 0, 0, 1);
                        agal.render(scene, cam);
                        _context.drawToBitmapData(shot);
                        var px:uint = shot.getPixel(cx, cy);
                        var ar:int = int((px >> 16) & 0xFF);
                        var ag:int = int((px >> 8) & 0xFF);
                        var ab:int = int(px & 0xFF);
                        var ref:Array = toneRef(mode, r, g, b, expo);
                        var er:int = int(Math.round(srgbEncode(Number(ref[0])) * 255));
                        var eg:int = int(Math.round(srgbEncode(Number(ref[1])) * 255));
                        var eb:int = int(Math.round(srgbEncode(Number(ref[2])) * 255));
                        var d:int = Math.max(Math.abs(ar - er), Math.max(Math.abs(ag - eg), Math.abs(ab - eb)));
                        if (d > maxDiff)
                        {
                            maxDiff = d;
                            worst = "(" + r + "," + g + "," + b + ")@" + expo + " got " + ar + "," + ag + "," + ab +
                                " want " + er + "," + eg + "," + eb;
                        }
                        samples++;
                    }
                }
                this.check("A " + String(MODE_NAMES[m]) + " (tone=" + mode + "): " + samples +
                    " pixels within " + AGAL_TOL + "/255 (max diff " + maxDiff + ")" +
                    (maxDiff > AGAL_TOL ? " worst " + worst : ""), maxDiff <= AGAL_TOL);
            }
            shot.dispose();

            // Setting a CustomToneMapping value normalises to NoToneMapping.
            agal.toneMapping = 5;
            this.check("A8 toneMapping = 5 (Custom) normalises to NoToneMapping", agal.toneMapping == AGALRenderer.NoToneMapping);
            agal.toneMapping = 42;
            this.check("A9 unknown toneMapping normalises to NoToneMapping", agal.toneMapping == AGALRenderer.NoToneMapping);
        }

        // ---- B. native path: ShaderMaterial + ToneMappingChunks.PARS --------
        private function runNative():void
        {
            var native:Object = NativeShaderRenderer(_renderer).context3DNative;
            var cam:OrthographicCamera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
            cam.position.set(0, 0, 2);
            cam.lookAt(0, 0, 0);
            var tex:Object = native["createTexture"](8, 8, "rgba32f", true);
            // (set per mode below: the readback range depends on the operator)

            var m:int;
            var e:int;
            var c:int;
            for (m = 0; m < MODES.length; m++)
            {
                var mode:int = int(MODES[m]);
                _packScale = (mode == 0 || mode == 1) ? 16.0 : 1.0;
                var mat:ShaderMaterial = new ShaderMaterial();
                mat.vertexShader = VS_QUAD;
                mat.fragmentShader =
                    "#version 300 es\n" +
                    "precision highp float;\n" +
                    "uniform vec3 uColor;\n" +
                    "out vec4 fragColor;\n" +
                    ToneMappingChunks.PARS +
                    "void main() { fragColor = vec4(" + ToneMappingChunks.apply(mode, "uColor") + ", 1.0); }\n";
                mat.toneMapped = false;

                var scene:Scene = new Scene();
                var quad:Mesh = new Mesh(new PlaneGeometry(2, 2), mat);
                quad.frustumCulled = false;
                scene.add(quad);

                var maxDiff:Number = 0;
                var worst:String = "";
                var samples:int = 0;
                for (e = 0; e < EXPOSURES.length; e++)
                {
                    var expo:Number = Number(EXPOSURES[e]);
                    for (c = 0; c < COLORS.length; c++)
                    {
                        var col:Array = COLORS[c];
                        var r:Number = Number(col[0]);
                        var g:Number = Number(col[1]);
                        var b:Number = Number(col[2]);
                        mat.setUniformValue("uColor", [r, g, b]);
                        mat.setUniformValue(ToneMappingChunks.EXPOSURE_UNIFORM, expo);

                        native["setRenderTargets"]([tex], null);
                        _context.clear(0, 0, 0, 1);
                        _renderer.render(scene, cam);
                        native["setBackBuffer"]();

                        var got:Array = this.readFloat3(native, tex, 4, 4);
                        var ref:Array = toneRef(mode, r, g, b, expo);
                        var d1:Number = Math.abs(Number(got[0]) - Number(ref[0]));
                        var d2:Number = Math.abs(Number(got[1]) - Number(ref[1]));
                        var d3:Number = Math.abs(Number(got[2]) - Number(ref[2]));
                        var d:Number = Math.max(d1, Math.max(d2, d3));
                        if (d > maxDiff)
                        {
                            maxDiff = d;
                            worst = "(" + r + "," + g + "," + b + ")@" + expo + " got " + got + " want " + ref;
                        }
                        samples++;
                    }
                }
                this.check("B " + String(MODE_NAMES[m]) + " (tone=" + mode + "): " + samples +
                    " texels within " + NATIVE_TOL + " of r187 (max diff " + maxDiff.toFixed(6) + ")" +
                    (maxDiff > NATIVE_TOL ? " worst " + worst : ""), maxDiff <= NATIVE_TOL);
            }
        }

        // Read one texel of a 32F RGBA target as linear floats through the 8-bit
        // back buffer (two packed draws: R+G, then B).
        private function readFloat3(native:Object, tex:Object, x:int, y:int):Array
        {
            _mPack.setUniformValue("uScale", _packScale);
            _mPack.setUniformValue("uSrc", tex);
            _mPack.setUniformValue("uTexel", [x, y]);
            _mPack.setUniformValue("uPair", 0);
            var p0:uint = this.blitPack(native);
            _mPack.setUniformValue("uPair", 1);
            var p1:uint = this.blitPack(native);
            _mPack.setUniformValue("uPair", 2);
            var p2:uint = this.blitPack(native);

            var hiR:int = int((p0 >> 16) & 0xFF);
            var loR:int = int((p0 >> 8) & 0xFF);
            var hiG:int = int((p1 >> 16) & 0xFF);
            var loG:int = int((p1 >> 8) & 0xFF);
            var hiB:int = int((p2 >> 16) & 0xFF);
            var loB:int = int((p2 >> 8) & 0xFF);
            var k:Number = _packScale / 255;
            return [(hiR + loR / 255) * k, (hiG + loG / 255) * k, (hiB + loB / 255) * k];
        }

        private var _shot:BitmapData;
        // Range the packed readback covers: 1 for the operators (their output is
        // 0..1), 16 for NoToneMapping / Linear, which pass HDR values through.
        private var _packScale:Number = 1.0;

        private function blitPack(native:Object):uint
        {
            native["setBackBuffer"]();
            _context.clear(0, 0, 0, 1);
            _quad.material = _mPack;
            NativeShaderRenderer(_renderer).drawNative(_quad, _mPack);
            _quad.material = _mBlank;
            if (_shot == null) _shot = new BitmapData(stage.stageWidth, stage.stageHeight, false, 0);
            _context.drawToBitmapData(_shot);
            return _shot.getPixel(_shot.width >> 1, _shot.height >> 1);
        }

        // ---- the independent r187 reference (double precision) ---------------
        private static function toneRef(mode:int, r:Number, g:Number, b:Number, expo:Number):Array
        {
            var c:Array = [r, g, b];
            var i:int;
            if (mode == 0)
            {
                return c;
            }
            if (mode == 1)
            {
                return [clamp01(expo * r), clamp01(expo * g), clamp01(expo * b)];
            }
            if (mode == 2)
            {
                c[0] *= expo; c[1] *= expo; c[2] *= expo;
                return [clamp01(c[0] / (1 + c[0])), clamp01(c[1] / (1 + c[1])), clamp01(c[2] / (1 + c[2]))];
            }
            if (mode == 3)
            {
                for (i = 0; i < 3; i++)
                {
                    var v:Number = Math.max(0, c[i] * expo - 0.004);
                    c[i] = Math.pow(v * (6.2 * v + 0.5) / (v * (6.2 * v + 1.7) + 0.06), 2.2);
                }
                return c;
            }
            if (mode == 4)
            {
                // GLSL mat3 columns, as in r187.
                var acesIn:Array = [[0.59719, 0.07600, 0.02840], [0.35458, 0.90834, 0.13383], [0.04823, 0.01566, 0.83777]];
                var acesOut:Array = [[1.60475, -0.10208, -0.00327], [-0.53108, 1.10813, -0.07276], [-0.07367, -0.00605, 1.07602]];
                c = mulCols(acesIn, [c[0] * expo / 0.6, c[1] * expo / 0.6, c[2] * expo / 0.6]);
                for (i = 0; i < 3; i++)
                {
                    var vv:Number = c[i];
                    var a:Number = vv * (vv + 0.0245786) - 0.000090537;
                    var bb:Number = vv * (0.983729 * vv + 0.4329510) + 0.238081;
                    c[i] = a / bb;
                }
                c = mulCols(acesOut, c);
                return [clamp01(c[0]), clamp01(c[1]), clamp01(c[2])];
            }
            if (mode == 6)
            {
                var srgbTo2020:Array = [[0.6274, 0.0691, 0.0164], [0.3293, 0.9195, 0.0880], [0.0433, 0.0113, 0.8956]];
                var inset:Array = [[0.856627153315983, 0.137318972929847, 0.11189821299995],
                                   [0.0951212405381588, 0.761241990602591, 0.0767994186031903],
                                   [0.0482516061458583, 0.101439036467562, 0.811302368396859]];
                var outset:Array = [[1.1271005818144368, -0.1413297634984383, -0.14132976349843826],
                                    [-0.11060664309660323, 1.157823702216272, -0.11060664309660294],
                                    [-0.016493938717834573, -0.016493938717834257, 1.2519364065950405]];
                var toSrgb:Array = [[1.6605, -0.1246, -0.0182], [-0.5876, 1.1329, -0.1006], [-0.0728, -0.0083, 1.1187]];
                c = mulCols(srgbTo2020, [c[0] * expo, c[1] * expo, c[2] * expo]);
                c = mulCols(inset, c);
                for (i = 0; i < 3; i++)
                {
                    var x:Number = Math.log(Math.max(c[i], 1e-10)) / Math.LN2;
                    x = (x - (-12.47393)) / (4.026069 - (-12.47393));
                    x = clamp01(x);
                    var x2:Number = x * x;
                    var x4:Number = x2 * x2;
                    c[i] = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
                }
                c = mulCols(outset, c);
                for (i = 0; i < 3; i++) c[i] = Math.pow(Math.max(0, c[i]), 2.2);
                c = mulCols(toSrgb, c);
                return [clamp01(c[0]), clamp01(c[1]), clamp01(c[2])];
            }
            if (mode == 7)
            {
                var start:Number = 0.8 - 0.04;
                var desat:Number = 0.15;
                c = [r * expo, g * expo, b * expo];
                var m:Number = Math.min(c[0], Math.min(c[1], c[2]));
                var off:Number = m < 0.08 ? m - 6.25 * m * m : 0.04;
                c = [c[0] - off, c[1] - off, c[2] - off];
                var peak:Number = Math.max(c[0], Math.max(c[1], c[2]));
                if (peak < start) return c;
                var dd:Number = 1 - start;
                var newPeak:Number = 1 - dd * dd / (peak + dd - start);
                c = [c[0] * newPeak / peak, c[1] * newPeak / peak, c[2] * newPeak / peak];
                var gg:Number = 1 - 1 / (desat * (peak - newPeak) + 1);
                return [c[0] + gg * (newPeak - c[0]), c[1] + gg * (newPeak - c[1]), c[2] + gg * (newPeak - c[2])];
            }
            return c;
        }

        // GLSL mat3(col0, col1, col2) * v
        private static function mulCols(m:Array, v:Array):Array
        {
            var out:Array = [0, 0, 0];
            for (var row:int = 0; row < 3; row++)
            {
                out[row] = Number(m[0][row]) * Number(v[0]) + Number(m[1][row]) * Number(v[1]) + Number(m[2][row]) * Number(v[2]);
            }
            return out;
        }

        // The AGAL path's sRGB OETF (AGALRenderer.srgbEncodeBlock):
        // sat(1.055 * pow(sat(x), 1/2.4) - 0.055).
        private static function srgbEncode(x:Number):Number
        {
            return clamp01(1.055 * Math.pow(clamp01(x), 1 / 2.4) - 0.055);
        }

        private static function clamp01(x:Number):Number
        {
            return x < 0 ? 0 : (x > 1 ? 1 : x);
        }

        private static function countInstr(src:String):int
        {
            var n:int = 0;
            for (var i:int = 0; i < src.length; i++)
            {
                if (src.charCodeAt(i) == 10) n++;
            }
            return n;
        }

        private function check(name:String, cond:Boolean):void
        {
            if (cond) { logLine("PASS " + name); return; }
            logLine("FAIL " + name);
            _failed++;
        }

        private function finish():void
        {
            if (_failed > 0) logLine("tonemap-m41 FAILED (" + _failed + " check(s))");
            try { NativeApplication.nativeApplication.exit(); } catch (e:Error) { }
        }
    }
}
