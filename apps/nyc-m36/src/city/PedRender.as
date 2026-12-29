// PedRender -- draws the batch-24 pedestrians.
//
// The reference (pedestrians.js PersonCrowd, L1386-2743) renders ONE skinned
// mesh per LOD through a TSL node material: vertex skinning with 15 bone
// matrices + 3 appearance vec4s read from per-instance attributes, and a
// lofted body (torso / legs / arms / hands / head / hair rings, ~2000 verts
// near, ~600 far). Ours cannot run a TSL node graph on the native channel, so
// each body PART is drawn as a rigid box on its bone through DynMesh's
// per-instance streams:
//   iXform @3 (part centre), iSize @4 (part size), iColor @5 (outfit colours,
//   unpacked from the rig's packed appearance block), iRot @6 (the bone's
//   quaternion -- CityNative.VS_INSTANCED_COLOR_ROT).
// Parts are the same rigid transforms the reference skinning applies to its
// vertices: world = wp + R(q) * ((bind - bindPos) * s), so a box authored in
// the bind model space (facing +Z, 1.75 m male) follows its bone exactly.
// Two tiers as in the reference (detail 1 near / detail 0 far), threshold 30 m.
// Recorded in threejs-gap.md §4: lofted rings -> per-bone boxes, no morph
// targets (female / long hair), no thumb, no sleeve-hem cut.
package city
{
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class PedRender
    {
        // Slots per batch = max pedestrians in one LOD tier (Crowd.PED_COUNT 480).
        public static const CAP:int = 512;
        // Near / far switch (metres, horizontal). Reference farDistance default 34.
        public static const FAR_DISTANCE:Number = 30;

        // ---- near tier: 16 parts -------------------------------------------
        // part index -> [bone, cx, cy, cz, sx, sy, sz, colour slot, girth x, girth z]
        // colour slot: 0 skin, 1 hair, 2 top, 3 shirt, 4 trousers, 5 accent, 6 shoe, 7 sole
        // "*-" = resolved per person from the outfit code (see colourFor()).
        private static const NEAR_PARTS:int = 16;
        private static const FAR_PARTS:int = 6;
        private static const PT_BONE:int = 0;
        private static const PT_CX:int = 1;
        private static const PT_CY:int = 2;
        private static const PT_CZ:int = 3;
        private static const PT_SX:int = 4;
        private static const PT_SY:int = 5;
        private static const PT_SZ:int = 6;
        private static const PT_COL:int = 7;
        private static const PT_GX:int = 8;
        private static const PT_GZ:int = 9;

        // Colour slots; negative codes ask colourFor() for an outfit-dependent one.
        private static const C_SKIN:int = 0;
        private static const C_HAIR:int = 1;
        private static const C_TOP:int = 2;
        private static const C_SHIRT:int = 3;
        private static const C_TROUSERS:int = 4;
        private static const C_ACCENT:int = 5;
        private static const C_SHOE:int = 6;
        private static const C_FOREARM:int = -1;  // skin for a tee, sleeve otherwise
        private static const C_SHIN:int = -2;     // skin for shorts, trousers otherwise

        // Bind-model-space boxes (metres, facing +Z). Bone ids from PedRig.BONE_*.
        private static const NEAR_TABLE:Array = [
            // hips (pelvis), torso, head, hair
            [0,  0.000, 0.920,  0.000,  0.315, 0.280, 0.210, C_TROUSERS, 1, 1],
            [1,  0.000, 1.230, -0.005,  0.370, 0.440, 0.225, C_TOP,      1, 1],
            [2,  0.000, 1.600, -0.005,  0.165, 0.225, 0.200, C_SKIN,     0, 0],
            [2,  0.000, 1.665, -0.012,  0.180, 0.115, 0.205, C_HAIR,     0, 0],
            // upper arms (bridge 3, 5)
            [3, -0.207, 1.282, -0.015,  0.100, 0.300, 0.105, C_TOP,      1, 1],
            [5,  0.207, 1.282, -0.015,  0.100, 0.300, 0.105, C_TOP,      1, 1],
            // forearms (4, 6)
            [4, -0.245, 1.006, -0.015,  0.082, 0.255, 0.088, C_FOREARM,  0, 0],
            [6,  0.245, 1.006, -0.015,  0.082, 0.255, 0.088, C_FOREARM,  0, 0],
            // hands (skinned to the forearm in the reference)
            [4, -0.272, 0.810, -0.015,  0.075, 0.150, 0.045, C_SKIN,     0, 0],
            [6,  0.272, 0.810, -0.015,  0.075, 0.150, 0.045, C_SKIN,     0, 0],
            // thighs (7, 11)
            [7, -0.090, 0.710,  0.000,  0.145, 0.420, 0.155, C_TROUSERS, 1, 1],
            [11, 0.090, 0.710,  0.000,  0.145, 0.420, 0.155, C_TROUSERS, 1, 1],
            // shins (8, 12)
            [8, -0.090, 0.290,  0.000,  0.115, 0.420, 0.125, C_SHIN,     1, 1],
            [12, 0.090, 0.290,  0.000,  0.115, 0.420, 0.125, C_SHIN,     1, 1],
            // shoes (9, 13)
            [9, -0.090, 0.065,  0.045,  0.095, 0.100, 0.260, C_SHOE,     0, 0],
            [13, 0.090, 0.065,  0.045,  0.095, 0.100, 0.260, C_SHOE,     0, 0]
        ];

        // Far tier: 6 parts (one torso, head, two whole-leg boxes, two whole-arm boxes).
        private static const FAR_TABLE:Array = [
            [1,  0.000, 1.120,  0.000,  0.360, 0.620, 0.220, C_TOP,      1, 1],
            [2,  0.000, 1.600, -0.005,  0.170, 0.260, 0.200, C_SKIN,     0, 0],
            [7, -0.090, 0.500,  0.000,  0.125, 0.820, 0.140, C_TROUSERS, 1, 1],
            [11, 0.090, 0.500,  0.000,  0.125, 0.820, 0.140, C_TROUSERS, 1, 1],
            [3, -0.235, 1.160, -0.015,  0.100, 0.550, 0.110, C_TOP,      1, 1],
            [5,  0.235, 1.160, -0.015,  0.100, 0.550, 0.110, C_TOP,      1, 1]
        ];

        // Appearance block inside PedRig.pose: 30 vec4s of bones, then 8 packed
        // colours + hemY + bareBelow + outfit code + flags at floats 120..131.
        private static const AP_BASE:int = 120;
        private static const AP_HEM:int = 8;      // unused here
        private static const AP_BARE:int = 9;
        private static const AP_CODE:int = 10;

        private var _cap:int = CAP;
        private var _near:Array = new Array();
        private var _far:Array = new Array();
        private var _nNear:int = 0;
        private var _nFar:int = 0;

        public function PedRender(root:Group, cap:int = CAP)
        {
            _cap = cap;
            var mat:MeshStandardMaterial = new MeshStandardMaterial();
            mat.name = "ped-cloth";
            mat.color.setHex(0xffffff);
            mat.roughness = 0.84;
            mat.metalness = 0.0;
            mat.map = CityTextures.pedCloth();

            var i:int;
            for (i = 0; i < NEAR_PARTS; i++)
            {
                var nm:DynMesh = new DynMesh(_cap, mat, "ped-n" + i);
                nm.mesh.castShadow = false;
                nm.mesh.receiveShadow = false;
                _near.push(nm);
                root.add(nm.mesh);
            }
            for (i = 0; i < FAR_PARTS; i++)
            {
                var fm:DynMesh = new DynMesh(_cap, mat, "ped-f" + i);
                fm.mesh.castShadow = false;
                fm.mesh.receiveShadow = false;
                _far.push(fm);
                root.add(fm.mesh);
            }
        }

        public function begin():void
        {
            _nNear = 0;
            _nFar = 0;
            var i:int;
            for (i = 0; i < NEAR_PARTS; i++) (_near[i] as DynMesh).reset();
            for (i = 0; i < FAR_PARTS; i++) (_far[i] as DynMesh).reset();
        }

        // Unpack the packed appearance float k (0..7) into linear RGB in _col[0..2].
        private static function unpack(packed:Number):void
        {
            var iv:int = int(packed);
            var r:int = iv & 255;
            var g:int = (iv >> 8) & 255;
            var b:int = (iv >> 16) & 255;
            _cTmp[0] = (r / 255) * (r / 255);
            _cTmp[1] = (g / 255) * (g / 255);
            _cTmp[2] = (b / 255) * (b / 255);
        }
        private static var _cTmp:Vector.<Number> = new Vector.<Number>(3, true);

        // Resolve a colour slot for this person: pos = pose, code = outfit code,
        // bare = bare-leg limit. Returns the packed float; -1 -> skin, -2 -> sleeve.
        private static function colourOf(pose:Vector.<Number>, slot:int):Number
        {
            var code:int = int(pose[AP_BASE + AP_CODE]);
            if (slot >= 0) return pose[AP_BASE + slot];
            if (slot == C_FOREARM)
            {
                // TEE (top 2) leaves the forearms bare; knit / zip / tailored are long.
                return (code % 4) == 2 ? pose[AP_BASE + C_SKIN] : pose[AP_BASE + C_TOP];
            }
            // shorts (legs code 2) leave the shins bare
            var legs:int = Math.floor((code % 16) / 4);
            return legs == 2 ? pose[AP_BASE + C_SKIN] : pose[AP_BASE + C_TROUSERS];
        }

        // Add one pedestrian. distance = horizontal metres from the camera focus.
        public function add(rig:PedRig, distance:Number):void
        {
            var pose:Vector.<Number> = rig.pose;
            var far:Boolean = distance > FAR_DISTANCE;
            var table:Array = far ? FAR_TABLE : NEAR_TABLE;
            var count:int = far ? FAR_PARTS : NEAR_PARTS;
            var slot:int = far ? _nFar : _nNear;
            if (slot >= _cap) return;
            if (far) _nFar = slot + 1; else _nNear = slot + 1;

            var girth:Number = rig.girth;
            var i:int;
            for (i = 0; i < count; i++)
            {
                var row:Array = table[i];
                var bone:int = int(row[PT_BONE]);
                var o:int = bone * 8;
                var qx:Number = pose[o];
                var qy:Number = pose[o + 1];
                var qz:Number = pose[o + 2];
                var qw:Number = pose[o + 3];
                var wx:Number = pose[o + 4];
                var wy:Number = pose[o + 5];
                var wz:Number = pose[o + 6];
                var sc:Number = pose[o + 7];
                var gx:Number = int(row[PT_GX]) != 0 ? girth : 1;
                var gz:Number = int(row[PT_GZ]) != 0 ? girth : 1;
                var lx:Number = Number(row[PT_CX]) * sc * gx;
                var ly:Number = Number(row[PT_CY]) * sc;
                var lz:Number = Number(row[PT_CZ]) * sc * gz;
                // world = wp + R(q) * l
                var tx:Number = 2 * (qy * lz - qz * ly);
                var ty:Number = 2 * (qz * lx - qx * lz);
                var tz:Number = 2 * (qx * ly - qy * lx);
                var cx:Number = wx + lx + qw * tx + (qy * tz - qz * ty);
                var cy:Number = wy + ly + qw * ty + (qz * tx - qx * tz);
                var cz:Number = wz + lz + qw * tz + (qx * ty - qy * tx);
                var bm:DynMesh = (far ? _far[i] : _near[i]) as DynMesh;
                bm.partAt(slot, cx, cy, cz,
                          Number(row[PT_SX]) * sc * gx, Number(row[PT_SY]) * sc, Number(row[PT_SZ]) * sc * gz,
                          qx, qy, qz, qw);
                unpack(colourOf(pose, int(row[PT_COL])));
                bm.colorAt(slot, _cTmp[0], _cTmp[1], _cTmp[2]);
            }
        }

        private static function commitPart(m:DynMesh):void
        {
            var used:int = m.usedCount();
            if (used == 0 && !m.mesh.visible) return;
            m.commit();
            m.mesh.visible = used > 0;
        }

        public function end():void
        {
            var i:int;
            // Batch 25: commit only the parts that are on screen; an empty part is
            // hidden (commit first once, so its stale slots are blanked).
            for (i = 0; i < NEAR_PARTS; i++) commitPart(_near[i] as DynMesh);
            for (i = 0; i < FAR_PARTS; i++) commitPart(_far[i] as DynMesh);
        }
    }
}
