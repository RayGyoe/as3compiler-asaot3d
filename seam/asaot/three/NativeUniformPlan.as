// asaot.three.NativeUniformPlan -- resolved per-material uniform upload plan for the
// E6 native channel (see NativeShaderRenderer._buildPlan).
//
// WHY A TYPED CLASS AND NOT THE Object IT USED TO BE. Every plan read sat in the
// per-draw upload loop (_uploadAuthorUniforms / _uploadAutoUniforms), and against an
// `Object` each `plan["kinds"]` / `plan["n"]` became an as_dyn_get with a strcmp
// over the record's string keys. On nyc-m36's web build that was the largest single
// runtime function after the backend fixes (~12% of the CPU profile, split across
// as_dyn_get / strcmp / boxed-value conversions). A typed class turns the same reads
// into direct struct-field loads in the generated C, under both as3compiler and
// mxmlc (the AIR reference build).
package asaot.three
{
    public class NativeUniformPlan
    {
        public var table:Object;     // material.uniforms identity the plan was built from
        public var version:int;      // material.version at build time
        public var kinds:Array;      // UK_* per entry
        public var names:Array;      // uniform name per entry
        public var boxes:Array;      // the box object ({ value: ... }) per entry
        public var n:int;            // entry count
        public var aProj:int;        // auto-uniform kinds (0 = not declared)
        public var aView:int;
        public var aModel:int;
        public var aMV:int;
        public var aCam:int;

        public function NativeUniformPlan(table:Object, version:int, kinds:Array, names:Array,
                                          boxes:Array, n:int)
        {
            this.table = table;
            this.version = version;
            this.kinds = kinds;
            this.names = names;
            this.boxes = boxes;
            this.n = n;
            this.aProj = 0;
            this.aView = 0;
            this.aModel = 0;
            this.aMV = 0;
            this.aCam = 0;
        }
    }
}
