// asaot.three.compute.ComputeKernel -- one compute shader on the native compute
// channel (Batch 17, §50.6 item 7: the kit high-level compute class).
//
// BEFORE THIS every compute user re-typed the same sequence by hand:
// apps/compute-m43 and apps/ocean-m34 both did
//
//     var native:Object = NativeShaderRenderer(renderer).context3DNative;
//     var prog:Object = native["uploadComputeProgram"](src);
//     native["bindStorageTexture"](prog, "uOut", tex);
//     native["setUniform1f"](prog, "uGain", 2.0);
//     native["dispatch"](prog, 2, 2, 1);
//
// and each of them cached the method closures itself because a bracket call
// costs far more than a direct one (the ocean demo's own comment on the cost).
// This class is that sequence in one place, with the lifetime rules stated:
//
//   * KIT NEVER NAMES THE NATIVE TYPES IN TYPE POSITION. A kit class is compiled
//     into every build, including ones without Context3DNative (adl, a default
//     native build); naming it would be a compile error there. So the context and
//     the program handle are Object, and every call goes through a bracket -- the
//     same idiom ShaderMaterial uses for the native context.
//   * upload() is explicit and reports failure through infoLog (the compiler
//     diagnostic), not by throwing: a demo wants to log "compute unavailable"
//     and keep its render path, which is what ocean-m34 does.
//   * every other method requires a successful upload and throws a plain Error
//     otherwise -- a silent no-op dispatch is the bug class this class removes.
//   * dispatch() implies use: a compute program has no "current program"
//     (Context3DNative.useProgram refuses a compute program with #2004).
//
// The capability question is RendererFactory.supportsCompute(): true only when
// the build has Context3DNative AND the backend reports a compute stage (D3D12
// and Metal yes; WebGL2 no -- the API has none; a default build has no
// Context3DNative at all).
package asaot.three.compute
{
    import flash.utils.ByteArray;

    public class ComputeKernel
    {
        private var _native:Object;
        private var _program:Object = null;
        private var _uploaded:Boolean = false;

        public var source:String;
        /** The compiler diagnostic after a failed upload ("" when ok). */
        public var infoLog:String = "";
        /** Reflected local_size (1 before upload). */
        public var localSizeX:int = 1;
        public var localSizeY:int = 1;
        public var localSizeZ:int = 1;

        public function ComputeKernel(native:Object, source:String)
        {
            if (native == null)
                throw new ArgumentError("ComputeKernel: no native compute context (RendererFactory.supportsCompute() is false)");
            if (source == null)
                throw new ArgumentError("ComputeKernel: null source");
            this._native = native;
            this.source = source;
        }

        public function get uploaded():Boolean { return _uploaded; }

        // Compiles the shader (uploadComputeProgram). true when it compiled; on
        // failure infoLog holds the glslang text and every bind/dispatch throws.
        public function upload():Boolean
        {
            this._uploaded = false;
            this._program = null;
            this.infoLog = "";
            var p:Object = this._native["uploadComputeProgram"](this.source);
            if (p == null)
            {
                this.infoLog = "uploadComputeProgram returned null";
                return false;
            }
            this.infoLog = String(p["infoLog"]);
            // NativeProgram3D.ok == false is the compiler's "refused" answer
            // (E4/E7 of compute-m43: a sampler in compute, a read-write rgba32f).
            if (!(p["ok"] == true))
            {
                return false;
            }
            this._program = p;
            this._uploaded = true;
            this.localSizeX = int(p["localSizeX"]);
            this.localSizeY = int(p["localSizeY"]);
            this.localSizeZ = int(p["localSizeZ"]);
            return true;
        }

        private function binding():Object
        {
            if (!this._uploaded || this._program == null)
                throw new Error("ComputeKernel: the shader has not been uploaded" +
                    (this.infoLog != "" ? " (" + this.infoLog + ")" : ""));
            return this._program;
        }

        // Bind a storage image (image2D) by its reflected name. The texture must be
        // a Context3DNative texture created with renderable: true.
        public function bindTexture(name:String, texture:Object):void
        {
            this._native["bindStorageTexture"](this.binding(), name, texture);
        }

        // Bind a read-only storage buffer by name (its bytes are copied).
        public function bindBuffer(name:String, data:ByteArray):void
        {
            this._native["bindStorageBuffer"](this.binding(), name, data);
        }

        public function set1f(name:String, x:Number):void
        {
            this._native["setUniform1f"](this.binding(), name, x);
        }

        public function set2f(name:String, x:Number, y:Number):void
        {
            this._native["setUniform2f"](this.binding(), name, x, y);
        }

        public function set3f(name:String, x:Number, y:Number, z:Number):void
        {
            this._native["setUniform3f"](this.binding(), name, x, y, z);
        }

        public function set4f(name:String, x:Number, y:Number, z:Number, w:Number):void
        {
            this._native["setUniform4f"](this.binding(), name, x, y, z, w);
        }

        public function setFloats(name:String, values:Vector.<Number>):void
        {
            this._native["setUniformFloats"](this.binding(), name, values);
        }

        // Integer uniforms go through setUniformInts: setUniform4f would upload a
        // bit pattern, not the number (see the Context3DNative declaration).
        public function setInts(name:String, values:Vector.<int>):void
        {
            this._native["setUniformInts"](this.binding(), name, values);
        }

        public function setMatrix4(name:String, m:Vector.<Number>):void
        {
            this._native["setUniformMatrix4"](this.binding(), name, m);
        }

        public function setBlock(name:String, data:ByteArray):void
        {
            this._native["setUniformBlock"](this.binding(), name, data);
        }

        // Dispatch gx x gy x gz workgroups (the shader's local_size is its own).
        public function dispatch(gx:int, gy:int, gz:int = 1):void
        {
            this._native["dispatch"](this.binding(), gx, gy, gz);
        }

        // Dispatch enough workgroups to cover a width x height texel/fragment grid
        // with the reflected local_size (the "-1 ceiling" is in the helper, not in
        // the backend, because only the shader knows its workgroup size).
        public function dispatchFor(width:int, height:int):void
        {
            var gx:int = (width + this.localSizeX - 1) / this.localSizeX;
            var gy:int = (height + this.localSizeY - 1) / this.localSizeY;
            this._native["dispatch"](this.binding(), gx, gy, 1);
        }

        public function dispose():void
        {
            this._program = null;
            this._uploaded = false;
        }
    }
}
