// asaot.three.helpers.LightProbeHelper -- visualises a LightProbe's spherical
// harmonics as a coloured sphere.
//
// Borrows examples/jsm/helpers/LightProbeHelper.js (r187): a unit sphere scaled
// by `size` whose per-vertex colour is the SH RADIANCE evaluated along the
// vertex direction (SphericalHarmonics3.getAt), drawn with an unlit,
// vertex-coloured, tone-mapped-off MeshBasicMaterial. Adding the helper as a
// child of the probe makes it follow the probe's transform; the colours are
// recomputed lazily in updateMatrixWorld whenever the probe's `version` moved.
//
// PORT-SPECIFIC: MeshBasicMaterial.vertexColors is a Batch 17 addition (the
// mesh basic program had no colour stream -- only LineBasicMaterial did, for
// SkeletonHelper, D149). The colour rides in va3 -> v0 because v1 is the fog
// world position in the basic program.
package asaot.three.helpers
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.geometries.SphereGeometry;
    import asaot.three.lights.LightProbe;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.math.SphericalHarmonics3;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Mesh;

    public class LightProbeHelper extends Mesh
    {
        public var isLightProbeHelper:Boolean = true;
        public var type:String = "LightProbeHelper";
        public var lightProbe:LightProbe;
        public var size:Number;

        private var _direction:Vector3 = new Vector3();
        private var _color:Vector3 = new Vector3();
        private var _probeVersion:int = -1;

        public function LightProbeHelper(lightProbe:LightProbe, size:Number = 1)
        {
            super(new SphereGeometry(size, 32, 32), LightProbeHelper.buildMaterial());
            this.lightProbe = lightProbe;
            this.size = size;

            var position:BufferAttribute = this.geometry.getAttribute("position");
            var colors:Vector.<Number> = new Vector.<Number>(position.count * 3, true);
            this.geometry.setAttribute("color", new BufferAttribute(colors, 3));

            this.update();
            if (lightProbe != null) lightProbe.add(this);
        }

        private static function buildMaterial():MeshBasicMaterial
        {
            var material:MeshBasicMaterial = new MeshBasicMaterial();
            material.vertexColors = true;
            // The helper shows the authored SH radiance; re-grading it by the
            // scene's tone mapping would misrepresent the probe.
            material.toneMapped = false;
            return material;
        }

        // Re-evaluates the SH at every vertex direction (radiance, no intensity
        // -- the probe's intensity is a renderer-side scale for irradiance, and
        // three.js's helper shows the raw radiance of the SH itself).
        public function update():void
        {
            var geometry:BufferGeometry = this.geometry;
            if (geometry == null) return;
            var position:BufferAttribute = geometry.getAttribute("position");
            var color:BufferAttribute = geometry.getAttribute("color");
            if (position == null || color == null) return;

            var sh:SphericalHarmonics3 = (this.lightProbe != null) ? this.lightProbe.sh : null;
            var n:int = position.count;
            for (var i:int = 0; i < n; i++)
            {
                this._direction.set(position.getX(i), position.getY(i), position.getZ(i));
                this._direction.normalize();
                if (sh != null)
                {
                    sh.getAt(this._direction, this._color);
                    color.setXYZ(i, this._color.x, this._color.y, this._color.z);
                }
                else
                {
                    color.setXYZ(i, 0, 0, 0);
                }
            }
            color.needsUpdate = true;
            this._probeVersion = (this.lightProbe != null) ? this.lightProbe.version : -1;
        }

        override public function updateMatrixWorld(force:Boolean = false):void
        {
            if (this.lightProbe != null && this.lightProbe.version != this._probeVersion) this.update();
            super.updateMatrixWorld(force);
        }

        public function dispose():void
        {
            if (this.lightProbe != null) this.lightProbe.remove(this);
            this.lightProbe = null;
        }
    }
}
