// CityTrees -- batch 45 exact port of slop-newyork@3c90d3d trees.js treeField.
//
// Offline bake (bake-b45-trees.mjs) captures the reference treeField's final planted
// 54,863 trees (species plane=18,745, locust=24,240, elm=11,878; tiers 22,831/14,041/17,991),
// exact 12-float instance records, 1,136 200 m cells with reference cx/cy/cz/radius and
// firstTier/lastTier, the 12 LOD0/LOD1 geometry templates + shared LOD2 card, the 6 baked
// 4x12 impostor albedo/surface atlases with coverage-preserving mips, plus the exact
// BoroughIslandTrees/Trunks (2,592 each) and street-tree pits (curb 24,495, soil 24,495,
// grate 6,504 with 950 m cull distance).
//
// LOD policy is the reference's verbatim bitmask levelsAt(d2, cutoff):
//   bit0 (1) LOD0 within LOD_NEAR=24 m; bit1 (2) LOD1 within LOD_MID=70 m;
//   bit2 (4) impostor from LOD_IMPOSTOR=48 m to tier cutoff (so [48,70] draws LOD1+LOD2
//   simultaneously and shaders cross-fade via aTreeFar / impostor vShown, exactly as ref).
//   cutoffs[t] = lerp(min(MAX_DIST[t], LOW_CUTOFF), MAX_DIST[t], aloft(cam.y)),
//   MAX_DIST=[3000,1600,950], LOW_CUTOFF=1150, ALOFT=[40,120], UPDATE_STEP=4 m.
package city
{
    import flash.display3D.Context3D;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.filesystem.File;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.utils.ByteArray;
    import flash.utils.Endian;
    import flash.utils.Dictionary;
    import flash.utils.getTimer;
    import flash.system.System;

    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.InstancedBufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class CityTrees
    {
        
public static var ready:Boolean = false;
        // Default true: CityBuilder.buildTrees and CityIsland._buildTrees consult this flag
        // before creating any approximate tree/pit geometry, so superseded layers never
        // allocate CPU buffers or GPU meshes at all.
        public static var replacesTrees:Boolean = true;

        public const LOD_NEAR:Number = 24.0;
        public const LOD_MID:Number = 70.0;
        public const LOD_IMPOSTOR:Number = 48.0;
        public const UPDATE_STEP:Number = 4.0;
        public const LOW_CUTOFF:Number = 1150.0;
        public const TREE_CENTER:Number = 6.0;
        private const MAX_DIST:Array = [3000.0, 1600.0, 950.0];

        public var root:Group = new Group();
        public var isReady:Boolean = false;
        public var statsText:String = "";
        public var totalTrees:int = 0;
        public var lastLodCounts:Array = [0, 0, 0];
        public var lastRebuilds:int = 0;
        public var customCasterDraws:int = 0;
        public var overflowCount:int = 0;
        public var cutoffs:Array = [1150.0, 1150.0, 1150.0];
        public var lodProbeRef:Array = [];
        public var speciesCounts:Array = [0, 0, 0];
        public var tierCounts:Array = [0, 0, 0];

        private var _c:Context3D = null;
        private var _sunShadow:NycSunShadow = null;
        private var _cells:Array = [];
        private var _instData:Vector.<Number> = null;
        private var _instType:Vector.<int> = null;
        private var _lod:Vector.<int> = null;

        // 18 fixed-capacity buckets: b=0..11 -> type6=b>>1, l=b&1 (LOD0/1); b=12..17 -> impostor type6=b-12.
        private var _cap:Vector.<int> = new Vector.<int>(18, true);
        private var _cnt:Vector.<int> = new Vector.<int>(18, true);
        private var _prevN:Vector.<int> = new Vector.<int>(18, true);
        private var _meshes:Array = [];
        private var _geosB:Array = [];
        private var _dAttrs:Array = [];
        private var _pAttrs:Array = [];
        private var _sAttrs:Array = [];
        private var _geoMat:ShaderMaterial = null;
        private var _geoShadow:ShaderMaterial = null;
        private var _impMats:Array = [];
        private var _impShadowMats:Array = [];

        private var _lastCamX:Number = 1e30, _lastCamY:Number = 1e30, _lastCamZ:Number = 1e30;
        private var _camX:Number = 0, _camY:Number = 0, _camZ:Number = 0;
        private var _builtMeshes:Boolean = false;

        public function load(c:Context3D, sunShadow:NycSunShadow, onReady:Function, onError:Function, baseUrl:String = ""):void
        {
            _c = c;
            _sunShadow = sunShadow;
            root.name = "trees-b45";
            NycTreeTex.load(c, function():void {
                downloadBdf(baseUrl, onReady, onError);
            }, function(errT:Error):void {
                if (onError != null) onError(errT);
            }, baseUrl);
        }

        private function downloadBdf(baseUrl:String, onReady:Function, onError:Function):void
        {
            var isWeb:Boolean = _c.driverInfo != null && _c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var base:String = baseUrl;
            if (base == "") {
                base = isWeb ? "./assets/nyc/v2/"
                    : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/") + "/");
            }
            if (base.charAt(base.length - 1) != "/") base += "/";
            var url:String = base + "b45-trees.binz";
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void {
                try {
                    var ba:ByteArray = e.target.data as ByteArray;
                    var tDec:int = getTimer();
                    var rdr:BdfReader = BdfReader.fromCompressed(ba);
                    var d:Object = rdr.read();
                    ba.clear();
                    System.gc();
                    var decMs:int = getTimer() - tDec;
                    buildAll(d);
                    d = null;
                    System.gc();
                    ready = true;
                    isReady = true;
                    trace("[CityTrees] loaded trees=" + totalTrees + " cells=" + _cells.length + " decMs=" + decMs + " stats=" + statsText);
                    if (onReady != null) onReady(this);
                } catch (err:Error) {
                    trace("[CityTrees] FAILED: " + err.message);
                    if (onError != null) onError(err);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
                trace("[CityTrees] IO error loading " + url);
                if (onError != null) onError(new Error("CityTrees IO error: " + url));
            });
            loader.load(new URLRequest(url));
        }

        private static function vNum(o:Object):Vector.<Number>
        {
            var vn:Vector.<Number> = o as Vector.<Number>;
            if (vn != null) return vn;
            var vint:Vector.<int> = o as Vector.<int>;
            if (vint != null) {
                var outN:Vector.<Number> = new Vector.<Number>(vint.length, true);
                for (var ii:int = 0; ii < vint.length; ii++) outN[ii] = vint[ii];
                return outN;
            }
            throw new Error("CityTrees expected numeric Vector field");
        }

        private static function vInt(o:Object):Vector.<int>
        {
            return o as Vector.<int>;
        }

        private static function vNumIdx(o:Object):Vector.<Number>
        {
            var vi:Vector.<int> = o as Vector.<int>;
            if (vi != null) {
                var out:Vector.<Number> = new Vector.<Number>(vi.length, true);
                for (var i:int = 0; i < vi.length; i++) out[i] = vi[i];
                return out;
            }
            return o as Vector.<Number>;
        }

        private function buildAll(d:Object):void
        {
            var t0:int = getTimer();
            var geos:Array = d["geos"] as Array;
            _instData = vNum(d["instData"]);
            _instType = vInt(d["instType"]);
            totalTrees = int(_instType.length / 2);
            var sc:Array = [0, 0, 0], tc:Array = [0, 0, 0];
            for (var si:int = 0; si < totalTrees; si++) {
                var spI:int = int(Math.floor(Number(_instData[si * 12 + 3])));
                if (spI >= 0 && spI < 3) sc[spI]++;
                var trI:int = int(_instType[si * 2 + 1]);
                if (trI >= 0 && trI < 3) tc[trI]++;
            }
            speciesCounts = sc; tierCounts = tc;
            lodProbeRef = d["meta"]["lodProbeCounts"] as Array;
            var rawCells:Array = d["cells"] as Array;
            _cells = [];
            for (var ci:int = 0; ci < rawCells.length; ci++) {
                var rc:Object = rawCells[ci];
                _cells.push({
                    cx: Number(rc.cx), cy: Number(rc.cy), cz: Number(rc.cz),
                    radius: Number(rc.radius), firstTier: int(rc.firstTier), lastTier: int(rc.lastTier),
                    trees: vInt(rc.trees)
                });
            }
            _lod = new Vector.<int>(totalTrees, true);
            for (var li:int = 0; li < totalTrees; li++) _lod[li] = -1;

            // Precompute all 6 impostor materials + 6 shadow instances and shared geo materials.
            var impMeta:Array = d["meta"]["impostors"] as Array;
            _geoMat = NycTreeShaders.geoMaterial();
            _geoShadow = NycTreeShaders.geoShadowMaterial();
            for (var im:int = 0; im < 6; im++) {
                _impMats[im] = NycTreeShaders.impMaterial(im, impMeta[im] as Object);
                _impShadowMats[im] = NycTreeShaders.impShadowMaterial(im, impMeta[im] as Object);
            }

            // Bucket capacities (fixed for the whole session -> attr.count never changes -> zero VBO churn).
            for (var b:int = 0; b < 18; b++) {
                _cap[b] = (b < 12) ? ((b & 1) == 0 ? 1024 : 3072) : 20000;
                _cnt[b] = 0; _prevN[b] = -1;
                var geo:InstancedBufferGeometry = new InstancedBufferGeometry();
                if (b < 12) {
                    var type6:int = b >> 1, lodLevel:int = b & 1;
                    var gi:Object = geos[type6 * 2 + lodLevel];
                    geo.setAttribute("position", new BufferAttribute(vNum(gi.p), 3));
                    geo.setAttribute("normal", new BufferAttribute(vNum(gi.n), 3));
                    geo.setAttribute("uv", new BufferAttribute(vNum(gi.uv), 2));
                    geo.setAttribute("aTree", new BufferAttribute(vNum(gi.at), 4));
                    geo.setAttribute("aTreeFar", new BufferAttribute(vNum(gi.af), 4));
                    geo.setIndex(new BufferAttribute(vNumIdx(gi.idx), 1));
                } else {
                    var gc:Object = geos[12];
                    geo.setAttribute("position", new BufferAttribute(vNum(gc.p), 3));
                    geo.setIndex(new BufferAttribute(vNumIdx(gc.idx), 1));
                }
                var nCap:int = _cap[b];
                var da:BufferAttribute = new BufferAttribute(new Vector.<Number>(nCap * 4, false), 4); da.divisor = 1;
                var pa:BufferAttribute = new BufferAttribute(new Vector.<Number>(nCap * 4, false), 4); pa.divisor = 1;
                var sa:BufferAttribute = new BufferAttribute(new Vector.<Number>(nCap * 4, false), 4); sa.divisor = 1;
                geo.setAttribute("aTreeData", da);
                geo.setAttribute("aTreePlace", pa);
                geo.setAttribute("aTreeScale", sa);
                geo.instanceCount = 0;
                var m:Mesh = new Mesh(geo, b < 12 ? _geoMat : _impMats[b - 12] as ShaderMaterial);
                m.name = (b < 12 ? ("tree-b45-lod" + (b & 1) + "-t" + (b >> 1)) : ("tree-b45-imp" + (b - 12)));
                m.castShadow = true;
                m.receiveShadow = true;
                m.frustumCulled = false;
                m.visible = false;
                var udB:Dictionary = new Dictionary(); udB["b45Bucket"] = b; m.userData = udB;
                root.add(m);
                _meshes[b] = m; _geosB[b] = geo;
                _dAttrs[b] = da; _pAttrs[b] = pa; _sAttrs[b] = sa;
            }

            buildBoroughAndPits(d);
            _builtMeshes = true;

            // Initial Midtown view (reference initial camera) so precompile sees populated trees.
            update(0, 10, 140, 0.0, true, null);
            // Wire custom CSM caster materials: wind-morphed alpha-tested leaf/branches + impostor cards.
            if (_sunShadow != null) {
                var self:CityTrees = this;
                _sunShadow.customShadowMaterial = function(dm:Mesh):ShaderMaterial {
                    return self.shadowMaterialFor(dm);
                };
                _sunShadow.invalidateShadowCasters();
            }
            statsText = "trees=" + totalTrees + " buckets=18 boroughC=2592 boroughT=2592 pits=55494 buildMs=" + (getTimer() - t0);
        }

        public function cellCount():int { return _cells.length; }

        public function bucketMesh(b:int):Mesh
        {
            return (b >= 0 && b < 18) ? (_meshes[b] as Mesh) : null;
        }

        public function shadowMaterialFor(dm:Mesh):ShaderMaterial
        {
            if (dm == null || dm.userData == null || dm.userData["b45Bucket"] == null) return null;
            var b:int = int(dm.userData["b45Bucket"]);
            customCasterDraws++;
            if (b < 12) return _geoShadow;
            return _impShadowMats[b - 12] as ShaderMaterial;
        }

        private function buildBoroughAndPits(d:Object):void
        {
            var bor:Object = d["borough"];
            if (bor != null) {
                var can:Object = bor["canopy"];
                var cp:Vector.<Number> = vNum(can.p), cn:Vector.<Number> = vNum(can.n), ci:Vector.<Number> = vNum(can.inst);
                var cnCount:int = int(can.count);
                var cg:InstancedBufferGeometry = new InstancedBufferGeometry();
                cg.setAttribute("position", new BufferAttribute(cp, 3));
                cg.setAttribute("normal", new BufferAttribute(cn, 3));
                var seq:Vector.<Number> = new Vector.<Number>(int(cp.length / 3), true);
                for (var q:int = 0; q < seq.length; q++) seq[q] = q;
                cg.setIndex(new BufferAttribute(seq, 1));
                var cPlace:Vector.<Number> = new Vector.<Number>(cnCount * 4, true);
                var cScale:Vector.<Number> = new Vector.<Number>(cnCount * 4, true);
                var cCol:Vector.<Number> = new Vector.<Number>(cnCount * 4, true);
                for (var i:int = 0; i < cnCount; i++) {
                    cPlace[i*4] = ci[i*10]; cPlace[i*4+1] = ci[i*10+1]; cPlace[i*4+2] = ci[i*10+2]; cPlace[i*4+3] = ci[i*10+3];
                    cScale[i*4] = ci[i*10+4]; cScale[i*4+1] = ci[i*10+5]; cScale[i*4+2] = ci[i*10+6]; cScale[i*4+3] = 1.0;
                    cCol[i*4] = ci[i*10+7]; cCol[i*4+1] = ci[i*10+8]; cCol[i*4+2] = ci[i*10+9]; cCol[i*4+3] = 1.0;
                }
                var a1:BufferAttribute = new BufferAttribute(cPlace, 4); a1.divisor = 1;
                var a2:BufferAttribute = new BufferAttribute(cScale, 4); a2.divisor = 1;
                var a3:BufferAttribute = new BufferAttribute(cCol, 4); a3.divisor = 1;
                cg.setAttribute("iPlace", a1); cg.setAttribute("iScale", a2); cg.setAttribute("iColor", a3);
                cg.instanceCount = cnCount;
                var cm:Mesh = new Mesh(cg, NycTreeShaders.simpleForwardMaterial("tree-b45-borough-crown", null, 0.86, true, true, false));
                cm.name = "tree-b45-borough-crown"; cm.castShadow = false; cm.receiveShadow = true; cm.frustumCulled = false;
                root.add(cm);

                var trk:Object = bor["trunk"];
                var tp:Vector.<Number> = vNum(trk.p), tn:Vector.<Number> = vNum(trk.n), ti:Vector.<Number> = vNum(trk.inst);
                var tnCount:int = int(trk.count);
                var tg:InstancedBufferGeometry = new InstancedBufferGeometry();
                tg.setAttribute("position", new BufferAttribute(tp, 3));
                tg.setAttribute("normal", new BufferAttribute(tn, 3));
                tg.setIndex(new BufferAttribute(vNumIdx(trk.idx), 1));
                var tPlace:Vector.<Number> = new Vector.<Number>(tnCount * 4, true);
                var tScale:Vector.<Number> = new Vector.<Number>(tnCount * 4, true);
                for (var j:int = 0; j < tnCount; j++) {
                    tPlace[j*4] = ti[j*7]; tPlace[j*4+1] = ti[j*7+1]; tPlace[j*4+2] = ti[j*7+2]; tPlace[j*4+3] = ti[j*7+3];
                    tScale[j*4] = ti[j*7+4]; tScale[j*4+1] = ti[j*7+5]; tScale[j*4+2] = ti[j*7+6]; tScale[j*4+3] = 1.0;
                }
                var t1:BufferAttribute = new BufferAttribute(tPlace, 4); t1.divisor = 1;
                var t2:BufferAttribute = new BufferAttribute(tScale, 4); t2.divisor = 1;
                tg.setAttribute("iPlace", t1); tg.setAttribute("iScale", t2);
                tg.instanceCount = tnCount;
                var tm:Mesh = new Mesh(tg, NycTreeShaders.simpleForwardMaterial("tree-b45-borough-trunk", [0.04, 0.031, 0.023], 0.92, false, true, false));
                tm.name = "tree-b45-borough-trunk"; tm.castShadow = false; tm.receiveShadow = true; tm.frustumCulled = false;
                root.add(tm);
            }

            var pits:Object = d["pits"];
            if (pits != null) {
                var kinds:Array = ["curb", "soil", "grate"];
                var cols:Array = [[0.0648033, 0.0612461, 0.0544803], [0.017642, 0.0116122, 0.0069954], [0.0069954, 0.0065121, 0.0060488]];
                for (var pk:int = 0; pk < 3; pk++) {
                    var po:Object = pits[kinds[pk]];
                    if (po == null) continue;
                    var pg:InstancedBufferGeometry = new InstancedBufferGeometry();
                    pg.setAttribute("position", new BufferAttribute(vNum(po.p), 3));
                    pg.setAttribute("normal", new BufferAttribute(vNum(po.n), 3));
                    pg.setIndex(new BufferAttribute(vNumIdx(po.idx), 1));
                    var pc:int = int(po.count);
                    var pinst:Vector.<Number> = vNum(po.inst);
                    var m0:Vector.<Number> = new Vector.<Number>(pc * 4, true);
                    var m1:Vector.<Number> = new Vector.<Number>(pc * 4, true);
                    var m2:Vector.<Number> = new Vector.<Number>(pc * 4, true);
                    var m3:Vector.<Number> = new Vector.<Number>(pc * 4, true);
                    for (var r:int = 0; r < pc; r++) {
                        var s0:int = r * 16;
                        m0[r*4] = pinst[s0]; m0[r*4+1] = pinst[s0+1]; m0[r*4+2] = pinst[s0+2]; m0[r*4+3] = pinst[s0+3];
                        m1[r*4] = pinst[s0+4]; m1[r*4+1] = pinst[s0+5]; m1[r*4+2] = pinst[s0+6]; m1[r*4+3] = pinst[s0+7];
                        m2[r*4] = pinst[s0+8]; m2[r*4+1] = pinst[s0+9]; m2[r*4+2] = pinst[s0+10]; m2[r*4+3] = pinst[s0+11];
                        m3[r*4] = pinst[s0+12]; m3[r*4+1] = pinst[s0+13]; m3[r*4+2] = pinst[s0+14]; m3[r*4+3] = pinst[s0+15];
                    }
                    var b0:BufferAttribute = new BufferAttribute(m0, 4); b0.divisor = 1;
                    var b1:BufferAttribute = new BufferAttribute(m1, 4); b1.divisor = 1;
                    var b2:BufferAttribute = new BufferAttribute(m2, 4); b2.divisor = 1;
                    var b3:BufferAttribute = new BufferAttribute(m3, 4); b3.divisor = 1;
                    pg.setAttribute("iM0", b0); pg.setAttribute("iM1", b1); pg.setAttribute("iM2", b2); pg.setAttribute("iM3", b3);
                    pg.instanceCount = pc;
                    var pm:Mesh = new Mesh(pg, NycTreeShaders.simpleForwardMaterial("tree-b45-pit-" + kinds[pk], cols[pk] as Array, 0.9, false, false, true));
                    pm.name = "tree-b45-pit-" + kinds[pk]; pm.castShadow = false; pm.receiveShadow = true; pm.frustumCulled = false;
                    root.add(pm);
                }
            }
        }

        private static function levelsAt(d2:Number, cutoff:Number):int
        {
            var base:int = d2 < 576.0 ? 1 : (d2 < 4900.0 ? 2 : 0);
            if (d2 >= 2304.0 && d2 < cutoff * cutoff) base |= 4;
            return base;
        }

        private function pushInstance(ti:int, l:int):void
        {
            var type6:int = _instType[ti * 2];
            var b:int = (l == 2) ? (12 + type6) : (type6 * 2 + l);
            var c:int = _cnt[b];
            if (c >= _cap[b]) { overflowCount++; return; }
            var sBase:int = ti * 12, dBase:int = c * 4;
            var dArr:Vector.<Number> = (_dAttrs[b] as BufferAttribute).array as Vector.<Number>;
            var pArr:Vector.<Number> = (_pAttrs[b] as BufferAttribute).array as Vector.<Number>;
            var sArr:Vector.<Number> = (_sAttrs[b] as BufferAttribute).array as Vector.<Number>;
            var id:Vector.<Number> = _instData;
            dArr[dBase] = id[sBase]; dArr[dBase + 1] = id[sBase + 1]; dArr[dBase + 2] = id[sBase + 2]; dArr[dBase + 3] = id[sBase + 3];
            pArr[dBase] = id[sBase + 4]; pArr[dBase + 1] = id[sBase + 5]; pArr[dBase + 2] = id[sBase + 6]; pArr[dBase + 3] = id[sBase + 7];
            sArr[dBase] = id[sBase + 8]; sArr[dBase + 1] = id[sBase + 9]; sArr[dBase + 2] = id[sBase + 10]; sArr[dBase + 3] = id[sBase + 11];
            _cnt[b] = c + 1;
        }

        public function update(camX:Number, camY:Number, camZ:Number, timeSec:Number, force:Boolean = false, ls:Object = null):void
        {
            if (!_builtMeshes) return;
            _camX = camX; _camY = camY; _camZ = camZ;

            // Camera height controls draw cutoffs (recomputed every frame like treeField.update).
            var aloft:Number = (camY - 40.0) / 80.0;
            if (aloft < 0) aloft = 0; else if (aloft > 1) aloft = 1;
            var lo0:Number = Math.min(Number(MAX_DIST[0]), LOW_CUTOFF);
            var lo1:Number = Math.min(Number(MAX_DIST[1]), LOW_CUTOFF);
            var lo2:Number = Math.min(Number(MAX_DIST[2]), LOW_CUTOFF);
            var c0:Number = lo0 + (Number(MAX_DIST[0]) - lo0) * aloft;
            var c1:Number = lo1 + (Number(MAX_DIST[1]) - lo1) * aloft;
            var c2:Number = lo2 + (Number(MAX_DIST[2]) - lo2) * aloft;
            cutoffs[0] = c0; cutoffs[1] = c1; cutoffs[2] = c2;

            setLightUniforms(_geoMat, camX, camY, camZ, timeSec, ls, c0, c1, c2);
            setLightUniforms(_geoShadow, camX, camY, camZ, timeSec, ls, c0, c1, c2);
            for (var im:int = 0; im < 6; im++) {
                setLightUniforms(_impMats[im] as ShaderMaterial, camX, camY, camZ, timeSec, ls, c0, c1, c2);
                setLightUniforms(_impShadowMats[im] as ShaderMaterial, camX, camY, camZ, timeSec, ls, c0, c1, c2);
            }

            var dcx:Number = camX - _lastCamX, dcy:Number = camY - _lastCamY, dcz:Number = camZ - _lastCamZ;
            if (!force && (dcx * dcx + dcy * dcy + dcz * dcz) < 16.0) return;
            _lastCamX = camX; _lastCamY = camY; _lastCamZ = camZ;

            
            for (var b:int = 0; b < 18; b++) _cnt[b] = 0;
            var nC:int = _cells.length;
            for (var ci:int = 0; ci < nC; ci++) {
                var cell:Object = _cells[ci];
                var dxC:Number = Number(cell.cx) - camX, dyC:Number = Number(cell.cy) - camY, dzC:Number = Number(cell.cz) - camZ;
                var centerDist:Number = Math.sqrt(dxC * dxC + dyC * dyC + dzC * dzC);
                var rad:Number = Number(cell.radius);
                var minD:Number = centerDist - rad; if (minD < 0) minD = 0;
                var maxD:Number = centerDist + rad;
                var lvMin:int = levelsAt(minD * minD, Number(cutoffs[int(cell.firstTier)]));
                var lvMax:int = levelsAt(maxD * maxD, Number(cutoffs[int(cell.lastTier)]));
                var trees:Vector.<int> = cell.trees as Vector.<int>;
                var tn:int = trees.length;
                if (lvMin == lvMax) {
                    if (lvMin != 0) {
                        for (var k0:int = 0; k0 < tn; k0++) {
                            var ti0:int = trees[k0];
                            _lod[ti0] = lvMin;
                            if ((lvMin & 1) != 0) pushInstance(ti0, 0);
                            if ((lvMin & 2) != 0) pushInstance(ti0, 1);
                            if ((lvMin & 4) != 0) pushInstance(ti0, 2);
                        }
                    }
                } else {
                    var cutArr:Array = [c0, c1, c2];
                    for (var k:int = 0; k < tn; k++) {
                        var ti:int = trees[k];
                        var dx:Number = Number(_instData[ti * 12 + 4]) - camX;
                        var dy:Number = (Number(_instData[ti * 12 + 5]) + TREE_CENTER) - camY;
                        var dz:Number = Number(_instData[ti * 12 + 6]) - camZ;
                        var mask:int = levelsAt(dx * dx + dy * dy + dz * dz, Number(cutArr[_instType[ti * 2 + 1]]));
                        _lod[ti] = mask;
                        if ((mask & 1) != 0) pushInstance(ti, 0);
                        if ((mask & 2) != 0) pushInstance(ti, 1);
                        if ((mask & 4) != 0) pushInstance(ti, 2);
                    }
                }
            }
            
            for (var b2:int = 0; b2 < 18; b2++) {
                var nB:int = _cnt[b2];
                var m:Mesh = _meshes[b2] as Mesh;
                var ig:InstancedBufferGeometry = _geosB[b2] as InstancedBufferGeometry;
                m.visible = (nB > 0);
                ig.instanceCount = nB;
                if (nB != _prevN[b2] || nB > 0) {
                    (_dAttrs[b2] as BufferAttribute).needsUpdate = true;
                    (_pAttrs[b2] as BufferAttribute).needsUpdate = true;
                    (_sAttrs[b2] as BufferAttribute).needsUpdate = true;
                }
                _prevN[b2] = nB;
            }
            var tot0:int = 0, tot1:int = 0, tot2:int = 0;
            for (var bb:int = 0; bb < 12; bb++) {
                if ((bb & 1) == 0) tot0 += _cnt[bb]; else tot1 += _cnt[bb];
            }
            for (var b3:int = 12; b3 < 18; b3++) tot2 += _cnt[b3];
            lastLodCounts = [tot0, tot1, tot2];
            
            lastRebuilds++;
        }

        public function forceLodRebuild(x:Number, y:Number, z:Number):Array
        {
            
            update(x, y, z, 0.0, true, null);
            
            return [lastLodCounts[0], lastLodCounts[1], lastLodCounts[2]];
        }

        private static function setLightUniforms(m:ShaderMaterial, cx:Number, cy:Number, cz:Number, timeSec:Number, ls:Object, c0:Number, c1:Number, c2:Number):void
        {
            if (m == null || m.uniforms == null) return;
            var u:Object = m.uniforms;
            if (u["uTime"] != null) (u["uTime"] as Object)["value"] = timeSec;
            if (u["uTreeViewPos"] != null) (u["uTreeViewPos"] as Object)["value"] = [cx, cy, cz];
            if (u["uCutoffs"] != null) (u["uCutoffs"] as Object)["value"] = [c0, c1, c2];
            if (ls != null && u["uTreeSunDir"] != null) {
                var ld:Array = ls["lightDir"] as Array;
                var lc:Array = ls["lightColor"] as Array;
                var hs:Array = ls["hemiSky"] as Array;
                var hg:Array = ls["hemiGround"] as Array;
                var li:Number = Number(ls["lightIntensity"]);
                var hi:Number = Number(ls["hemiIntensity"]);
                if (ld != null && ld.length >= 3) (u["uTreeSunDir"] as Object)["value"] = [Number(ld[0]), Number(ld[1]), Number(ld[2])];
                if (lc != null && u["uTreeLightColor"] != null && lc.length >= 3) (u["uTreeLightColor"] as Object)["value"] = [Number(lc[0]) * li, Number(lc[1]) * li, Number(lc[2]) * li];
                if (hs != null && u["uTreeHemiSky"] != null && hs.length >= 3) (u["uTreeHemiSky"] as Object)["value"] = [Number(hs[0]) * hi, Number(hs[1]) * hi, Number(hs[2]) * hi];
                if (hg != null && u["uTreeHemiGround"] != null && hg.length >= 3) (u["uTreeHemiGround"] as Object)["value"] = [Number(hg[0]) * hi, Number(hg[1]) * hi, Number(hg[2]) * hi];
                if (ls["envIntensity"] != null && u["uTreeEnvIntensity"] != null) (u["uTreeEnvIntensity"] as Object)["value"] = Number(ls["envIntensity"]);
            }
        }
    }
}
