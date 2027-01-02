// CityNativeSet -- the mirrors CityNative.install() created, plus the one function
// that keeps them in step with the scene.
//
// WHY A MIRROR RATHER THAN A REWRITE. `City.setNight()` was written against
// `MeshStandardMaterial` long before this channel existed: it multiplies
// `emissiveIntensity` on every facade, ground and storefront and rewrites the lamp
// and crown colours. Those setters are the tuning history of the demo, so the
// native path must consume their output, not replace it. The mirror therefore holds
// a reference to the ORIGINAL material and copies its fields on every sync; the
// original stays the single source of truth and no existing call site changes.
//
// WHEN sync() RUNS. On anything that can change the picture: the clock, a preset, a
// glow toggle, the visibility knob. NOT per frame -- the camera moves every frame
// but the camera reaches the shader through the AUTO uniforms (`projectionMatrix`,
// `modelViewMatrix`, `modelMatrix`, `cameraPosition`), which the renderer uploads
// per draw. A per-frame sync would copy ~20 materials' worth of constants to say
// nothing new.
package shcity
{
    import flash.display3D.textures.TextureBase;
    import flash.utils.Dictionary;

    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.scenes.Fog;

    public class CityNativeSet
    {
        // The materials actually mounted on the meshes, in the order they were
        // mirrored. Public because the demo logs the count.
        public var materials:Vector.<ShaderMaterial> = new Vector.<ShaderMaterial>();
        private var _sources:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        // Parallel to `materials`: true for the curtain-wall bucket ("glass"). Only
        // those get the reflection probe; every other lit surface sees a wall-class
        // sheen it has no business carrying.
        private var _glass:Vector.<Boolean> = new Vector.<Boolean>();

        // ONE MIRROR PER SOURCE MATERIAL, not per mesh. The city happens to give every
        // mesh its own material, so this never mattered there -- but Traffic and Crowd
        // mount ONE shared material on 18 car meshes and one on the pedestrians. Without
        // dedup that is 20 extra native programs compiling the same HLSL, and 20 extra
        // uniform blocks to fill every frame.
        //
        // A Dictionary, NOT an Object: an Object coerces its keys to strings, so every
        // material would land in the single slot "[object Object]" and the whole city
        // would end up sharing one mirror. (Measured: install() reported 1 material.)
        private var _byStd:Dictionary = new Dictionary();

        // The environment probe: the sky dome's own bitmap, sampled with an
        // equirectangular lookup. It is the only source of indirect light this
        // demo has (no shadow map yet, no IBL bake), and it is what turns
        // metalness from a dead parameter into glass that reflects the sky and
        // asphalt that reads as wet. The demo assigns it once the dome exists.
        public var envMap:Texture = null;

        // The sun's shadow map, owned by CityShadow (an R32F render target). The
        // matrix is bias * lightVP, rewritten in place each frame; the biases come
        // from the light's shadow config so the panel and the AGAL-era tuning stay
        // the single source. shadowOn is false until the first pass renders.
        public var shadowMap:TextureBase = null;
        public var shadowMatrix:Vector.<Number> = null;
        public var shadowOn:Boolean = false;
        public var shadowBias:Number = -0.0012;
        public var shadowNormalBias:Number = 0.45;
        public var shadowTexel:Number = 1.0 / 2048;
        // DirectionalLightShadow.intensity (M42): the app copies it from the light
        // every frame; the shader mixes the PCF term toward 1 by it.
        public var shadowIntensity:Number = 1;
        // Curtain-wall reflection probe (CityProbe): four 256 px faces at an anchor
        // near the camera. probeOn gates the glass materials' uHasProbe; the probe
        // pass itself turns it off so glass does not sample the target it writes.
        public var probePx:TextureBase = null;
        public var probeNx:TextureBase = null;
        public var probePz:TextureBase = null;
        public var probeNz:TextureBase = null;
        public var probeOn:Boolean = false;
        public var probeStrength:Number = 1.0;

        // The tone-mapping operator (r187 numbering -- AGALRenderer /
        // ToneMappingChunks: 0 No, 1 Linear, 2 Reinhard, 3 Cineon, 4 ACES, 6 AgX,
        // 7 Neutral). CityNative.FS selects it with a uniform branch, so changing
        // it costs one uniform write per frame, not a program recompile.
        public var toneMode:int = 4;

        // Planar reflection (CityReflection): only the asphalt plane samples a
        // mirror-camera render of the scene; every other lit mirror keeps
        // uHasReflection = 0. The map and resolution are written by
        // setRoadReflection once per frame, around the reflection pass.
        public var reflectStrength:Number = 0.60;
        private var _road:ShaderMaterial = null;
        // Reflective mirrors (river-water + asphalt + wet-plaza) all receive the
        // planar mirror map; _water flags only the river surface's wave shader.
        private var _reflectors:Vector.<ShaderMaterial> = new Vector.<ShaderMaterial>();
        private var _water:Vector.<int> = new Vector.<int>();
        // Parallel to _reflectors (not materials) so reflect index never indexes _water.
        private var _refWater:Vector.<int> = new Vector.<int>();
        private var _upliftK:Vector.<Number> = new Vector.<Number>();
        private var _showK:Vector.<Number> = new Vector.<Number>();

        // Shanghai dynamic uniforms (written every frame in sync()).
        public var time:Number = 0;
        public var uplightOn:Number = 1.0;
        public var lightShow:Number = 0.0;
        public var fogLayerOn:Boolean = false;
        public var fogLayerBase:Number = 42;
        public var fogLayerTop:Number = 195;
        public var fogLayerDensity:Number = 0.55;
        public var fogLayerColor:Array = [0.72, 0.78, 0.84];
        public var rain:Number = 0.0;

        // Linear HDR + CSM/PCSS controls (driven by ShPost pipeline in Shanghai.as).
        public var hdrLinear:Boolean = false;
        public var ledHdrBoost:Number = 3.6;
        public var unlitHdrBoost:Number = 1.35;
        public var sunShadow:ShSunShadow = null;
        public var sunShadowOn:Boolean = false;

        // The unlit half: sky dome, billboards, lamp heads, subway mouths, crowns.
        // Kept apart from `materials` because `sync()` fills a different (smaller)
        // uniform set for them -- a lit mirror has twenty uniforms, an unlit one ten.
        public var basicMaterials:Vector.<ShaderMaterial> = new Vector.<ShaderMaterial>();
        private var _basicSources:Vector.<MeshBasicMaterial> = new Vector.<MeshBasicMaterial>();
        private var _byBasic:Dictionary = new Dictionary();

        // One scratch triple for the light vectors: `sync` runs on knob changes, and
        // allocating three Vectors per material per change is garbage the GC would
        // have to walk for no reason.
        private var _v:Vector.<Number> = new Vector.<Number>(3, false);

        public function get count():int { return materials.length + basicMaterials.length; }

        // Build the native mirror of one lit material. `null` only when the source
        // is missing, which cannot happen from install() but keeps the call site
        // total.
        public function mirror(std:MeshStandardMaterial, instanced:Boolean = false,
                               color:Boolean = false, rot:Boolean = false):ShaderMaterial
        {
            if (std == null) return null;
            var had:ShaderMaterial = _byStd[std] as ShaderMaterial;
            if (had != null) return had;
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = std.name;
            // E6 instancing: DynMesh repeats one unit box per instance and feeds the
            // transform through the per-instance streams (iXform / iSize).
            // Batch 23: color selects the per-instance-colour variant (iColor @5).
            // Batch 24: rot selects the per-instance quaternion variant (iRot @6).
            m.vertexShader = rot ? CityNative.VS_INSTANCED_COLOR_ROT
                                 : (color ? CityNative.VS_INSTANCED_COLOR
                                          : (instanced ? CityNative.VS_INSTANCED : CityNative.VS));
            m.fragmentShader = CityNative.FS;
            // Raster state is the source's: side (a leaf quad is DoubleSide), blend,
            // depth. `_applyMaterialState` in the base renderer reads these for a
            // ShaderMaterial exactly as it does for an AGAL one.
            m.side = std.side;
            m.transparent = std.transparent;
            m.blending = std.blending;
            m.depthTest = std.depthTest;
            m.depthWrite = std.depthWrite;
            m.opacity = std.opacity;
            m.alphaTest = std.alphaTest;
            m.fog = std.fog;
            // The shader does its own tone mapping and sRGB encode (that is what
            // makes it comparable to the AGAL tail); the flag stays true so a
            // future renderer-side post pass knows this material expects it.
            m.toneMapped = true;

            m.uniforms = {
                uColor:           { value: [1, 1, 1] },
                uOpacity:         { value: 1 },
                uEmissive:        { value: [0, 0, 0] },
                uEmissiveIntensity: { value: 0 },
                uRoughness:       { value: 1 },
                uMetalness:       { value: 0 },
                uAlphaTest:       { value: 0 },
                uHasMap:          { value: 0 },
                uHasEmissiveMap:  { value: 0 },
                uMap:             { value: null },
                uEmissiveMap:     { value: null },
                uSunDir:          { value: [0, 1, 0] },
                uSunColor:        { value: [0, 0, 0] },
                uFillDir:         { value: [0, 1, 0] },
                uFillColor:       { value: [0, 0, 0] },
                uAmbient:         { value: [0, 0, 0] },
                uFogOn:           { value: 0 },
                uFogColor:        { value: [0, 0, 0] },
                uFogNear:         { value: 1 },
                uFogFar:          { value: 1000 },
                toneMappingExposure: { value: 1 },
                uToneMode:        { value: 4 },
                uProbePx:         { value: null },
                uProbeNx:         { value: null },
                uProbePz:         { value: null },
                uProbeNz:         { value: null },
                uHasProbe:        { value: 0 },
                uProbeStrength:   { value: 1 },
                uEnvMap:          { value: null },
                uHasEnv:          { value: 0 },
                uEnvIntensity:    { value: 0 },
                uShadowMap:       { value: null },
                uShadowMatrix:    { value: new Vector.<Number>(16, false) },
                uShadowOn:        { value: 0 },
                uShadowBias:      { value: 0 },
                uShadowNormalBias: { value: 0 },
                uShadowTexel:     { value: 1.0 / 2048 },
                uShadowIntensity: { value: 1 },
                uReflectionMap:   { value: null },
                uHasReflection:   { value: 0 },
                uResolution:      { value: new Vector.<Number>(2, false) },
                uReflectStrength: { value: 0.45 },
                uReflectBlur:     { value: 0.0046 },
                uFxA:             { value: new Vector.<Number>(4, false) },
                uFxB:             { value: new Vector.<Number>(4, false) },
                uFxC:             { value: new Vector.<Number>(4, false) },
                uFogLayerColor:   { value: [0.72, 0.78, 0.84] },
                uHdrLinearOut: { value: 0 }, uLedHdrBoost: { value: 3.6 }
            };
            // Sampler mode from the TEXTURE, not from a guess: a road tiled across
            // 1.8 km needs repeat + a mip chain or it aliases into moire, while the
            // storefront strip is clamp-wrapped in T (its uv stays inside [0,1], so
            // repeat and clamp agree there and the mip chain still wins).
            var samplers:Object = {};
            var mapMode:String = CityNative.samplerModeFor(std.map);
            if (mapMode != "") samplers["uMap"] = mapMode;
            var emMode:String = CityNative.samplerModeFor(std.emissiveMap);
            if (emMode != "") samplers["uEmissiveMap"] = emMode;
            // Point-sampled float depth: the 3x3 PCF in the shader does the
            // softening, so the map itself must not bilinear-filter depths.
            samplers["uShadowMap"] = "clamp/nearest/none";
            // The reflection target is a colour image: bilinear is right (it is
            // already a blurry half-res mirror render, not a depth lookup).
            samplers["uReflectionMap"] = "clamp/linear/none";
            // The reflection probe faces: colour images, clamp-wrapped and bilinear
            // (a reflection on glass is soft; there is no texel-exact edge to keep).
            samplers["uProbePx"] = "clamp/linear/none";
            samplers["uProbeNx"] = "clamp/linear/none";
            samplers["uProbePz"] = "clamp/linear/none";
            samplers["uProbeNz"] = "clamp/linear/none";
            ShSunShadow.addSamplerSlots(samplers);
            m.samplers = samplers;
            ShSunShadow.addUniformSlots(m.uniforms);

            materials.push(m);
            _sources.push(std);
            var nm:String = std.name != null ? std.name : "";
            _glass.push(nm.indexOf("shdyn-") < 0 && (nm == "glass" || nm.indexOf("glass") >= 0 || nm.indexOf("curtain") >= 0));
            _byStd[std] = m;
            if (nm == "asphalt") _road = m;
            if (nm == "river-water" || nm == "asphalt" || nm == "wet-plaza") { _reflectors.push(m); _refWater.push(nm == "river-water" ? 1 : 0); }
            _water.push(nm == "river-water" ? 1 : 0);
            if (nm.indexOf("showled") >= 0) { _showK.push(2.0); _upliftK.push(0.0); }
            else if (nm.indexOf("bund") >= 0 || nm.indexOf("heritage") >= 0) { _showK.push(0.0); _upliftK.push(1.0); }
            else if (nm.indexOf("hero-glass") >= 0) { _showK.push(3.0); _upliftK.push(0.08); }
            else if (nm.indexOf("shdyn-") == 0) { _showK.push(0.0); _upliftK.push(0.0); }
            else if (nm == "glass" || nm.indexOf("glass") >= 0 || nm.indexOf("curtain") >= 0) { _showK.push(1.0); _upliftK.push(0.12); }
            else { _showK.push(0.0); _upliftK.push(0.06); }
            return m;
        }

        // Toggle the road's planar-reflection sampling. CityReflection calls this
        // with on=false before rendering the mirror pass (so the road does not sample
        // the very target it is drawing into -- a feedback loop) and on=true after,
        // handing back the map and the back-buffer resolution the screen-space lookup
        // divides gl_FragCoord by. The resolution is the BACK BUFFER's, not the
        // half-res target's: the lookup is a normalised [0,1] screen UV, so a smaller
        // target just samples blurrier, it does not shift the mapping.
        public function setRoadReflection(map:TextureBase, w:Number, h:Number, on:Boolean):void
        {
            for (var i:int = 0; i < _reflectors.length; i++)
            {
                var u:Object = _reflectors[i].uniforms;
                u["uReflectionMap"].value = map;
                u["uHasReflection"].value = on ? 1 : 0;
                u["uReflectStrength"].value = _refWater[i] == 1 ? 1.0 : reflectStrength;
                var res:Vector.<Number> = u["uResolution"].value as Vector.<Number>;
                res[0] = w;
                res[1] = h;
            }
        }

        // Toggle the reflection probe for the duration of the probe pass itself,
        // the same way setRoadReflection(on=false) keeps the road from reading the
        // target it writes. Writes the uniform values directly: the probe pass
        // renders BETWEEN two syncs, so a flag alone would only take effect next frame.
        public function setProbeEnabled(on:Boolean):void
        {
            probeOn = on;
            var n:int = _glass.length;
            for (var i:int = 0; i < n; i++)
            {
                if (_glass[i]) materials[i].uniforms["uHasProbe"].value = on ? 1 : 0;
            }
        }

        // Build the native mirror of one UNLIT material. Same contract as mirror():
        // hold the original, copy its fields, let the original stay the single source
        // of truth (City.setNight() recolours lamp heads and crowns through it).
        public function mirrorBasic(basic:MeshBasicMaterial, instanced:Boolean = false,
                                    color:Boolean = false, rot:Boolean = false):ShaderMaterial
        {
            if (basic == null) return null;
            var had:ShaderMaterial = _byBasic[basic] as ShaderMaterial;
            if (had != null) return had;

            var m:ShaderMaterial = new ShaderMaterial();
            m.name = basic.name;
            // Batch 20: an unlit mesh carrying the per-instance streams (the cobra
            // lens, the pedestrian globe) needs the instanced unlit vertex stage.
            // Batch 23: per-instance colour variant (iColor @5) for the traffic lamps.
            m.vertexShader = rot ? CityNative.UNLIT_INST_COLOR_ROT_VS
                                 : (color ? CityNative.UNLIT_INST_COLOR_VS
                                          : (instanced ? CityNative.UNLIT_INST_VS : CityNative.UNLIT_VS));
            m.fragmentShader = CityNative.UNLIT_FS;
            m.side = basic.side;
            m.transparent = basic.transparent;
            m.blending = basic.blending;
            m.depthTest = basic.depthTest;
            m.depthWrite = basic.depthWrite;
            m.opacity = basic.opacity;
            m.alphaTest = basic.alphaTest;
            m.fog = basic.fog;
            m.toneMapped = true;

            m.uniforms = {
                uColor:     { value: [1, 1, 1] },
                uOpacity:   { value: 1 },
                uAlphaTest: { value: 0 },
                uHasMap:    { value: 0 },
                uMap:       { value: null },
                uFogOn:     { value: 0 },
                uFogColor:  { value: [0, 0, 0] },
                uFogNear:   { value: 1 },
                uFogFar:    { value: 1000 },
                uHdrLinearOut: { value: 0 }, uUnlitHdrBoost: { value: 1.35 }
            };
            var samplers:Object = {};
            var mapMode:String = CityNative.samplerModeFor(basic.map);
            if (mapMode != "") samplers["uMap"] = mapMode;
            m.samplers = samplers;

            basicMaterials.push(m);
            _basicSources.push(basic);
            _byBasic[basic] = m;
            return m;
        }

        // How much of the environment probe a lit surface takes: roughness only.
        // Metalness is deliberately NOT a factor here. Raising a material's
        // metalness removes its Lambert diffuse (`albedo * (1 - metalness)`) and
        // pays it back through the probe, but our probe is a single unblurred sky
        // sample -- it cannot carry the energy a real IBL chain would, so a
        // metallic curtain wall just went dark (measured: whole-frame mean 46 -> 31
        // at metalness 0.55). Keeping metalness at 0 and weighting the probe by
        // roughness alone keeps the diffuse the lighting rig was tuned against and
        // adds the sky sheen on top.
        private function envIntensity(roughness:Number, metalness:Number):Number
        {
            var r:Number = roughness < 0.04 ? 0.04 : (roughness > 1 ? 1 : roughness);
            var gl:Number = 1 - r;
            return 0.06 + 0.94 * gl * gl;
        }

        // Copy the source materials and the lighting rig into every mirror.
        //
        // `exposure` is the RENDERER's toneMappingExposure and is passed STRAIGHT to
        // the kit `toneMappingExposure` uniform: every r187 operator in
        // ToneMappingChunks.PARS applies the exposure itself (ACES with its 1/0.6,
        // the others with a plain multiply), which is what the AGAL path does too.
        //
        // CALLED PER FRAME, so it allocates nothing: a uniform's value array is
        // rewritten in place. The fog range chases the camera (`SkyRig.setFocus`
        // retunes near/far from the preset's extent, and the walk mode moves the
        // focus every frame), so syncing only on knob changes would fog a street
        // shot with the aerial ranges.
        public function sync(sky:SkyRig, exposure:Number):void
        {
            var n:int = materials.length;
            if (n == 0) return;

            var sunDirX:Number = 0, sunDirY:Number = 1, sunDirZ:Number = 0;
            var sunR:Number = 0, sunG:Number = 0, sunB:Number = 0;
            var fillDirX:Number = 0, fillDirY:Number = 1, fillDirZ:Number = 0;
            var fillR:Number = 0, fillG:Number = 0, fillB:Number = 0;
            var ambR:Number = 0, ambG:Number = 0, ambB:Number = 0;
            var fogOn:int = 0;
            var fogR:Number = 0, fogG:Number = 0, fogB:Number = 0;
            var fogNear:Number = 1, fogFar:Number = 1000;

            if (sky != null)
            {
                sunDirX = sky.sunDirX;
                sunDirY = sky.sunDirY;
                sunDirZ = sky.sunDirZ;
                if (sky.sun != null)
                {
                    sunR = sky.sun.color.r * sky.sun.intensity;
                    sunG = sky.sun.color.g * sky.sun.intensity;
                    sunB = sky.sun.color.b * sky.sun.intensity;
                }
                if (sky.fill != null)
                {
                    // Toward the light, like the sun: position - target.
                    var fx:Number = sky.fill.position.x - sky.fill.target.position.x;
                    var fy:Number = sky.fill.position.y - sky.fill.target.position.y;
                    var fz:Number = sky.fill.position.z - sky.fill.target.position.z;
                    var fl:Number = Math.sqrt(fx * fx + fy * fy + fz * fz);
                    if (fl > 1e-6)
                    {
                        fillDirX = fx / fl; fillDirY = fy / fl; fillDirZ = fz / fl;
                    }
                    fillR = sky.fill.color.r * sky.fill.intensity;
                    fillG = sky.fill.color.g * sky.fill.intensity;
                    fillB = sky.fill.color.b * sky.fill.intensity;
                }
                if (sky.ambient != null)
                {
                    ambR = sky.ambient.color.r * sky.ambient.intensity;
                    ambG = sky.ambient.color.g * sky.ambient.intensity;
                    ambB = sky.ambient.color.b * sky.ambient.intensity;
                }
                var fog:Fog = sky.fog;
                if (fog != null && sky.fogOn)
                {
                    fogOn = 1;
                    fogR = fog.color.r; fogG = fog.color.g; fogB = fog.color.b;
                    fogNear = fog.near; fogFar = fog.far;
                }
            }
            var ex:Number = exposure;

            for (var i:int = 0; i < n; i++)
            {
                var m:ShaderMaterial = materials[i];
                var std:MeshStandardMaterial = _sources[i];
                var u:Object = m.uniforms;

                put3(u, "uColor", std.color.r, std.color.g, std.color.b);
                u["uOpacity"].value = std.opacity;
                put3(u, "uEmissive", std.emissive.r, std.emissive.g, std.emissive.b);
                u["uEmissiveIntensity"].value = std.emissiveIntensity;
                // three.js clamps roughness at the material level; the GGX alpha is
                // roughness^2, and a 0 would divide by zero in D_GGX.
                var r:Number = std.roughness;
                u["uRoughness"].value = r < 0.045 ? 0.045 : (r > 1 ? 1 : r);
                u["uMetalness"].value = std.metalness;
                u["uAlphaTest"].value = std.alphaTest;
                u["uHasMap"].value = std.map != null ? 1 : 0;
                u["uHasEmissiveMap"].value = std.emissiveMap != null ? 1 : 0;
                u["uMap"].value = std.map;
                // The dome texture is the environment probe. Intensity falls off
                // with roughness: a single unblurred sample stands in for a
                // prefiltered chain, so a mirror may use it fully while rough
                // asphalt only picks up a hint of sky.
                u["uEnvMap"].value = envMap;
                u["uHasEnv"].value = envMap != null ? 1 : 0;
                u["uEnvIntensity"].value = envIntensity(std.roughness, std.metalness);
                u["uEmissiveMap"].value = std.emissiveMap;
                // Shadow term. The matrix uniform takes the stable Vector reference
                // CityShadow rewrites in place, so this allocates nothing per frame.
                u["uShadowMap"].value = shadowMap;
                u["uShadowOn"].value = (shadowOn && !(sunShadowOn && sunShadow != null)) ? 1 : 0;
                u["uHdrLinearOut"].value = hdrLinear ? 1 : 0;
                u["uLedHdrBoost"].value = ledHdrBoost;
                if (sunShadow != null) sunShadow.fillUniforms(u, sunShadowOn);
                u["uShadowBias"].value = shadowBias;
                u["uShadowNormalBias"].value = shadowNormalBias;
                u["uShadowTexel"].value = shadowTexel;
                u["uShadowIntensity"].value = shadowIntensity;
                if (shadowMatrix != null) u["uShadowMatrix"].value = shadowMatrix;

                put3(u, "uSunDir", sunDirX, sunDirY, sunDirZ);
                put3(u, "uSunColor", sunR, sunG, sunB);
                put3(u, "uFillDir", fillDirX, fillDirY, fillDirZ);
                put3(u, "uFillColor", fillR, fillG, fillB);
                put3(u, "uAmbient", ambR, ambG, ambB);
                u["uFogOn"].value = fogOn;
                put3(u, "uFogColor", fogR, fogG, fogB);
                u["uFogNear"].value = fogNear;
                u["uFogFar"].value = fogFar;
                u["toneMappingExposure"].value = ex;
                u["uToneMode"].value = toneMode;
                u["uProbePx"].value = probePx;
                u["uProbeNx"].value = probeNx;
                u["uProbePz"].value = probePz;
                u["uProbeNz"].value = probeNz;
                u["uProbeStrength"].value = probeStrength;
                u["uHasProbe"].value = (probeOn && _glass[i]) ? 1 : 0;
                put4(u, "uFxA", time, _water[i], _upliftK[i] * uplightOn, _showK[i]);
                put4(u, "uFxB", lightShow, fogLayerOn ? 1 : 0, fogLayerBase, fogLayerTop);
                put4(u, "uFxC", fogLayerDensity, rain, 0, 0);
                put3(u, "uFogLayerColor", Number(fogLayerColor[0]), Number(fogLayerColor[1]), Number(fogLayerColor[2]));
            }

            // Unlit mirrors: colour, map, opacity, fog and the same exposure. No light
            // terms -- an unlit surface is emitted, not shaded.
            var bn:int = basicMaterials.length;
            for (var j:int = 0; j < bn; j++)
            {
                var bm:ShaderMaterial = basicMaterials[j];
                var bsrc:MeshBasicMaterial = _basicSources[j];
                var bu:Object = bm.uniforms;
                put3(bu, "uColor", bsrc.color.r, bsrc.color.g, bsrc.color.b);
                bu["uOpacity"].value = bsrc.opacity;
                bu["uAlphaTest"].value = bsrc.alphaTest;
                bu["uHasMap"].value = bsrc.map != null ? 1 : 0;
                bu["uMap"].value = bsrc.map;
                bu["uFogOn"].value = (bsrc.fog && fogOn != 0) ? 1 : 0;
                put3(bu, "uFogColor", fogR, fogG, fogB);
                bu["uFogNear"].value = fogNear;
                bu["uFogFar"].value = fogFar;
                bu["uHdrLinearOut"].value = hdrLinear ? 1 : 0;
                bu["uUnlitHdrBoost"].value = unlitHdrBoost;
                // No tone-mapping uniforms here: the unlit shader declares neither
                // toneMappingExposure nor uToneMode (the unlit pass is deliberately not
                // tone mapped). A uniform the compiler drops cannot be set --
                // as_shader_set_uniform_vec would throw ArgumentError 2008 on every frame).
            }
        }

        private function put4(u:Object, name:String, a:Number, b:Number, c:Number, d:Number):void
        {
            var slot:Object = u[name];
            var arr:Vector.<Number> = slot.value as Vector.<Number>;
            arr[0] = a; arr[1] = b; arr[2] = c; arr[3] = d;
        }

        // In-place write of a vec3-ish uniform. The slot is created by mirror(), so
        // the array always exists; the null branch only guards a hand-built set.
        private function put3(u:Object, name:String, a:Number, b:Number, c:Number):void
        {
            var slot:Object = u[name];
            var arr:Array = slot.value as Array;
            if (arr == null)
            {
                arr = [a, b, c];
                slot.value = arr;
                return;
            }
            arr[0] = a; arr[1] = b; arr[2] = c;
        }
    }
}