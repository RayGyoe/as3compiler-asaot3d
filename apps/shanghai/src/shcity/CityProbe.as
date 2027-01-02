// CityProbe -- the curtain-wall reflection probe, through the NATIVE channel.
//
// WHAT IT IS. Four 90-degree horizontal faces (+X, -X, +Z, -Z) rendered from an
// anchor near the camera into four small colour targets. Glass facades sample
// them along the reflection vector R = reflect(-V, N), so a curtain wall mirrors
// the buildings across the street (and the sky above them) instead of only the
// sky gradient the equirect environment probe can give. The env probe stays as
// the upper-hemisphere fallback: the faces cover +-45 deg of elevation.
//
// WHY FOUR 2D TARGETS, NOT A CUBEMAP. AIR's Cubemap sampling is not on the
// native GLSL path, and setRenderToTexture only targets a whole Texture (a
// cube face or a sub-rectangle would need a surfaceSelector / viewport the
// D3D12 seam does not expose). Four separate square targets are the smallest
// thing that works today: the fragment shader picks a face by quadrant and does
// the same perspective divide the face was rendered with.
//
// HOW OFTEN. NOT per frame, and ONE FACE per frame: each face is a full scene
// walk (~50 draws and their constant uploads). Rendering all four in a single
// frame exhausted the D3D12 constant ring -- "constant regions exhausted (512
// uploads in one frame)" -- so the caller feeds one face per frame and the ray
// refresh completes in four frames. The caller starts a refresh only when the
// anchor moved more than 45 m or the sky (hour) changed; a static shot pays nothing.
//
// NO FEEDBACK. Glass materials sample these very targets, so the probe pass
// runs with the probe AND the road reflection switched off (setProbeEnabled /
// setRoadReflection), exactly like CityReflection's mirror pass does for the
// road; the frame loop re-arms both afterwards.
package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.textures.TextureBase;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.scenes.Scene;

    public class CityProbe
    {
        // 256 px per face: at 128 the reflection of a building across the street
        // collapsed into a few texels and read as a smudge (inspected, preset 2).
        public static const SIZE:int = 256;
        public static const COUNT:int = 4;

        private var _renderer:NativeShaderRenderer;
        private var _context:Context3D;
        private var _native:Object;
        private var _faces:Vector.<TextureBase> = new Vector.<TextureBase>();
        private var _cam:PerspectiveCamera;
        private var _logged:Boolean = false;
        // False when the context refused createTexture: the probe stays off and
        // glass keeps the sky-only env probe (no fake, no crash).
        public var ok:Boolean = false;
        private var _facesFloat:Boolean = false;

        public function setLinearHdr(on:Boolean):void
        {
            if (_facesFloat == on && _faces.length == COUNT) return;
            for (var j:int = 0; j < _faces.length; j++) {
                if (_faces[j] != null) {
                    _faces[j].dispose();
                }
            }
            _faces.length = 0;
            for (var i:int = 0; i < COUNT; i++) {
                var t:TextureBase = _native["createTexture"](SIZE, SIZE, on ? "rgbaHalfFloat" : "bgra", true, false) as TextureBase;
                if (t == null) { ok = false; return; }
                _faces.push(t);
            }
            _facesFloat = on;
            ok = true;
        }

        public function CityProbe(renderer:NativeShaderRenderer, context:Context3D)
        {
            _renderer = renderer;
            _context = context;
            _native = renderer.context3DNative;
            // 90 deg vertical, square aspect -> a 90x90 degree window per face.
            _cam = new PerspectiveCamera(90, 1, 1.0, 8000);
            var i:int;
            for (i = 0; i < COUNT; i++)
            {
                var t:TextureBase = _native["createTexture"](SIZE, SIZE, "bgra", true, false) as TextureBase;
                if (t == null) return;
                _faces.push(t);
            }
            ok = true;
        }

        // Face order is the shader's: +X, -X, +Z, -Z.
        public function get facePx():TextureBase { return _faces[0]; }
        public function get faceNx():TextureBase { return _faces[1]; }
        public function get facePz():TextureBase { return _faces[2]; }
        public function get faceNz():TextureBase { return _faces[3]; }

        // Render ONE face (0..COUNT-1: +X, -X, +Z, -Z) around the anchor. The
        // caller walks the four faces across four frames (see the file comment).
        public function renderFace(scene:Scene, set:CityNativeSet,
                                   x:Number, y:Number, z:Number, face:int):void
        {
            if (!ok || scene == null || set == null) return;
            if (face < 0 || face >= COUNT) return;
            set.setProbeEnabled(false);
            set.setRoadReflection(null, 0, 0, false);

            var dx:Number = 0;
            var dz:Number = 0;
            if (face == 0) { dx = 1; dz = 0; }
            else if (face == 1) { dx = -1; dz = 0; }
            else if (face == 2) { dx = 0; dz = 1; }
            else { dx = 0; dz = -1; }
            // Horizontal look with up +Y: three.js lookAt gives right vectors
            // +Z / -Z / -X / +X for those four forwards, which is the mapping
            // CityNative.probeColor() inverts by perspective divide.
            _cam.position.set(x, y, z);
            _cam.up.set(0, 1, 0);
            _cam.lookAt(x + dx, y, z + dz);
            _context.setRenderToTexture(_faces[face], true);
            _renderer.render(scene, _cam);
            _context.setRenderToBackBuffer();

            set.setProbeEnabled(true);
            if (!_logged)
            {
                _logged = true;
                trace("[CityProbe] 4-face reflection probe " + SIZE + "x" + SIZE + " per face");
            }
        }
    }
}
