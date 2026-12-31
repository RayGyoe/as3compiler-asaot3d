// ShLandmarks.as -- loads Blender-authored landmark geometry packed by
// tools/pack-sh-models.cjs into assets/shanghai/models.bin (magic SHM1, big-endian).
//
// All 15 landmarks are already baked into WORLD space and merged by shared material
// bucket, so every landmark in Shanghai together costs only ~19 draw calls and ~19
// native materials (each well under the 16-bit 65,535 index limit).
//
// Material names deliberately trigger CityNativeSet.mirror switches:
//   bund-heritage -> warm gold uplight, glass-lm / glass-gold -> window-band LED show +
//   reflection probe, showled-lm -> full media LED screen show, river-water -> river wave.

package shcity
{
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.loaders.FileLoader;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class ShLandmarks
    {
        public var root:Group = new Group();
        public var drawMeshes:int = 0;
        public var totalTris:int = 0;
        public var loadMs:int = 0;

        // Per-bucket material spec table (keyed by bucket name in SHM1):
        // [colorHex, roughness, metalness, emissiveHex, nightGlowWeight, texStyle, winGlowMul]
        // texStyle -1 = untextured; winGlowMul > 0 = bind facade night emissiveMap.
        private static const SPECS:Object = {
            "bund-heritage": [0xf4eee4, 0.78, 0.0,  0xffffff, 0.0,  0, 1.0],
            "glass-lm":      [0xc8dcee, 0.22, 0.12, 0xffffff, 0.0,  2, 0.85],
            "glass-silver":  [0xaec8e0, 0.20, 0.13, 0xffffff, 0.0,  4, 0.80],
            "glass-gold":    [0xeec37a, 0.20, 0.22, 0xffd890, 0.0,  4, 0.9],
            "showled-lm":    [0x121a24, 0.30, 0.10, 0x000000, 0.0, -1, 0.0],
            "brick-facade":  [0xffffff, 0.82, 0.0,  0xffffff, 0.0,  1, 0.85],
            "river-water":   [0x1b3a44, 0.12, 0.0,  0x000000, 0.0, -1, 0.0],
            "stone-light":   [0xece5d8, 0.76, 0.0,  0x000000, 0.0, -1, 0.0],
            "stone-dark":    [0x8a8275, 0.86, 0.0,  0x000000, 0.0, -1, 0.0],
            "silver-metal":  [0xd6dce4, 0.30, 0.60, 0x000000, 0.0, -1, 0.0],
            "steel-bridge":  [0x71847d, 0.50, 0.45, 0x000000, 0.0, -1, 0.0],
            "bridge-deck":   [0x2b2e34, 0.72, 0.0,  0x000000, 0.0, -1, 0.0],
            "copper-green":  [0x3e8a6e, 0.42, 0.30, 0x1d6e50, 0.65, -1, 0.0],
            "gold-roof":     [0xdbab3c, 0.34, 0.35, 0xffb838, 0.55, -1, 0.0],
            "pearl-pink":    [0xd87b9a, 0.28, 0.20, 0xe83b85, 1.35, -1, 0.0],
            "crown-glow":    [0xfff1d4, 0.40, 0.0,  0xffda90, 1.6,  -1, 0.0],
            "lantern-red":   [0xe83226, 0.50, 0.0,  0xff2814, 1.8,  -1, 0.0],
            "red-lacquer":   [0x9e2620, 0.65, 0.0,  0x6a140c, 0.35, -1, 0.0],
            "dark-tile":     [0x343c44, 0.46, 0.15, 0x000000, 0.0, -1, 0.0],
            "warm-window":   [0xffdca8, 0.60, 0.0,  0xffb64a, 1.5,  -1, 0.0]
        };

        private var _stdByBucket:Object = {};
        private var _buckets:Array = [];

        public function ShLandmarks()
        {
            root.name = "shanghai-landmarks";
        }

        public function load(url:String, onReady:Function, onError:Function):void
        {
            var loader:FileLoader = new FileLoader();
            loader.setResponseType("arraybuffer");
            var self:ShLandmarks = this;
            loader.load(url, function(data:Object):void {
                try {
                    self.adopt(data as ByteArray);
                } catch (err:Error) {
                    if (onError != null) onError(err);
                    return;
                }
                if (onReady != null) onReady(self);
            }, null, onError);
        }

        public function adopt(ba:ByteArray):void
        {
            var t0:Number = new Date().getTime();
            if (ba == null) throw new Error("ShLandmarks: empty ByteArray");
            ba.endian = Endian.BIG_ENDIAN;
            var magic:String = ba.readUTFBytes(4);
            if (magic != "SHM1") throw new Error("ShLandmarks: bad magic '" + magic + "'");
            var ver:int = ba.readInt();
            if (ver != 1) throw new Error("ShLandmarks: unsupported version " + ver);

            var nB:int = ba.readInt();
            for (var m:int = 0; m < nB; m++) {
                var ulen:int = ba.readUnsignedShort();
                var bName:String = ba.readUTFBytes(ulen);
                var spec:Array = SPECS[bName] as Array;
                if (spec == null) {
                    // Forward-compatible fallback: neutral stone material, still consume geometry
                    spec = [0xd0c8bc, 0.8, 0.0, 0x000000, 0.0, -1, 0.0];
                }
                var mat:MeshStandardMaterial = makeMaterial(bName, spec);
                var nChunks:int = ba.readInt();
                for (var c:int = 0; c < nChunks; c++) {
                    var nv:int = ba.readInt();
                    if (nv <= 0 || nv > 65535) throw new Error("ShLandmarks: bad chunk vertex count " + nv);
                    var pos:Vector.<Number> = new Vector.<Number>(nv * 3, true);
                    var nrm:Vector.<Number> = new Vector.<Number>(nv * 3, true);
                    var uv:Vector.<Number> = new Vector.<Number>(nv * 2, true);
                    var i:int;
                    for (i = 0; i < nv * 3; i++) pos[i] = ba.readFloat();
                    for (i = 0; i < nv * 3; i++) nrm[i] = ba.readFloat();
                    for (i = 0; i < nv * 2; i++) uv[i] = ba.readFloat();

                    var idx:Vector.<Number> = new Vector.<Number>(nv, true);
                    for (i = 0; i < nv; i++) idx[i] = i;

                    var geo:BufferGeometry = new BufferGeometry();
                    geo.setAttribute("position", new BufferAttribute(pos, 3));
                    geo.setAttribute("normal", new BufferAttribute(nrm, 3));
                    geo.setAttribute("uv", new BufferAttribute(uv, 2));
                    geo.setIndex(new BufferAttribute(idx, 1));
                    geo.computeBoundingSphere();

                    var mesh:Mesh = new Mesh(geo, mat);
                    mesh.name = "lm-" + bName + "#" + c;
                    mesh.castShadow = (bName != "river-water" && bName != "showled-lm");
                    mesh.receiveShadow = (bName != "river-water");
                    mesh.frustumCulled = false;
                    root.add(mesh);
                    drawMeshes++;
                    totalTris += (nv / 3);
                }
                _buckets.push(bName);
            }
            loadMs = int(new Date().getTime() - t0);
        }

        private function makeMaterial(bName:String, spec:Array):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.name = (bName == "glass-lm" || bName == "glass-silver") ? ("hero-" + bName) : bName;
            m.color.setHex(int(spec[0]));
            m.roughness = Number(spec[1]);
            m.metalness = Number(spec[2]);
            m.emissive.setHex(int(spec[3]));
            m.emissiveIntensity = 0.0;
            m.fog = true;

            var ts:int = int(spec[5]);
            if (ts >= 0) {
                m.map = CityTextures.facade(ts, false);
                if (Number(spec[6]) > 0) {
                    m.emissiveMap = CityTextures.facade(ts, true);
                    m.emissive.setHex(0xffffff);
                }
            }
            _stdByBucket[bName] = m;
            return m;
        }

        // Synchronise with ShCityBuilder.applyNightGlow and SkyRig.nightFactor.
        public function applyNightGlow(windowGlow:Number, nightFactor:Number, lightShowK:Number = 0):void
        {
            for (var i:int = 0; i < _buckets.length; i++) {
                var bName:String = _buckets[i] as String;
                var spec:Array = SPECS[bName] as Array;
                if (spec == null) continue;
                var m:MeshStandardMaterial = _stdByBucket[bName] as MeshStandardMaterial;
                if (m == null) continue;
                var winK:Number = Number(spec[6]);
                var glowW:Number = Number(spec[4]);
                if (winK > 0) {
                    var dim:Number = (bName.indexOf("glass") >= 0) ? (1.0 - 0.88 * lightShowK) : 1.0;
                    m.emissiveIntensity = nightFactor * windowGlow * 1.55 * winK * dim;
                } else if (glowW > 0) {
                    // Architectural accent lighting comes on with dusk and brightens at night.
                    m.emissiveIntensity = nightFactor * glowW * (0.35 + 0.65 * windowGlow);
                } else {
                    m.emissiveIntensity = 0.0;
                }
            }
        }
    }
}
