// asaot.three.NativeShaderRenderer -- the E6 renderer backend.
//
// It is AGALRenderer with ONE overridden extension point: a mesh whose material is
// a ShaderMaterial is drawn through Context3DNative, where the author's GLSL ES
// 3.00 runs as written. Everything else in the engine -- the scene walk, lights,
// shadows, sorting, line/basic/standard materials, fog, background -- is the base
// class, untouched. That is deliberate: a second renderer that re-implemented the
// walk would drift from the AGAL path one scene at a time, and the two backends
// would stop being comparable.
//
// WHY EVERY flash.display3D.NATIVE MEMBER IS TYPED `Object` AND CALLED WITH
// BRACKETS. Under `adl` there is no Context3DNative class. A field typed
// `Context3DNative` is a compile error at mxmlc (#1046, type position); a
// `new Context3DNative(...)` expression compiles but throws #1065 at run time --
// and this build has to survive being compiled by BOTH compilers, because the demos
// build with `./build.sh air` as their AIR reference. So the class is resolved once
// by name and every call goes through bracket access (typed `*`). This is the same
// technique AGALRenderer.translatorClass() uses for AGALTranslator, and it costs
// exactly one cast per call. Note that the file therefore contains NO
// `import flash.display3D.Context3DNative;` either: an unused import is harmless,
// but writing it would suggest the type is usable here, which is precisely the
// mistake this comment exists to prevent.
//
// THREE.js PARITY: WHICH UNIFORMS ARE FREE. three.js hands every ShaderMaterial the
// same default uniforms without the author declaring them -- projectionMatrix,
// modelViewMatrix, modelMatrix, normalMatrix, cameraPosition, viewMatrix,
// isOrthographic. They are supplied here too (see AUTO_UNIFORMS), except
// normalMatrix / isOrthographic, which need a mat3 upload the channel does not have
// yet; a shader that declares one gets the backend's #2008 "not reflected" error
// rather than a silently zeroed matrix.
//
// ATTRIBUTE BINDING. SPIRV-Cross numbers attributes by their reflected location,
// and we bind the geometry's position/normal/uv/color onto those slots by name
// (ALIASES), falling back to declaration order (0=position, 1=normal, 2=uv, 3=color)
// for an author who used `aFoo`-style names. A custom attribute the geometry does
// not carry is left unbound and the draw proceeds -- the shader reads zeros, which
// is what an unbound Stage3D stream does too -- but the first occurrence is
// reported once with the name, because "my vertex animation does nothing" is
// otherwise indistinguishable from a math bug.
package asaot.three
{
    import flash.display.BitmapData;
    import flash.display3D.Context3D;
    import flash.display3D.Context3DTextureFormat;
    import flash.display3D.Context3DVertexBufferFormat;
    import flash.display3D.IndexBuffer3D;
    import flash.display3D.VertexBuffer3D;
    import flash.display3D.textures.TextureBase;
    import flash.utils.ByteArray;
    import flash.utils.Dictionary;
    import flash.utils.getDefinitionByName;

    import asaot.three.cameras.Camera;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.InstancedBufferGeometry;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class NativeShaderRenderer extends AGALRenderer
    {
        // Uniform names three.js supplies for free (WebGLRenderer's
        // getUniforms / programCache). Kept as a lookup so the per-draw loop can
        // skip an author override of the same name instead of fighting it.
        public static const AUTO_UNIFORMS:Array = [
            "projectionMatrix", "modelViewMatrix", "modelMatrix", "viewMatrix", "cameraPosition"
        ];

        // Reflected attribute name -> geometry attribute name. Only the four the
        // engine's BufferGeometry is guaranteed to carry.
        private static const ALIASES:Object = {
            position: "position", aPos: "position", aPosition: "position", aVertex: "position",
            normal: "normal", aNormal: "normal", aNormalDir: "normal",
            uv: "uv", aUV: "uv", aUv: "uv", aTexCoord: "uv", aTextureCoord: "uv",
            color: "color", aColor: "color"
        };

        // Declaration-order fallback for a name not in ALIASES.
        private static const BY_LOCATION:Array = ["position", "normal", "uv", "color"];

        private var _native:Object = null;                  // the Context3DNative instance
        private var _programs:Dictionary = null;            // ShaderMaterial -> entry Object
        private var _meshes:Dictionary = null;              // Mesh -> buffer entry Object
        private var _textures:Dictionary = null;            // asaot Texture -> flash TextureBase
        private var _warned:Dictionary = null;              // String -> true (report once per key)
        private var _attrCache:Dictionary = null;           // BufferGeometry -> { name -> {buffer,version,count} }
        // What this context ACTUALLY has installed per (stage, unit), keyed by
        // `stage * 32 + unit`. The sampler state is context state, not draw state: once
        // "fragment unit 3 = clamp/linear/none" is installed it stays installed until
        // somebody writes that slot. Re-sending it on every draw is pure cost -- and
        // measured cost at that: a 72-pass FFT frame issued ~150 redundant
        // setSamplerStateAtStage calls, each a dynamic AS3->native call carrying three
        // string arguments, which was ~13 ms of an 19 ms frame (the demo ran at 33 fps
        // with one core pegged while the same pass count costs Chrome a few ms).
        //
        // WHY A CACHE IS SAFE. Every writer of this state is either this method or
        // Context3D.setProgram (the AGAL path re-applies its `tex` flags in the runtime),
        // and AGALRenderer invalidates this table at each of those binds. So the table
        // is only ever stale if something writes a unit behind both paths' backs.
        // An Array, not an Object: indexed by the int key, an Object goes
        // through as_dyn_get(obj, as_str_from_int(key)), which allocated two
        // strings per sampler state per draw (measured: 546 strings a frame).
        private var _samplerInstalled:Array = null;

        // Parsed sampler mode token -> [wrapMode, filterMode, mipMode, state].
        // The modes are the material's own declared strings (a handful of
        // constants), parsed once instead of split("/") on every draw -- the
        // split allocated an Array + its data buffer + four strings per call.
        private var _modeCache:Dictionary = null;

        // Shared 1-element int vector for UK_INTS scalar uploads. Native channel
        // uploads copy the value synchronously (setUniformInts), so one scratch
        // buffer serves every uniform. Before: new Vector.<int>(1) per int
        // uniform per draw (measured: 668 vectors + 1266 push-grow buffers a frame).
        private var _iv1:Vector.<int> = null;

        // Every native entry point this backend calls, resolved ONCE.
        //
        // WHY THESE ARE FIELDS AND NOT `_native["name"](...)`. A bracket call on an
        // Object-typed receiver is a dynamic call: the runtime walks the instance's
        // method table by name to find the function, then invokes it. Measured on
        // this machine (arm64, -O2): 25 us per such call, versus under 0.5 us once
        // the function value is held in a field. A draw makes six of them (useProgram,
        // bindTexture, the uniform setters, drawTriangles), which is why one 256x256
        // FFT pass cost ~200 us of CPU while the Metal encode inside it measured
        // 10 us -- 72 passes a frame put ~14 ms of pure dispatch into a 19 ms frame.
        //
        // The values are FROZEN at construction. That is correct because they are
        // methods of exactly one Context3DNative instance, whose method set never
        // changes; nothing here rebinds _native to a different object.
        private var _fnUseProgram:Function = null;
        private var _fnUploadProgram:Function = null;
        private var _fnBindTexture:Function = null;
        private var _fnDrawTriangles:Function = null;
        // E6 instancing: drawTrianglesInstanced + setVertexDivisor, frozen the same way.
        private var _fnDrawInst:Function = null;
        private var _fnSetDivisor:Function = null;
        // Step rate currently installed on each stream (0 = per vertex, 1 = per
        // instance). STATIC on purpose: the divisor is GPU-context state and one
        // context feeds three renderers (base, shadow, reflection). A per-renderer
        // table would think slot 3 is still 0 while the other pass left it at 1,
        // and skip the reset -- the next colour stream at slot 3 would then advance
        // once per INSTANCE.
        private static var _divState:Array = [0, 0, 0, 0, 0, 0, 0, 0];
        // Streams this native channel currently leaves bound on the shared Context3D
        // (static for the same reason as _divState: base/shadow/reflection renderers
        // all feed one GPU context).
        private static var _boundMask:int = 0;
        private var _fnSetSamplerState:Function = null;
        private var _fnU1f:Function = null;
        private var _fnU2f:Function = null;
        private var _fnU3f:Function = null;
        private var _fnU4f:Function = null;
        private var _fnUInts:Function = null;
        private var _fnUFloats:Function = null;
        private var _fnUMatrix4:Function = null;
        private var _fnSetBlock:Function = null;
        // Scratch matrix for modelViewMatrix. NOT the base class's `_mvp`: that one
        // is reused later in the frame by the AGAL path, and a native draw that
        // scribbled on it would corrupt the next standard draw.
        private var _modelViewM:Matrix4 = null;
        // Scratch vec3 for cameraPosition. The old path built a fresh [x,y,z] array AND a
        // Vector.<Number> (through _toNumbers) per draw -- two GC allocations per mesh per
        // frame for a uniform almost every lit shader declares.
        private var _camPosV:Vector.<Number> = null;

        public function NativeShaderRenderer(context:Context3D)
        {
            super(context);
            var cls:Class = Class(getDefinitionByName(RendererFactory.NATIVE_CONTEXT));
            // Built through the class's named factory, not `new cls(context)`:
            // in this runtime a built-in is deliberately NOT constructible through
            // a Class value (#1063 -- the registry wires no uniform ctor for one),
            // and `fromContext` says what the constructor cannot, namely that the
            // native channel is bound to exactly ONE Context3D. Passing the same
            // context matters: a second Context3DNative would own a second back
            // buffer and draw into a surface nobody presents.
            _native = cls["fromContext"](context);
            _programs = new Dictionary();
            _meshes = new Dictionary();
            _textures = new Dictionary();
            _warned = new Dictionary();
            _modeCache = new Dictionary();
            _modelViewM = new Matrix4();
            _camPosV = new Vector.<Number>(3, false);
            _iv1 = new Vector.<int>(1, false);
            _samplerInstalled = [];
            _fnUseProgram = _native["useProgram"];
            _fnUploadProgram = _native["uploadProgram"];
            _fnBindTexture = _native["bindTexture"];
            _fnDrawTriangles = _native["drawTriangles"];
            _fnDrawInst = _native["drawTrianglesInstanced"];
            _fnSetDivisor = _native["setVertexDivisor"];
            _fnSetSamplerState = _native["setSamplerStateAtStage"];
            _fnU1f = _native["setUniform1f"];
            _fnU2f = _native["setUniform2f"];
            _fnU3f = _native["setUniform3f"];
            _fnU4f = _native["setUniform4f"];
            _fnUInts = _native["setUniformInts"];
            _fnUFloats = _native["setUniformFloats"];
            _fnUMatrix4 = _native["setUniformMatrix4"];
            _fnSetBlock = _native["setUniformBlock"];
        }

        // Answers the question a demo asks when it wants to print its backend.
        public function get context3DNative():Object
        {
            return _native;
        }

        // Draw one mesh through the native channel, WITHOUT a scene walk.
        //
        // Exists for the caller that owns its render target (M7's FFT passes: bind
        // two float attachments, draw a full-screen quad, repeat 16 times). Those
        // passes have no Scene and no frustum, so `render()` cannot express them --
        // but they still must go through the SAME code the scene walk uses, or the
        // pass path and the mesh path would drift on uniform/attribute binding.
        // The caller is responsible for the target (setRenderTargets/setBackBuffer)
        // and for `_camera` being current, which any preceding render() provides.
        public function drawNative(mesh:Mesh, material:ShaderMaterial):void
        {
            this._drawShaderMaterial(mesh, material);
        }

        // Offscreen native passes (deferred G-buffer / lighting / forward on a shared
        // depth attachment, shadow/probe passes) draw through drawNative without a
        // preceding full render(). drawNative auto-uniforms need _camera current;
        // this sets it explicitly without drawing or touching render targets.
        public function setDrawCamera(camera:Camera):void
        {
            this._camera = camera;
        }

        // ------------------------------------------------------------------
        // The one overridden step.
        // ------------------------------------------------------------------
        override protected function _drawShaderMaterial(mesh:Mesh, material:ShaderMaterial):void
        {

            if (material.lights)
            {
                this._warn("lights", "ShaderMaterial.lights = true is not implemented by the native " +
                    "backend: no engine lighting uniforms are injected, the draw is unlit");
            }

            var entry:Object = this._ensureProgram(material);
            if (entry == null || entry["dead"] == true) return;   // reported once already

            var program:Object = entry["program"];
            var plan:NativeUniformPlan = this._planFor(entry, material);
            _fnUseProgram(program);
            this._applySamplerStates(entry, material);

            this._uploadAutoUniforms(plan, mesh, program);
            this._uploadAuthorUniforms(plan, program);
            this._uploadBlocks(entry, program);

            var buffers:Object = this._ensureBuffers(mesh);
            if (buffers == null) return;                     // geometry without position

            this._bindAttributes(entry, buffers, mesh);
            // E6 instancing: _bindAttributes sets buffers["inst"] to the instance
            // count when the geometry carries a per-instance attribute
            // (BufferAttribute.divisor > 0), 0 otherwise.
            var inst:int = int(buffers["inst"]);
            if (inst > 0) _fnDrawInst(program, buffers["ibo"], 0, -1, inst);
            else _fnDrawTriangles(program, buffers["ibo"], 0, -1);
        }

        // ------------------------------------------------------------------
        // Sampler state
        // ------------------------------------------------------------------
        // three.js puts wrap/filter on the TEXTURE; a render target obtained from
        // Context3DNative.createTexture is a bare TextureBase with nowhere to put them.
        // So the material carries the table instead: `samplers: { uDisp0: 'repeat',
        // uSlope1: 'repeat' }`, i.e. only the names that need something other than the
        // clamp/linear/no-mip default.
        //
        // WHY THIS MATTERS. Without it a native sampler gets clamp-to-edge and
        // MTLMipFilterNotMipmapped (stage3d_glue s3d_native_bind_texture), so a
        // textureLod(uSlope0, uv, 8.0) -- how a mean-square-slope average is read --
        // silently returns level 0 and an ocean tile cannot repeat at all. Both are
        // invisible in a screenshot and fatal to the model, so the state is applied
        // from the reflection's own unit numbers instead of guessed.
        //
        // STATE IS PER (STAGE, UNIT), not per unit: SPIRV-Cross numbers samplers per
        // stage, so an ocean surface has repeat-wrapped displacement atlases at vertex
        // unit 0..2 and a clamp-wrapped screen texture at fragment unit 0. Those are
        // different Metal samplers that merely share a number, so each is configured on
        // its own stage instead of forcing one mode onto both.
        // Called by AGALRenderer whenever an AGAL program is bound: the runtime applies
        // that program's `tex` flags to the per-unit sampler state, so whatever this
        // table remembers about those slots is no longer true. Cheap (it is one object
        // literal), and it runs once per AGAL draw, not per native one.
        override protected function invalidateSamplerCache():void
        {
            _samplerInstalled = [];
        }

        private function _applySamplerStates(entry:Object, material:ShaderMaterial):void
        {
            var namesArr:Array = entry["texNames"];
            if (namesArr == null) return;
            var declared:Object = material.samplers;
            var slotsArr:Array = entry["texSlots"];
            var stagesArr:Array = entry["texStages"];
            var n:int = namesArr.length;
            for (var i:int = 0; i < n; i++)
            {
                var sname:String = namesArr[i];
                var mode:String = declared != null && declared[sname] != null ? String(declared[sname]) : "";
                var stage:int = stagesArr[i];
                var unit:int = slotsArr[i];
                // One canonical token per state, so the comparison is a string identity
                // check rather than three branches.
                //
                // THREE SHORTHANDS, ONE GENERAL FORM. "repeat" and "repeat-nearest" are
                // the two the ocean shaders use; a texture that asks for anything else
                // -- clamp-wrapped WITH a mip chain, a nearest-minified strip without
                // one -- cannot be expressed by either, and reading the absent token as
                // "clamp/linear/no-mip" silently turns its mip filter off (visible as
                // moire) or, worse, leaves a mip filter on a chain-less texture, which
                // makes the backend DROP the draw (AIR's own rule). So the general form
                // is `wrap/filter/mip`, e.g. "clamp/linear/linear", and it comes from
                // the Texture's own fields.
                var parsed:Array = _modeCache[mode];
                if (parsed == null)
                {
                    parsed = parseSamplerMode(mode);
                    _modeCache[mode] = parsed;
                }
                var key:int = stage * 32 + unit;
                var state:String = parsed[3];
                if (_samplerInstalled[key] == state) continue;
                _samplerInstalled[key] = state;
                _fnSetSamplerState(stage, unit, parsed[0], parsed[1], parsed[2]);
            }
        }

        // One parsed sampler-mode token: [wrapMode, filterMode, mipMode, state].
        // Runs ONCE per distinct mode string (cached in _modeCache); the draw path
        // only reads the four strings.
        private static function parseSamplerMode(mode:String):Array
        {
            var wrapMode:String = "clamp";
            var filterMode:String = "linear";
            var mipMode:String = "none";
            var state:String;
            if (mode.indexOf("/") > 0) {
                var parts:Array = mode.split("/");
                wrapMode = String(parts[0]);
                filterMode = String(parts[1]);
                mipMode = String(parts[2]);
                state = mode;
            } else if (mode == "repeat") {
                wrapMode = "repeat"; filterMode = "linear"; mipMode = "linear";
                state = "repeat";
            } else if (mode == "repeat-nearest") {
                wrapMode = "repeat"; filterMode = "nearest"; mipMode = "nearest";
                state = "repeat-nearest";
            } else {
                state = "clamp";
            }
            return [wrapMode, filterMode, mipMode, state];
        }

        // Debug aid: the reflected binding table of a material's program, one line per
        // binding. Kept because "the uniform is 0" and "the program never declared it"
        // are indistinguishable from outside, and this answers it in one log line.
        public function describeProgram(material:ShaderMaterial):String
        {
            var entry:Object = _ensureProgram(material);
            if (entry == null) return "(no program)";
            var p:Object = entry["program"];
            if (p == null) return "(no program object)";
            // A dead program draws nothing and says nothing: the compile log is the only
            // way to tell "the shader is wrong" apart from "the pass never ran".
            if (p["ok"] != true) return "(COMPILE FAILED) " + p["infoLog"];
            if (p["bindingNames"] == null) return "(no reflection)";
            var names:Array = p["bindingNames"];
            var kinds:Array = p["bindingKinds"];
            var slots:Array = p["bindingSlots"];
            var stages:Array = p["bindingStages"];
            var bases:Array = p["bindingBaseTypes"];
            var comps:Array = p["bindingComponents"];
            var out:String = "";
            for (var i:int = 0; i < names.length; i++)
            {
                out = out + "    " + int(stages == null ? 0 : stages[i]) + "/" + kinds[i] + " slot " +
                    int(slots[i]) + " base " + int(bases == null ? 0 : bases[i]) + " x" +
                    int(comps == null ? 1 : comps[i]) + " " + String(names[i]) + "\n";
            }
            return out;
        }

        private function _ensureProgram(material:ShaderMaterial):Object
        {
            var entry:Object = _programs[material];
            if (entry != null && entry["version"] == material.version) return entry;

            // Batch 17 (§37.8): a RawShaderMaterial is compiled exactly as
            // written. The runtime's one silent edit -- upgrading a source with
            // no #version to `#version 310 es` -- must not happen to a raw
            // shader, so refuse a version-less raw stage with a diagnostic
            // instead of guessing for it.
            if (material.isRawShaderMaterial &&
                (!NativeShaderRenderer.hasVersionDirective(material.vertexShader) ||
                 !NativeShaderRenderer.hasVersionDirective(material.fragmentShader)))
            {
                this._warn("raw-version:" + labelOf(material),
                    "RawShaderMaterial '" + labelOf(material) + "' has no #version directive: a raw shader is " +
                    "compiled exactly as written (no prelude, no version upgrade), so both stages must start " +
                    "with #version 300 es (three-api-design.md §37.8)");
                var deadEntry:Object = { program: null, version: material.version, uniforms: {}, blocks: {},
                                         attributes: [], plan: null, dead: true };
                _programs[material] = deadEntry;
                return deadEntry;
            }

            var vs:String = this._withDefines(material.vertexShader, material.defines);
            var fs:String = this._withDefines(material.fragmentShader, material.defines);
            var program:Object = _fnUploadProgram(vs, fs);
            entry = {
                program: program,
                version: material.version,
                uniforms: {},
                blocks: {},
                attributes: [],
                plan: null
            };
            _programs[material] = entry;

            if (!program["ok"])
            {
                // Loud and actionable: the glslang text has the file:line:col in
                // it, which is the only thing that makes a shader bug findable.
                this._warn("prog:" + program["infoLog"],
                    "ShaderMaterial '" + labelOf(material) + "' failed to compile:\n" + program["infoLog"]);
                entry["dead"] = true;
                return entry;
            }
            entry["dead"] = false;
            this._indexReflection(entry, program);
            return entry;
        }

        // Batch 17 (§37.8): does the source open with a #version directive?
        // GLSL wants #version before everything but comments and white space, so
        // blank lines and // lines are skipped and the first real line must
        // start with #version. Pure + static so a probe can pin it.
        public static function hasVersionDirective(source:String):Boolean
        {
            if (source == null) return false;
            var n:int = source.length;
            var i:int = 0;
            while (i < n)
            {
                var nl:int = source.indexOf("\n", i);
                var line:String = (nl < 0) ? source.substr(i) : source.substring(i, nl);
                // Strip leading white space and a trailing CR.
                var k:int = 0;
                while (k < line.length && (line.charAt(k) == " " || line.charAt(k) == "\t")) k++;
                if (line.length > 0 && line.charAt(line.length - 1) == "\r") line = line.substring(0, line.length - 1);
                if (k < line.length)
                {
                    if (line.substr(k, 2) == "//") { /* comment line before #version: keep looking */ }
                    else return line.substr(k, 8) == "#version";
                }
                if (nl < 0) break;
                i = nl + 1;
            }
            return false;
        }

        // `defines` become `#define` lines right after the version directive. GLSL
        // requires the version line to be first, so inserting at the top would
        // break every shader; the version line is skipped when present.
        private function _withDefines(source:String, defines:Object):String
        {
            if (defines == null) return source;
            var lines:String = "";
            var any:Boolean = false;
            for (var key:String in defines)
            {
                var v:* = defines[key];
                lines += "#define " + key + " " + (v == true ? "1" : (v == false ? "0" : v)) + "\n";
                any = true;
            }
            if (!any) return source;

            var nl:int = source.indexOf("\n");
            if (nl >= 0 && source.substr(0, nl).indexOf("#version") >= 0)
            {
                return source.substr(0, nl + 1) + lines + source.substr(nl + 1);
            }
            return lines + source;
        }

        // Split the reflection table into "attributes, by location" and "uniforms,
        // by name + scalar category", once per compile. Doing it per draw would walk
        // six arrays on every mesh.
        //
        // The category matters: feeding a float to `uniform int uSub` stores the BIT
        // PATTERN of 2.0 (1073741824), which Metal accepts and the shader then uses as
        // a loop bound. The FFT passes are almost entirely integer uniforms (uSub,
        // uVertical, uCascade, uSeed), so this is the difference between an ocean and
        // a black screen.
        private function _indexReflection(entry:Object, program:Object):void
        {
            var names:Array = program["bindingNames"];
            var kinds:Array = program["bindingKinds"];
            var slots:Array = program["bindingSlots"];
            var comps:Array = program["bindingComponents"];
            var bases:Array = program["bindingBaseTypes"];
            var sizes:Array = program["bindingSizes"];
            var stages:Array = program["bindingStages"];
            var attrs:Object = {};
            var uniforms:Object = {};
            var textures:Object = {};
            // Parallel arrays, not [{name, slot, stage}]: _applySamplerStates reads
            // them on every draw, and an ol' Object lookup per sampler per draw was
            // an as_dyn_get + strcmp in the web profile.
            var texNames:Array = [];
            var texSlots:Array = [];
            var texStages:Array = [];
            if (names == null) return;
            for (var i:int = 0; i < names.length; i++)
            {
                var kind:int = kinds[i];
                if (kind == 3)                                 // ASC_SHADER_KIND_ATTRIBUTE
                {
                    attrs[String(slots[i])] = String(names[i]);
                }
                else if (kind == 2)                            // ASC_SHADER_KIND_TEXTURE
                {
                    // [name] -> sampler unit. Kept apart from `uniforms` because it is
                    // the unit -- not the value -- that carries the filter/wrap state
                    // (see _applySamplerStates).
                    textures[String(names[i])] = int(slots[i]);
                    texNames.push(String(names[i]));
                    texSlots.push(int(slots[i]));
                    texStages.push(stages == null ? 0 : int(stages[i]));
                }
                else
                {
                    uniforms[String(names[i])] = {
                        components: comps == null ? 1 : int(comps[i]),
                        baseType: bases == null ? 0 : int(bases[i]),
                        size: sizes == null ? 1 : int(sizes[i])
                    };
                }
            }
            entry["attrs"] = attrs;
            entry["uniforms"] = uniforms;
            entry["textures"] = textures;
            entry["texNames"] = texNames;
            entry["texSlots"] = texSlots;
            entry["texStages"] = texStages;
        }

        // ------------------------------------------------------------------
        // Uniforms
        // ------------------------------------------------------------------
        // ------------------------------------------------------------------
        // Per-material draw plan
        // ------------------------------------------------------------------
        // WHAT THIS AVOIDS. _uploadAuthorUniforms / _uploadAutoUniforms used to
        // resolve every uniform by NAME on every draw: a for..in over
        // material.uniforms (the key coerced to a fresh string each time), two
        // AUTO_UNIFORMS.indexOf scans, entry["uniforms"][name] / entry["textures"][name]
        // / spec["baseType"] / spec["components"] / spec["size"] -- measured at 22 us
        // (author) + 7 us (auto) per mesh, i.e. ~3.6 ms of a 15.9 ms frame across the
        // 125 native draws nyc-m36 issues per frame (PROBE3, D3D12, QPC clock).
        // NONE of it changes between frames: the declared SHAPE comes from the
        // program's reflection (fixed once compiled) and the VALUE is read out of the
        // same box object every frame. So the resolution runs once per material and
        // the hot path is a flat loop over parallel arrays with an int kind.
        //
        // CONTRACT: the KEY SET of material.uniforms must not change in place. Assign
        // a new uniforms object or bump material.version when it does -- both are
        // detected by _planFor and rebuild the plan. Mutating a key's `.value`
        // (what every demo does) is read every frame and needs nothing.
        private static const UK_MISSING:int = 0;    // not declared: warn once, skip
        private static const UK_SAMPLER:int = 1;    // texture unit -> bindTexture
        private static const UK_INTS:int = 2;       // int/uint/bool -> setUniformInts
        private static const UK_MAT4:int = 3;       // 16 words -> setUniformMatrix4
        private static const UK_FLOATS:int = 4;     // >4 words -> setUniformFloats
        private static const UK_VEC:int = 5;        // 1..4 words -> setUniform1f..4f

        private function _planFor(entry:Object, material:ShaderMaterial):NativeUniformPlan
        {
            var plan:NativeUniformPlan = entry["plan"];
            if (plan == null || plan.table != material.uniforms || plan.version != material.version)
                plan = this._buildPlan(entry, material);
            return plan;
        }

        private function _buildPlan(entry:Object, material:ShaderMaterial):NativeUniformPlan
        {
            var specTable:Object = entry["uniforms"];
            var texTable:Object = entry["textures"];
            var table:Object = material.uniforms;
            // Plain Array, NOT Vector.<int>: _uploadAuthorUniforms used to coerce
            // the plan's Vector with Vector.<int>(plan["kinds"]), which was a
            // fresh copy per draw (142 vectors a frame).
            var kinds:Array = [];
            var names:Array = [];
            var boxes:Array = [];
            if (table != null)
            {
                for (var name:String in table)
                {
                    if (AUTO_UNIFORMS.indexOf(name) >= 0) continue;   // the auto value wins
                    var box:* = table[name];
                    if (box == null) continue;
                    var kind:int;
                    var spec:Object = specTable != null ? specTable[name] : null;
                    if (spec != null)
                    {
                        var baseType:int = int(spec["baseType"]);
                        var want:int = int(spec["components"]) * int(spec["size"]);
                        if (baseType != 0) kind = UK_INTS;
                        else if (want == 16) kind = UK_MAT4;
                        else if (want > 4) kind = UK_FLOATS;
                        else kind = UK_VEC;
                    }
                    else if (texTable != null && texTable[name] != null) kind = UK_SAMPLER;
                    else kind = UK_MISSING;
                    kinds.push(kind);
                    names.push(name);
                    boxes.push(box);
                }
            }
            var plan:NativeUniformPlan = new NativeUniformPlan(table, material.version, kinds,
                names, boxes, kinds.length);
            if (specTable != null)
            {
                plan.aProj = this._autoKind(specTable, "projectionMatrix");
                plan.aView = this._autoKind(specTable, "viewMatrix");
                plan.aModel = this._autoKind(specTable, "modelMatrix");
                plan.aMV = this._autoKind(specTable, "modelViewMatrix");
                plan.aCam = this._autoKind(specTable, "cameraPosition");
            }
            entry["plan"] = plan;
            return plan;
        }

        // 0 = the program does not declare it (skip the upload entirely -- this is also
        // what lets the unlit materials drop the modelViewMatrix multiply), otherwise
        // the same UK_* kind the author path uses.
        private function _autoKind(specTable:Object, name:String):int
        {
            var spec:Object = specTable[name];
            if (spec == null) return 0;
            var baseType:int = int(spec["baseType"]);
            var want:int = int(spec["components"]) * int(spec["size"]);
            if (baseType != 0) return UK_INTS;
            if (want == 16) return UK_MAT4;
            if (want > 4) return UK_FLOATS;
            return UK_VEC;
        }

        private function _uploadAutoUniforms(plan:NativeUniformPlan, mesh:Mesh, program:Object):void
        {
            var camera:Camera = this._camera;
            if (camera == null) return;

            var k:int = plan.aProj;
            if (k != 0) this._uploadAutoVec(program, "projectionMatrix", k, camera.projectionMatrix.elements);
            k = plan.aView;
            if (k != 0) this._uploadAutoVec(program, "viewMatrix", k, camera.matrixWorldInverse.elements);
            k = plan.aModel;
            if (k != 0) this._uploadAutoVec(program, "modelMatrix", k, mesh.matrixWorld.elements);
            k = plan.aMV;
            if (k != 0)
            {
                var mv:Matrix4 = this._modelViewM;
                mv.multiplyMatrices(camera.matrixWorldInverse, mesh.matrixWorld);
                this._uploadAutoVec(program, "modelViewMatrix", k, mv.elements);
            }
            k = plan.aCam;
            if (k != 0)
            {
                var e:Vector.<Number> = camera.matrixWorld.elements;
                var cp:Vector.<Number> = this._camPosV;
                cp[0] = e[12]; cp[1] = e[13]; cp[2] = e[14];
                this._uploadPlanned(program, "cameraPosition", k, cp);
            }
        }

        // A matrix auto uniform is a mat4 in every shader that declares it; anything
        // else a shader might declare it as takes the generic dispatch.
        private function _uploadAutoVec(program:Object, name:String, kind:int, data:Vector.<Number>):void
        {
            if (kind == UK_MAT4) { _fnUMatrix4(program, name, data); return; }
            this._uploadPlanned(program, name, kind, data);
        }

        // Uniform BLOCKS (`layout(std140) uniform Block { ... }`) are material state that
        // has to be re-sent on EVERY draw: useProgram() is what switches the program, and
        // switching it releases the previous program's block buffers (a stale buffer at
        // binding point N would be read by the next program whose block N is something
        // else). So the payload is remembered per material and replayed here, exactly the
        // way the loose uniforms are.
        public function setUniformBlock(material:ShaderMaterial, name:String, data:ByteArray):void
        {
            var entry:Object = this._ensureProgram(material);
            if (entry == null || entry["dead"] == true) return;
            if (entry["blocks"] == null) entry["blocks"] = {};
            entry["blocks"][name] = data;
        }

        private function _uploadBlocks(entry:Object, program:Object):void
        {
            var table:Object = entry["blocks"];
            if (table == null || _fnSetBlock == null) return;
            for (var name:String in table)
            {
                var data:ByteArray = table[name];
                if (data == null) continue;
                _fnSetBlock(program, name, data);
            }
        }

        private function _uploadAuthorUniforms(plan:NativeUniformPlan, program:Object):void
        {
            var n:int = plan.n;
            if (n == 0) return;
            var kinds:Array = plan.kinds;
            var names:Array = plan.names;
            var boxes:Array = plan.boxes;
            for (var i:int = 0; i < n; i++)
            {
                var box:* = boxes[i];
                if (box == null) continue;
                var value:* = box.value;
                if (value == null) continue;
                var nm:String = names[i];
                this._uploadPlanned(program, nm, int(kinds[i]), value);
            }
        }

        // One uniform, dispatched by the REFLECTED shape that _buildPlan resolved:
        //   UK_SAMPLER -> bindTexture (Texture uploads through _ensureTexture)
        //   UK_INTS    -> setUniformInts   (a float would be reinterpreted as a bit pattern)
        //   UK_MAT4    -> setUniformMatrix4
        //   UK_FLOATS  -> setUniformFloats (a vec4[2] is one 8-word payload)
        //   UK_VEC     -> setUniform1f..4f by the VALUE's own length (a vec3 handed to a
        //                 vec4 uniform still goes out as 3f, exactly as before)
        // A name the program does not declare is dropped here: an author-visible typo is
        // reported once by _warn and never reaches the backend's #2008.
        private function _uploadPlanned(program:Object, name:String, kind:int, value:*):void
        {
            if (kind == UK_SAMPLER)
            {
                if (value is Texture)
                {
                    var tex:TextureBase = this._ensureTexture(Texture(value));
                    if (tex != null) _fnBindTexture(program, name, tex);
                }
                else if (value is TextureBase)
                {
                    _fnBindTexture(program, name, TextureBase(value));
                }
                else
                {
                    this._warn("s:" + name, "shader sampler '" + name +
                        "' was given a non-texture value; the unit stays unbound");
                }
                return;
            }
            if (kind == UK_MISSING)
            {
                this._warn("u2:" + name, "material.uniforms carries '" + name +
                    "' but the program does not declare it (typo, or a uniform another " +
                    "program of this material uses); it is not uploaded");
                return;
            }
            if (value is Number || value is Boolean || value is int || value is uint)
            {
                if (kind == UK_INTS)
                {
                    _iv1[0] = int(Number(value));
                    _fnUInts(program, name, _iv1);
                    return;
                }
                _fnU1f(program, name, value ? Number(value) : 0);
                return;
            }
            if (value is Vector.<Number> || value is Array)
            {
                var v:Vector.<Number>;
                if (value is Vector.<Number>)
                {
                    // `as`, not `Vector.<Number>(value)`: the coercion is an identity
                    // conversion now (as3compiler emit.coerce_any), and the draw path
                    // must never deep-copy a uniform's values.
                    v = value as Vector.<Number>;
                }
                else
                {
                    // An author's 1..4 component array (`[r,g,b]`, the three.js form)
                    // goes straight out through the scalar setters: _toNumbers
                    // allocated a Vector + its grow buffer on EVERY draw (measured:
                    // 880 vectors + 1490 raw buffers a frame in nyc-m36).
                    var arr:Array = value as Array;
                    var al:int = arr.length;
                    if (kind == UK_VEC && al >= 1 && al <= 4)
                    {
                        if (al == 4) { _fnU4f(program, name, Number(arr[0]), Number(arr[1]), Number(arr[2]), Number(arr[3])); return; }
                        if (al == 3) { _fnU3f(program, name, Number(arr[0]), Number(arr[1]), Number(arr[2])); return; }
                        if (al == 2) { _fnU2f(program, name, Number(arr[0]), Number(arr[1])); return; }
                        _fnU1f(program, name, Number(arr[0]));
                        return;
                    }
                    v = this._toNumbers(arr);
                }
                if (kind == UK_INTS)
                {
                    _fnUInts(program, name, this._toInts(v));
                    return;
                }
                if (kind == UK_MAT4) { _fnUMatrix4(program, name, v); return; }
                if (kind == UK_FLOATS || v.length > 4) { _fnUFloats(program, name, v); return; }
                if (v.length == 4) { _fnU4f(program, name, v[0], v[1], v[2], v[3]); return; }
                if (v.length == 3) { _fnU3f(program, name, v[0], v[1], v[2]); return; }
                if (v.length == 2) { _fnU2f(program, name, v[0], v[1]); return; }
                if (v.length == 1) { _fnU1f(program, name, v[0]); return; }
                this._warn("u:" + name, "ShaderMaterial uniform '" + name + "' has " + v.length +
                    " components; the native channel takes 1, 2, 3, 4 or 16");
                return;
            }
            this._warn("t:" + name, "ShaderMaterial uniform '" + name +
                "' is not a Number/Vector/Texture, which is all the native channel binds");
        }

        // Flatten nested arrays ([Vector4, Vector4] for a vec4[2]) into one run, so a
        // GLSL array uniform can be written the way three.js writes it.
        private function _toNumbers(list:Array):Vector.<Number>
        {
            var out:Vector.<Number> = new Vector.<Number>(0, false);
            for (var i:int = 0; i < list.length; i++)
            {
                var e:* = list[i];
                if (e is Array || e is Vector.<Number>)
                {
                    var inner:Vector.<Number> = this._toNumbers(e as Array);
                    for (var k:int = 0; k < inner.length; k++) out.push(inner[k]);
                }
                else
                {
                    out.push(Number(e));
                }
            }
            return out;
        }

        private function _toInts(list:Vector.<Number>):Vector.<int>
        {
            var out:Vector.<int> = new Vector.<int>(list.length, false);
            for (var i:int = 0; i < list.length; i++) out[i] = int(list[i]);
            return out;
        }

        // ------------------------------------------------------------------
        // Geometry
        // ------------------------------------------------------------------
        private function _ensureBuffers(mesh:Mesh):Object
        {
            var geometry:BufferGeometry = mesh.geometry;
            if (geometry == null) return null;
            var position:BufferAttribute = geometry.getAttribute("position");
            if (position == null) return null;

            var b:Object = _meshes[mesh];
            var index:BufferAttribute = geometry.getIndex();
            if (b == null)
            {
                b = { vbo: null, ibo: null, positionVersion: -1, indexVersion: -1, count: 0 };
                _meshes[mesh] = b;
            }

            // Re-upload into the SAME buffer when only the contents changed. Traffic and
            // Crowd bump their attributes every frame (that is what makes the cars
            // move), and creating a VertexBuffer3D per frame per mesh means a D3D12
            // resource creation per frame per mesh -- measured before this branch
            // existed: the dynamic meshes still drew, they just cost a buffer each.
            if (b["vbo"] == null || b["count"] != position.count)
            {
                var vbo:VertexBuffer3D = _context.createVertexBuffer(position.count, position.itemSize);
                vbo.uploadFromVector(position.array, 0, position.count);
                b["vbo"] = vbo;
                b["positionVersion"] = position.version;
                b["count"] = position.count;
            }
            else if (b["positionVersion"] != position.version)
            {
                VertexBuffer3D(b["vbo"]).uploadFromVector(position.array, 0, position.count);
                b["positionVersion"] = position.version;
            }

            // Non-indexed geometry: Stage3D has no drawArrays, so the implicit
            // 0..n-1 sequence is uploaded as a real index buffer once. Doing this
            // per draw would allocate a buffer per frame.
            if (index == null)
            {
                if (b["ibo"] == null)
                {
                    var seq:Vector.<uint> = new Vector.<uint>(position.count, false);
                    for (var i:int = 0; i < position.count; i++) seq[i] = i;
                    var gen:IndexBuffer3D = _context.createIndexBuffer(position.count, "staticDraw");
                    gen.uploadFromVector(seq, 0, position.count);
                    b["ibo"] = gen;
                    b["indexVersion"] = -1;
                }
            }
            else if (b["ibo"] == null || b["indexCount"] != index.count)
            {
                var ibo:IndexBuffer3D = _context.createIndexBuffer(index.count, "staticDraw");
                ibo.uploadFromVector(this._toUints(index.array), 0, index.count);
                b["ibo"] = ibo;
                b["indexVersion"] = index.version;
                b["indexCount"] = index.count;
            }
            else if (b["indexVersion"] != index.version)
            {
                IndexBuffer3D(b["ibo"]).uploadFromVector(this._toUints(index.array), 0, index.count);
                b["indexVersion"] = index.version;
            }
            return b;
        }

        private function _toUints(list:Vector.<Number>):Vector.<uint>
        {
            var out:Vector.<uint> = new Vector.<uint>(list.length, false);
            for (var i:int = 0; i < list.length; i++) out[i] = uint(list[i]);
            return out;
        }

        private function _bindAttributes(entry:Object, buffers:Object, mesh:Mesh):void
        {
            buffers["inst"] = 0;
            var attrs:Object = entry["attrs"];
            if (attrs == null) return;
            var geometry:BufferGeometry = mesh.geometry;
            var newMask:int = 0;
            for (var slot:String in attrs)
            {
                var name:String = String(attrs[slot]);
                var target:String = ALIASES[name];
                // E6 instancing: an author attribute the geometry itself carries (for
                // example the per-instance "iXform" of an instanced box batch) binds
                // by NAME. It must be tested before the declaration-order fallback:
                // location 3 would otherwise be read as "color", warned about, and
                // left unbound (the shader then reads zeros and every instance
                // collapses onto the origin).
                if (target == null && geometry.getAttribute(name) != null) target = name;
                if (target == null)
                {
                    var byLoc:int = int(slot);
                    target = (byLoc >= 0 && byLoc < BY_LOCATION.length) ? BY_LOCATION[byLoc] : null;
                }
                if (target == null)
                {
                    this._warn("a:" + name, "shader attribute '" + name + "' has no engine equivalent " +
                        "(expected position/normal/uv/color); it stays unbound and reads zeros");
                    continue;
                }
                var slotI:int = int(slot);
                if (target == "position")
                {
                    var p:BufferAttribute = geometry.getAttribute("position");
                    _context.setVertexBufferAt(slotI, buffers["vbo"], 0, this._formatOf(p.itemSize));
                    this._setDivisor(slotI, 0);
                    newMask |= (1 << slotI);
                    continue;
                }
                var attr:BufferAttribute = geometry.getAttribute(target);
                if (attr == null)
                {
                    this._warn("a2:" + name, "shader attribute '" + name + "' wants geometry '" + target +
                        "', which this geometry does not carry; it stays unbound and reads zeros");
                    continue;
                }
                var buf:VertexBuffer3D = this._ensureAttributeBuffer(geometry, target, attr);
                _context.setVertexBufferAt(slotI, buf, 0, this._formatOf(attr.itemSize));
                newMask |= (1 << slotI);
                // PER-INSTANCE when the attribute carries a step rate (BufferAttribute
                // .divisor, the three.js InstancedBufferAttribute role): the stream
                // advances once per instance and its row count IS the instance count
                // for the draw.
                var instanced:Boolean = (attr.divisor > 0);
                this._setDivisor(slotI, instanced ? 1 : 0);
                // M40 (kit InstancedMesh): the draw runs as many instances as the
                // SMALLEST per-instance attribute holds -- a short attribute must
                // never be read past its end.
                if (instanced && (int(buffers["inst"]) == 0 || attr.count < int(buffers["inst"])))
                {
                    buffers["inst"] = attr.count;
                }
            }
            var stale:int = _boundMask & ~newMask;

            if (stale != 0)
            {
                for (var s:int = 0; s < 8; s++)
                {
                    if ((stale & (1 << s)) != 0)
                    {
                        _context.setVertexBufferAt(s, null, 0, null);
                        this._setDivisor(s, 0);
                    }
                }
            }
            _boundMask = newMask;
            // InstancedBufferGeometry.instanceCount caps the draw (three.js: geometry
            // .instanceCount, Infinity there, 0 here). It never raises the count above
            // what the per-instance attributes hold.
            if (int(buffers["inst"]) > 0 && geometry is InstancedBufferGeometry)
            {
                var cap:int = InstancedBufferGeometry(geometry).instanceCount;
                if (cap > 0 && cap < int(buffers["inst"])) buffers["inst"] = cap;
            }
        }

        // E6 instancing: install a stream's step rate, skipping the native call when
        // that stream already carries it (the table is static -- see _divState).
        private function _setDivisor(slot:int, divisor:int):void
        {
            if (slot < 0 || slot > 7) return;
            if (_divState[slot] == divisor) return;
            _divState[slot] = divisor;
            _fnSetDivisor(slot, divisor);
        }

        // One extra stream buffer per (geometry, attribute) pair. The base class
        // keeps its own cache for the AGAL layout (position in stream 0, normal 1,
        // uv 2); the native layout is driven by the shader's own locations, so the
        // buffers cannot be shared without knowing whether the two layouts agree.
        private function _ensureAttributeBuffer(geometry:BufferGeometry, key:String, attr:BufferAttribute):VertexBuffer3D
        {
            if (_attrCache == null) _attrCache = new Dictionary();
            var perGeometry:Object = _attrCache[geometry];
            if (perGeometry == null) { perGeometry = {}; _attrCache[geometry] = perGeometry; }
            var rec:Object = perGeometry[key];
            if (rec != null && rec["count"] == attr.count)
            {
                // Same size, new contents (a dynamic mesh): re-upload in place rather
                // than allocate a buffer per frame.
                if (rec["version"] != attr.version)
                {
                    VertexBuffer3D(rec["buffer"]).uploadFromVector(attr.array, 0, attr.count);
                    rec["version"] = attr.version;
                }
                return rec["buffer"];
            }
            var buf:VertexBuffer3D = _context.createVertexBuffer(attr.count, attr.itemSize);
            buf.uploadFromVector(attr.array, 0, attr.count);
            perGeometry[key] = { buffer: buf, version: attr.version, count: attr.count };
            return buf;
        }

        private function _formatOf(itemSize:int):String
        {
            switch (itemSize)
            {
                case 1: return Context3DVertexBufferFormat.FLOAT_1;
                case 2: return Context3DVertexBufferFormat.FLOAT_2;
                case 3: return Context3DVertexBufferFormat.FLOAT_3;
                default: return Context3DVertexBufferFormat.FLOAT_4;
            }
        }

        // ------------------------------------------------------------------
        // Textures
        // ------------------------------------------------------------------
        // The engine's Texture carries a BitmapData, not a GPU handle (that is the
        // whole point of the texture layer -- it is backend-agnostic). So a native
        // sampler needs the same upload the AGAL path does, keyed on
        // Texture.version so a `needsUpdate` re-uploads.
        // Row order and the mip chain come from the TEXTURE, exactly as they do on
        // the AGAL path; only the upload differs.
        //
        // Both mattered the first time a real textured scene came through this
        // channel (nyc-m36). Stage3D's t=0 is the bitmap's top row, three.js's
        // flipY=true means t=0 is the bottom, so skipping the flip mirrors every
        // facade vertically -- invisible on a 1x1 and on the procedural quad that
        // shader-m30 draws, obvious on a window grid. And a sampled texture is
        // created with optimizeForRenderToTexture=false, i.e. NO mip storage, so a
        // road tiled across 1.8 km shimmered into moire: the chain has to be
        // uploaded level by level (AGALRenderer.uploadMipChain), not requested.
        private function _ensureTexture(tex:Texture):TextureBase
        {
            if (tex == null || tex.image == null) return null;
            var rec:Object = _textures[tex];
            if (rec != null && rec["version"] == tex.version) return TextureBase(rec["gpu"]);

            var bmp:BitmapData = tex.image;
            var mip:String = AGALRenderer.mipFilterFor(tex.minFilter, tex.generateMipmaps);
            // A 1x1 image has no chain (mipLevelCount(1,1) == 1) and a mip filter on
            // a chain-less texture drops the draw, so ask for no mip filter there.
            if (bmp.width <= 1 && bmp.height <= 1) mip = "mipnone";
            var wantsChain:Boolean = mip != "mipnone";
            var gpu:flash.display3D.textures.Texture = _context.createTexture(
                bmp.width, bmp.height, Context3DTextureFormat.BGRA, false);
            var src:BitmapData = tex.flipY ? AGALRenderer.flipRows(bmp) : bmp;
            gpu.uploadFromBitmapData(src, 0);
            if (wantsChain) AGALRenderer.uploadMipChain(gpu, src);
            if (rec == null) rec = {};
            rec["gpu"] = gpu;
            rec["version"] = tex.version;
            rec["mipmapped"] = wantsChain;
            _textures[tex] = rec;
            return gpu;
        }

        // ------------------------------------------------------------------
        // Diagnostics
        // ------------------------------------------------------------------
        private function _warn(key:String, message:String):void
        {
            if (_warned[key] == true) return;
            _warned[key] = true;
            trace("[NativeShaderRenderer] " + message);
        }
    }
}