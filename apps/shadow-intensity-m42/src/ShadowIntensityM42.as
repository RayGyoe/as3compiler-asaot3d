// ShadowIntensityM42.as -- M42 (E③): DirectionalLightShadow.intensity on the
// AGAL path, checked by PIXELS against the linear blend three.js r187 defines
// (shadowmap_pars_fragment.glsl.js getShadow: `mix(1.0, shadow, shadowIntensity)`).
//
// three-api-design.md §48. Before M42 the field did not exist; the shadow factor
// went straight into the direct term, so a shadow could only be all or nothing.
//
// Scene: a top-down orthographic camera over a 40x40 ground plane, one hovering
// canopy box casting a shadow offset to the left of it, one ambient light and one
// shadow-casting directional light. Sampling:
//
//   L  lit ground pixel at the right edge of the frame (nothing overhangs it)
//   S  the darkest pixel of the frame at intensity 1 -- the shadow interior.
//      Only S's COORDINATE is looked up by the scan; every intensity reads that
//      same pixel again.
//
//   C. structural pins: default 1, writable, the intensity weight is the fc9.w
//      term of shadowFactorBlock, and the block lost one instruction (the
//      intensity lerp and the receiveShadow lerp folded into one).
//   S1. intensity 1: S is clearly darker than L.
//   S2. intensity 0: S equals L (the shadow is gone; same linear shading).
//   S3. intensity 0.5: S's LINEAR channels sit midway between intensity 1 and
//      intensity 0 (ambient untouched + half the key term) -- tolerance 0.02.
//   S4. receiveShadow = false at intensity 1: S equals L again (the gate still
//      works after the two lerps were merged).
//   S5. intensity 1.5: darker than intensity 1 (the weight is not clamped to 1;
//      r187 extrapolates).
//   S6. restoring receiveShadow = true and intensity 1 reproduces S1's pixel.
//
// Run (from asaot3d/):
//   node ../as3compiler/src/index.ts --air-app apps/shadow-intensity-m42/ShadowIntensityM42-app.xml \
//     --main-class ShadowIntensityM42 --as-class-path seam --as-class-path kit \
//     --features native-shader --extra-roots asaot.three.NativeShaderRenderer
//   apps/shadow-intensity-m42/ShadowIntensityM42.exe
package
{
    import flash.desktop.NativeApplication;
    import flash.display.BitmapData;

    import asaot.three.AGALRenderer;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.geometries.BoxGeometry;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.lights.AmbientLight;
    import asaot.three.lights.DirectionalLight;
    import asaot.three.lights.DirectionalLightShadow;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class ShadowIntensityM42 extends Stage3DApp
    {
        private static const LINEAR_TOL:Number = 0.02;

        private var _failed:int = 0;
        private var _frames:int = 0;
        private var _ran:Boolean = false;

        override protected function createScene():void
        {
            // The checks build and render their own scene (+ their own renderer)
            // in afterFrame; the app's own scene stays empty so the host loop
            // never draws anything on top of the measured frames.
            _scene = new Scene();
            _camera = new OrthographicCamera(-8, 8, 6, -6, 0.1, 100);
            _camera.position.set(0, 20, 0.01);
            _camera.lookAt(0, 0, 0);
        }

        override protected function afterFrame(elapsedMs:Number):void
        {
            _frames++;
            if (_ran || _frames < 2) return;
            _ran = true;
            this.checkStructure();
            this.runPixels();
            if (_failed == 0) logLine("shadow-intensity-m42 OK: intensity 1/0.5/0/1.5 + receiveShadow=false on one shadow pixel");
            try { NativeApplication.nativeApplication.exit(); } catch (e:Error) { }
        }

        // ---- C. structure ------------------------------------------------
        private function checkStructure():void
        {
            var s:DirectionalLightShadow = new DirectionalLightShadow();
            this.check("C1 DirectionalLightShadow.intensity defaults to 1", s.intensity == 1);
            s.intensity = 0.25;
            this.check("C2 intensity is writable", s.intensity == 0.25);

            var block:String = AGALRenderer.shadowFactorBlock('ft9', 'fc9', 'fc24', 'v5',
                                                              'ft9', 'ft10', 'ft13', 'ft11', 'ft12', 4);
            var nw:int = 0;
            var at:int = block.indexOf("fc9.wwww");
            while (at >= 0) { nw++; at = block.indexOf("fc9.wwww", at + 1); }
            this.check("C3 the intensity weight is emitted once (fc9.w)", nw == 1);
            var lines:int = 0;
            for (var i:int = 0; i < block.length; i++) if (block.charCodeAt(i) == 10) lines++;
            this.check("C4 shadowFactorBlock is 6 instr per tap + 21 fixed (" + lines + ")",
                lines == AGALRenderer.PCF_TAPS * 6 + 21);
        }

        // ---- S. pixels -----------------------------------------------------
        private function runPixels():void
        {
            var agal:AGALRenderer = new AGALRenderer(_context);

            var groundMat:MeshStandardMaterial = new MeshStandardMaterial();
            groundMat.color.setHex(0x9aa0a8);
            groundMat.roughness = 0.95;
            groundMat.metalness = 0.0;
            var ground:Mesh = new Mesh(new PlaneGeometry(40, 40), groundMat);
            ground.rotation.x = -1.5707963267948966;
            ground.receiveShadow = true;

            var canopyMat:MeshStandardMaterial = new MeshStandardMaterial();
            canopyMat.color.setHex(0x3c4654);
            canopyMat.roughness = 0.8;
            canopyMat.metalness = 0.0;
            var canopy:Mesh = new Mesh(new BoxGeometry(5, 0.2, 5), canopyMat);
            canopy.position.set(-2.2, 4.0, 0.0);
            canopy.castShadow = true;
            canopy.receiveShadow = false;

            var ambient:AmbientLight = new AmbientLight(0x6a7284, 0.4);

            var key:DirectionalLight = new DirectionalLight(0xffffff, 3.0);
            key.position.set(3, 10, 0);
            key.castShadow = true;
            key.shadow.radius = 1;
            key.shadow.normalBias = 0.02;
            key.shadow.bias = -0.001;
            key.shadow.camera.left = -12;
            key.shadow.camera.right = 12;
            key.shadow.camera.top = 12;
            key.shadow.camera.bottom = -12;
            key.shadow.camera.near = 0.5;
            key.shadow.camera.far = 40;
            key.shadow.camera.updateProjectionMatrix();

            var scene:Scene = new Scene();
            scene.add(ground);
            scene.add(canopy);
            scene.add(ambient);
            scene.add(key);
            scene.add(key.target);

            var cam:OrthographicCamera = new OrthographicCamera(-8, 8, 6, -6, 0.1, 100);
            cam.position.set(0, 20, 0.01);
            cam.lookAt(0, 0, 0);

            var w:int = stage.stageWidth;
            var h:int = stage.stageHeight;
            var shot:BitmapData = new BitmapData(w, h, false, 0);
            // Lit ground sample: the right edge of the frame -- the canopy sits to
            // the left and its shadow falls further left, so nothing covers it.
            var litX:int = int(w * 0.88);
            var litY:int = h >> 1;

            // Warm-up: the very first AGAL frame of a fresh renderer comes back
            // unlit (the shadow pass / constant state is not settled yet), so
            // render one frame and throw it away before measuring anything.
            this.shoot(agal, scene, cam, shot, 0, 0);

            // S1: intensity 1 -> find the darkest pixel of the frame (shadow interior).
            key.shadow.intensity = 1;
            var pLit1:uint = this.shoot(agal, scene, cam, shot, litX, litY);
            var scan:Array = this.darkest(shot);
            var shX:int = int(scan[0]);
            var shY:int = int(scan[1]);
            var pShad1:uint = shot.getPixel(shX, shY);
            var lumLit:Number = lum(pLit1);
            var lumShad:Number = lum(pShad1);
            this.check("S1 intensity 1: shadow pixel (" + shX + "," + shY + ") is clearly darker than lit (" +
                Math.round(lumShad * 10) / 10 + " vs " + Math.round(lumLit * 10) / 10 + ")",
                shX != litX && shY != litY && lumLit - lumShad > 20);

            // S2: intensity 0 -> the shadow is gone: the same pixel is the lit ground.
            key.shadow.intensity = 0;
            var pZero:uint = this.shoot(agal, scene, cam, shot, shX, shY);
            var pLitZero:uint = shot.getPixel(litX, litY);
            this.check("S2 intensity 0: shadow pixel equals lit ground (S=" + hex(pZero) + " L=" + hex(pLitZero) + ")",
                maxChanDiff(pZero, pLitZero) <= 1);

            // S3: intensity 0.5 -> linear channels midway between 0 and 1.
            key.shadow.intensity = 0.5;
            var pHalf:uint = this.shoot(agal, scene, cam, shot, shX, shY);
            var worstMid:Number = 0;
            for (var c:int = 0; c < 3; c++)
            {
                var v1:Number = srgbToLinear(chan(pZero, c));
                var v0:Number = srgbToLinear(chan(pHalf, c));
                var vh:Number = srgbToLinear(chan(pShad1, c));
                var d:Number = Math.abs(v0 - 0.5 * (v1 + vh));
                if (d > worstMid) worstMid = d;
            }
            this.check("S3 intensity 0.5: linear channels midway between intensity 0 and 1 (worst " +
                Math.round(worstMid * 10000) / 10000 + " <= " + LINEAR_TOL + ")",
                worstMid <= LINEAR_TOL && lum(pHalf) > lum(pShad1) && lum(pHalf) < lum(pZero) + 1);

            // S4: receiveShadow = false still wins at intensity 1 (folded lerp).
            key.shadow.intensity = 1;
            ground.receiveShadow = false;
            var pRecvOff:uint = this.shoot(agal, scene, cam, shot, shX, shY);
            var pLitRecvOff:uint = shot.getPixel(litX, litY);
            this.check("S4 receiveShadow=false at intensity 1: shadow pixel equals lit ground (" +
                hex(pRecvOff) + " vs " + hex(pLitRecvOff) + ")",
                maxChanDiff(pRecvOff, pLitRecvOff) <= 1);

            // S5: intensity 1.5 is darker than 1 (the weight is not clamped).
            ground.receiveShadow = true;
            key.shadow.intensity = 1.5;
            var pOver:uint = this.shoot(agal, scene, cam, shot, shX, shY);
            this.check("S5 intensity 1.5: darker than intensity 1 (" + hex(pOver) + " <= " + hex(pShad1) + ")",
                lum(pOver) < lum(pShad1) - 0.5);

            // S6: back to intensity 1 / receiveShadow true reproduces S1's pixel.
            key.shadow.intensity = 1;
            var pBack:uint = this.shoot(agal, scene, cam, shot, shX, shY);
            this.check("S6 restoring intensity 1 reproduces S1's pixel (" + hex(pBack) + " vs " + hex(pShad1) + ")",
                pBack == pShad1);

            shot.dispose();
        }

        // Render one frame with the AGAL renderer and return the pixel (px,py).
        private function shoot(agal:AGALRenderer, scene:Scene, cam:OrthographicCamera,
                               shot:BitmapData, px:int, py:int):uint
        {
            _context.clear(0, 0, 0, 1);
            agal.render(scene, cam);
            _context.drawToBitmapData(shot);
            return shot.getPixel(px, py);
        }

        // Scan the shot for the darkest pixel (returns [x, y]).
        private function darkest(shot:BitmapData):Array
        {
            var w:int = shot.width;
            var h:int = shot.height;
            var best:int = -1;
            var bx:int = 0;
            var by:int = 0;
            var y:int;
            var x:int;
            for (y = 0; y < h; y += 2)
            {
                for (x = 0; x < w; x += 2)
                {
                    var l:int = lum(shot.getPixel(x, y));
                    if (best < 0 || l < best) { best = l; bx = x; by = y; }
                }
            }
            return [bx, by];
        }

        private static function lum(c:uint):Number
        {
            return 0.2126 * ((c >> 16) & 0xFF) + 0.7152 * ((c >> 8) & 0xFF) + 0.0722 * (c & 0xFF);
        }

        private static function chan(c:uint, i:int):int
        {
            return (c >> (16 - 8 * i)) & 0xFF;
        }

        private static function maxChanDiff(a:uint, b:uint):int
        {
            var d:int = 0;
            for (var i:int = 0; i < 3; i++)
            {
                var e:int = Math.abs(chan(a, i) - chan(b, i));
                if (e > d) d = e;
            }
            return d;
        }

        private static function hex(c:uint):String
        {
            return ((c >> 16) & 0xFF) + "," + ((c >> 8) & 0xFF) + "," + (c & 0xFF);
        }

        // sRGB EOTF: the inverse of the renderer's output encode
        // sat(1.055 * pow(c, 1/2.4) - 0.055) (AGALRenderer.srgbEncodeBlock).
        private static function srgbToLinear(code:int):Number
        {
            var c:Number = code / 255;
            if (c <= 0.04045) return c / 12.92;
            return Math.pow((c + 0.055) / 1.055, 2.4);
        }

        private function check(name:String, cond:Boolean):void
        {
            if (cond) { logLine("PASS " + name); return; }
            logLine("FAIL " + name);
            _failed++;
        }
    }
}
