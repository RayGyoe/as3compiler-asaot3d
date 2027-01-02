// CityReflection -- the wet road's planar reflection, through the NATIVE channel.
//
// WHAT IT IS. A mirror camera below the road plane renders the scene into a colour
// render target; CityNative.FS samples that target in screen space on the asphalt
// and blends it in by Fresnel, so the road carries the buildings and sky the way the
// reference's wet street does. The environment probe (uEnvMap) can only give the sky
// half of a reflection -- it has no buildings in it -- so a real mirror pass is the
// only way to get the towers and the white lines onto the road.
//
// WHY THE SCREEN-SPACE LOOKUP NEEDS NO TEXTURE MATRIX. The road IS the mirror plane
// (y = 0). A point P on that plane projects to the SAME pixel in the real camera and
// in its reflection across the plane (reflection fixes every plane point). So the
// mirror target, rendered with the same projection from the reflected viewpoint,
// already aligns: sampling it at gl_FragCoord.xy / backBufferResolution gives the
// reflected scene above P. A half-res target just samples blurrier -- the UV is
// normalised, so the mapping does not shift.
//
// WHY A lookAt CAMERA, NOT A REFLECTION MATRIX. Reflecting camera.matrixWorld across
// y = 0 gives a left-handed frame (determinant -1) and flips every face's winding,
// which would need a per-pass cull flip the base render() does not expose. Instead
// the mirror camera is a genuine right-handed Camera: position reflected, up
// reflected to (0,-1,0), looking at the reflected forward point. It sees the scene
// "from below" with correct winding, and render() culls it exactly like any camera.
//
// NO FEEDBACK. While the mirror pass draws, the road's uHasReflection is forced to 0
// (setRoadReflection(..., false)) so the asphalt does not sample the very target it
// is rendering into. It is re-enabled with the finished map before the main pass.
//
// DISPLAY-SPACE BLEND. The mirror target is tone-mapped and sRGB-encoded by the same
// CityNative.FS that draws the main pass, so the road blends the reflection AFTER its
// own tone map (mix in sRGB), never before -- otherwise the reflection would be
// tone-mapped twice.
//
// BUDGET. The mirror pass runs in the same frame batch / 16.7 ms budget as the main
// pass. Keep what the wet road visibly mirrors: sky, city architecture (buildings,
// storefronts, awnings, water towers, fire escapes, roofs), billboards, building
// crowns, traffic, crowd, player, and the island's buildings / roofs / landmarks /
// land / water. Skip (see _skipInReflection) ground layers and street-level clutter
// whose mirror footprints are a few blurred texels at most, the far bridges, the
// outer-borough street group/paint, Central Park's ground/foliage group, and the
// island's tree/piers/subway/parks/sidewalks batches. The full walk measured
// 130 meshes / 1.0 M reflection vertices and ~5.5 ms CPU, which pushed the 60 fps
// frame over budget; the skips are recorded in apps/nyc-m36/docs/threejs-gap.md §4.
package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.textures.TextureBase;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.core.Object3D;
    import asaot.three.cameras.Camera;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.math.Vector3;
    import asaot.three.scenes.Scene;

    public class CityReflection
    {
        private var _renderer:NativeShaderRenderer;
        private var _context:Context3D;
        private var _native:Object;
        private var _map:TextureBase = null;
        private var _w:int = 0;
        private var _h:int = 0;
        private var _cam:PerspectiveCamera;
        private var _logged:Boolean = false;
        public var linearHdr:Boolean = false;
        private var _mapFloat:Boolean = false;

        public function CityReflection(renderer:NativeShaderRenderer, context:Context3D)
        {
            _renderer = renderer;
            _context = context;
            _native = renderer.context3DNative;
            // The projection is copied from the live camera every frame, so these
            // constructor numbers are placeholders, not a second source of truth.
            _cam = new PerspectiveCamera(55, 1, 0.35, 16000);
        }

        public function get map():TextureBase { return _map; }

        // True for scene objects the mirror walk skips (see the file header). Prefix
        // checks because CityBuilder/addChunks suffix chunk meshes with "#<index>"
        // (contact-shadow#0, paint#0, cornices#0, parks#0, ...).
        private static function _skipInReflection(n:String):Boolean
        {
            if (n == "bridges" || n == "outer-street" || n == "park") return true;
            if (n.indexOf("contact-shadow") == 0) return true;
            if (n.indexOf("paint") == 0) return true;
            if (n.indexOf("manholes") == 0) return true;
            if (n.indexOf("sidewalks") == 0) return true;
            if (n.indexOf("curbs") == 0) return true;
            if (n.indexOf("signal-") == 0) return true;
            if (n.indexOf("lamp-pool") == 0) return true;
            if (n.indexOf("ship-wake") == 0) return true;
            if (n.indexOf("drone-points") == 0) return true; // additive LED halos: skip mirror pass overdraw
            if (n.indexOf("ped-shadow") == 0) return true;
            if (n.indexOf("lamp-cobras") == 0) return true;
            if (n.indexOf("lamp-bulbs") == 0) return true;
            if (n.indexOf("subway-") == 0) return true;
            if (n.indexOf("cart-") == 0) return true;
            if (n.indexOf("mailboxes") == 0) return true;
            if (n.indexOf("steam-") == 0) return true;
            if (n.indexOf("tree-pit-") == 0) return true;
            if (n.indexOf("tree-grate") == 0) return true;
            if (n.indexOf("trunks") == 0) return true;
            if (n.indexOf("leaves") == 0) return true;
            if (n.indexOf("ground") == 0) return true;
            if (n.indexOf("god-rays") == 0) return true;
            if (n.indexOf("rays") == 0) return true;
            if (n.indexOf("parks#") == 0) return true;
            if (n.indexOf("street-blades") == 0) return true;
            if (n.indexOf("walk-boxes") == 0) return true;
            if (n.indexOf("ped-posts") == 0) return true;
            if (n.indexOf("ped-globes") == 0) return true;
            if (n.indexOf("hydrants") == 0) return true;
            if (n.indexOf("cornices") == 0) return true;
            if (n.indexOf("hvac-units") == 0) return true;
            if (n.indexOf("scaffold-sheds") == 0) return true;
            if (n.indexOf("island-trees") == 0) return true;
            if (n.indexOf("island-piers") == 0) return true;
            if (n.indexOf("island-subway-") == 0) return true;
            if (n.indexOf("island-parks") == 0) return true;
            if (n.indexOf("island-sidewalks") == 0) return true;
            if (n.indexOf("outer-paint") == 0) return true;
            return false;
        }

        // Render the mirror pass and arm the road's sampling for the main pass that
        // follows. `backW`/`backH` are the BACK-BUFFER size (the screen-space lookup
        // divides by it); the target itself is half that, which is plenty for a
        // rough wet road and halves the fill cost of the second scene walk.
        public function render(scene:Scene, camera:Camera, set:CityNativeSet,
                               enabled:Boolean, backW:int, backH:int):void
        {
            if (!enabled || scene == null || camera == null || set == null)
            {
                if (set != null) set.setRoadReflection(null, 0, 0, false);
                return;
            }

            var w:int = backW >> 1; if (w < 2) w = 2;
            var h:int = backH >> 1; if (h < 2) h = 2;
            if (_map == null || _w != w || _h != h || _mapFloat != linearHdr)
            {
                if (_map != null) _map.dispose();
                _map = _native["createTexture"](w, h, linearHdr ? "rgbaHalfFloat" : "bgra", true, false) as TextureBase;
                _mapFloat = linearHdr;
                _w = w; _h = h;
                if (_map == null)
                {
                    trace("[CityReflection] createTexture(bgra) failed; road reflection stays off");
                    set.setRoadReflection(null, 0, 0, false);
                    return;
                }
            }

            // Mirror camera: reflect the position and the look direction across y=0.
            // The forward is the camera's world -Z (column 2 of matrixWorld negated),
            // read from the live matrix so orbit / walk / fly all reflect correctly
            // without depending on a controls target that may lag the camera.
            camera.updateMatrixWorld(true);
            var e:Vector.<Number> = camera.matrixWorld.elements;
            var tx:Number = camera.position.x - e[8] * 100.0;
            var ty:Number = camera.position.y - e[9] * 100.0;
            var tz:Number = camera.position.z - e[10] * 100.0;
            _cam.position.set(camera.position.x, -camera.position.y, camera.position.z);
            _cam.up.set(0, -1, 0);
            _cam.lookAt(tx, -ty, tz);
            _cam.projectionMatrix.copy(camera.projectionMatrix);

            // No feedback: the road must not sample the target while it draws it.
            set.setRoadReflection(null, 0, 0, false);
            _context.setRenderToTexture(_map, true);
            // render() clears the target (its background pass) and walks the whole
            // scene from the mirror viewpoint -- sky, architecture, billboards, traffic,
            // crowd, player, island towers. The road plane is back-facing from below
            // and culls itself out, so the target holds only what the road should
            // reflect. Objects outside the wet-road budget are hidden for this walk
            // only (see _skipInReflection) and restored before the main pass.
            var hid:Array = [];
            scene.traverse(function (o:Object3D):void {
                if (!o.visible || o.name == null) return;
                if (_skipInReflection(o.name))
                {
                    o.visible = false;
                    hid.push(o);
                }
            });
            _renderer.render(scene, _cam);
            var hi:int;
            for (hi = 0; hi < hid.length; hi++) (hid[hi] as Object3D).visible = true;
            _context.setRenderToBackBuffer();
            // Arm the main pass: hand it the finished map and the back-buffer size.
            set.setRoadReflection(_map, backW, backH, true);

            if (!_logged)
            {
                _logged = true;
                trace("[CityReflection] native planar reflection " + w + "x" + h
                      + " (half of " + backW + "x" + backH + ")");
            }
        }
    }
}