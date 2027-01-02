// CityB44 -- batch 44 orchestrator: loads b44-tex.bin and b44-city.binz in parallel
// from assets/nyc/v2/ (web relative URL or native app directory), decodes the BDF1
// graph in place (ByteArray.uncompress), builds exact reference Manhattan facades
// (37,353 surveyed + 613 TOWERS towerRecords + 8-shape roofs + storefronts), landmarks
// (PBR parts, Chrysler sunburst crown, MetLife sign, boxLocal twins), Central Park
// LiDAR terrain/water/PBR props, all-borough land-use & granite bulkhead carpet, 117,731
// outer borough buildings in 214 pre-chunked 1600 m instanced batches, plus streaming
// fire escapes and roof equipment around the camera focus.
//
// Retirement of superseded approximation layers happens ONLY after both downloads
// have succeeded and BEFORE uncompress/decode, freeing their CPU heap first to keep
// 32-bit peak virtual memory bounded. Every mesh self-culls via CameraPlanes + XZ
// distance because NycDeferred never frustum-culls G-buffer meshes on its own.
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
    import flash.utils.getTimer;
    import flash.system.System;

    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.geometries.PlaneGeometry;

    public class CityB44
    {
        public var root:Group = new Group();
        public var ready:Boolean = false;
        public var statsText:String = "";
        public var cityTowersGroup:Group;

        private var _cull:Array = [];
        private var _fe:FireEscapes = null;
        private var _roof:NycRoofEquip = null;
        private var _waterMat:ShaderMaterial = null;
        private var _texReady:Boolean = false;
        private var _cityReady:Boolean = false;
        private var _built:Boolean = false;
        private var _cityData:Object = null;
        private var _onReady:Function = null;
        private var _onError:Function = null;
        private var _beforeBuild:Function = null;
        private var _lastCullX:Number = NaN, _lastCullZ:Number = NaN;
        private var _lastCullAt:int = 0;

        public var cullRecords:int = 0;
        public var culledVisible:int = 0;
        public var fireNearInstances:int = 0;

        public static function defaultBaseUrl(isWeb:Boolean):String
        {
            if (isWeb) return "./assets/nyc/v2/";
            return "file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/") + "/";
        }

        // When true, legacy approximate layers superseded by batch-44 exact geometry are not built.
        public static var replacesLegacy:Boolean = true;

        public function load(c:Context3D, onBeforeBuild:Function, onReady:Function, onError:Function, baseUrl:String = ""):void
        {
            _beforeBuild = onBeforeBuild;
            _onReady = onReady;
            _onError = onError;
            root.name = "b44-city";
            var isWeb:Boolean = c != null && c.driverInfo != null && c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var base:String = baseUrl != "" ? baseUrl : defaultBaseUrl(isWeb);
            if (base.charAt(base.length - 1) != "/") base += "/";

            NycB44Tex.load(c, function():void {
                _texReady = true;
                trace("[CityB44] b44-tex.bin ready");
                maybeBuild();
            }, function(errT:Error):void {
                if (_onError != null) _onError(new Error("b44-tex: " + (errT != null ? errT.message : "?")));
            }, base);

            var url:String = base + "b44-city.binz";
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void {
                try {
                    var ba:ByteArray = e.target.data as ByteArray;
                    trace("[CityB44] b44-city.binz downloaded bytes=" + ba.length);
                    _cityData = { ba: ba };
                    _cityReady = true;
                    maybeBuild();
                } catch (errD:Error) {
                    if (_onError != null) _onError(errD);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
                if (_onError != null) _onError(new Error("b44-city IO error: " + url));
            });
            loader.load(new URLRequest(url));
        }

        private function maybeBuild():void
        {
            if (_built || !_texReady || !_cityReady || _cityData == null) return;
            _built = true;
            try {
                var tStart:int = getTimer();
                // Free superseded approximation meshes & GC their CPU vectors BEFORE decoding 334MB BDF.
                if (_beforeBuild != null) _beforeBuild();

                var ba:ByteArray = _cityData.ba as ByteArray;
                ba.position = 0;
                var tDec:int = getTimer();
                var rdr:BdfReader = BdfReader.fromCompressed(ba);
                var d:Object = rdr.read();
                _cityData = null;
                ba.clear();
                System.gc();
                var tAfterDec:int = getTimer() - tDec;
                trace("[CityB44] BDF decoded in " + tAfterDec + " ms; building GPU geometries...");

                buildAll(d);
                d = null;
                System.gc();
                ready = true;
                cullRecords = _cull.length;
                statsText = "b44: chunks+inst=" + _cull.length + ", fe/feInst=" +
                    (_fe != null ? _fe.lastTotalInstances : 0) + ", buildMs=" + (getTimer() - tStart) +
                    " (decode " + tAfterDec + " ms)";
                trace("[CityB44] READY " + statsText);
                if (_onReady != null) _onReady(this);
            } catch (err:Error) {
                trace("[CityB44] build EXCEPTION: " + err.message + "\n" + err.getStackTrace());
                if (_onError != null) _onError(err);
            }
        }

        private function buildAll(d:Object):void
        {
            var meta:Object = d["meta"] as Object;
            var t0:int = getTimer();

            // 1) TOWERS + surveyed facades + roofs + shop quads + landmark boxLocal twins.
            cityTowersGroup = new Group();
            cityTowersGroup.name = "city-towers-b44";
            root.add(cityTowersGroup);
            var msgW:String = CityTowers.buildWalls(cityTowersGroup, d, _cull);

            var shopChunks:Array = d["sbShop"] as Array;
            var shopMat:Material = NycFacadeMaterials.storefrontMaterial();
            for (var si:int = 0; si < shopChunks.length; si++) {
                var sc:Object = shopChunks[si];
                var sm:Mesh = addMesh(cityTowersGroup, CityTowers.makeChunkGeo(sc, 3), shopMat, "b44-shop-wall#" + si);
                CityTowers.pushCull(_cull, sm, sc.bb as Array, 14000.0);
                CityTowers.releaseChunk(sc);
            }
            CityTowers.buildLandmarkBoxes(cityTowersGroup, d, _cull);

            // 2) Landmarks PBR parts + Chrysler crown + MetLife illuminated sign.
            buildPbrChunks(d["lmPbr"] as Array, "b44-lm-pbr", 30000.0, cityTowersGroup);
            var cc:Array = d["chryslerCrown"] as Array;
            var crownMat:ShaderMaterial = NycB44Shaders.crownMat();
            for (var ci:int = 0; ci < cc.length; ci++) {
                var crc:Object = cc[ci];
                var crm:Mesh = addMesh(cityTowersGroup, CityTowers.makeChunkGeo(crc, 2), crownMat, "b44-chrysler-crown#" + ci);
                CityTowers.pushCull(_cull, crm, crc.bb as Array, 40000.0);
                CityTowers.releaseChunk(crc);
            }
            var ms:Array = d["metSign"] as Array;
            var msMat:ShaderMaterial = NycB44Shaders.metSignMat();
            NycB44Tex.bind(msMat, "uMetLife", "bMetLife");
            for (var mi:int = 0; mi < ms.length; mi++) {
                var msc:Object = ms[mi];
                var msm:Mesh = addMesh(cityTowersGroup, CityTowers.makeChunkGeo(msc, 2), msMat, "b44-met-sign#" + mi);
                CityTowers.pushCull(_cull, msm, msc.bb as Array, 40000.0);
                CityTowers.releaseChunk(msc);
            }

            // 3) Borough land use carpet + granite bulkhead.
            var landM:ShaderMaterial = NycB44Shaders.landMat(meta["zones"] as Array, meta["landLU"] as Object);
            NycB44Tex.bind(landM, "uLandUse", "bLandUse");
            NycB44Tex.bind(landM, "uZone", "bZone");
            buildChunkList(d["bLand"] as Array, landM, 2, "b44-bland", 60000.0);
            buildChunkList(d["bBulk"] as Array, NycB44Shaders.bulkMat(), 2, "b44-bulk", 60000.0);

            // 4) Metro-wide baked PBR (bridges, piers, park/bridge instanced pieces, props).
            buildPbrChunks(d["bPbr"] as Array, "b44-pbr", 35000.0, root);

            // 5) Central Park LiDAR terrain, water, park PBR items.
            var parkTerrMat:Material = NycFacadeMaterials.groundParkMaterial();
            buildChunkList(d["parkTerrain"] as Array, parkTerrMat, 2, "b44-park-terrain", 30000.0);
            buildPbrChunks(d["parkPbr"] as Array, "b44-park-pbr", 30000.0, root);
            var pb:Array = d["parkBounds"] as Array;
            if (pb == null) pb = [-845.1, -5491.2, -13.6, -1397.5];
            var harY:Number = d["harbourY"] != null ? Number(d["harbourY"]) : -2.2;
            var wMat:ShaderMaterial = NycB44Shaders.waterMat(harY, pb);
            NycB44Tex.bind(wMat, "uWaterWave", "bWaterWave");
            _waterMat = wMat;
            buildChunkList(d["parkWater"] as Array, wMat, 2, "b44-park-water", 40000.0);
            // Reference city-grid.js:1383 harbour water sheet at ISLAND_BOUNDS.waterLevel (-2.2 m).
            var hm:Mesh = new Mesh(new PlaneGeometry(60000, 60000, 1, 1), wMat);
            hm.rotation.x = -Math.PI * 0.5;
            hm.position.y = harY;
            hm.name = "b44-harbour-water";
            hm.castShadow = false;
            hm.receiveShadow = false;
            hm.frustumCulled = false;
            root.add(hm);
            pushWaterCull(hm, harY);

            // 6) 117,731 outer borough buildings in 214 spatial 1600 m instanced chunks.
            var outerBoxC:Object = d["outerBox"] as Object;
            var basePos:BufferAttribute = new BufferAttribute(outerBoxC.p as Vector.<Number>, 3);
            var baseNrm:BufferAttribute = new BufferAttribute(outerBoxC.n as Vector.<Number>, 3);
            var baseIdx:BufferAttribute = new BufferAttribute(outerBoxC.i as Vector.<Number>, 1);
            var outerM:ShaderMaterial = NycB44Shaders.outerMat();
            var oChunks:Array = d["outerChunks"] as Array;
            var outerGroup:Group = new Group();
            outerGroup.name = "b44-outer-buildings";
            root.add(outerGroup);
            var outerInstTotal:int = 0;
            for (var oi:int = 0; oi < oChunks.length; oi++) {
                var oc:Object = oChunks[oi];
                var og:BufferGeometry = new BufferGeometry();
                og.setAttribute("position", basePos);
                og.setAttribute("normal", baseNrm);
                og.setIndex(baseIdx);
                var nI:int = int(oc.count);
                var xa:BufferAttribute = new BufferAttribute(oc.xf as Vector.<Number>, 4); xa.divisor = 1;
                var sa:BufferAttribute = new BufferAttribute(oc.sz as Vector.<Number>, 4); sa.divisor = 1;
                var ca:BufferAttribute = new BufferAttribute(oc.col as Vector.<Number>, 4); ca.divisor = 1;
                og.setAttribute("iXform", xa);
                og.setAttribute("iSize", sa);
                og.setAttribute("iColor", ca);
                var om:Mesh = new Mesh(og, outerM);
                om.name = "b44-outer#" + oi;
                om.castShadow = false;
                om.receiveShadow = true;
                om.frustumCulled = false;
                outerGroup.add(om);
                // No distance limit for outer skyline chunks (frustum-only), so skyline views see far boroughs.
                CityTowers.pushCull(_cull, om, oc.bb as Array, 90000.0);
                oc.xf = null; oc.sz = null; oc.col = null; oc.bb = null;
                outerInstTotal += nI;
            }

            // 7) Streaming fire escapes and rooftop/sidewalk equipment.
            _fe = new FireEscapes(root, d["feLand"] as Object, d["feWhole"] as Object, d["fePlacements"] as Vector.<Number>);
            _roof = new NycRoofEquip(root, d);
            d["feLand"] = null; d["feWhole"] = null; d["wtParts"] = null;

            trace("[CityB44] build parts ms=" + (getTimer() - t0) + " | " + msgW +
                " | outerInstances=" + outerInstTotal + " in " + oChunks.length + " chunks | shopChunks=" + shopChunks.length);
        }

        private function pushWaterCull(hm:Mesh, harY:Number):void
        {
            _cull.push({ m: hm, x0: -30000.0, y0: harY - 1.0, z0: -30000.0, x1: 30000.0, y1: harY + 1.0, z1: 30000.0, lim: 1e9 });
        }

        private function buildPbrChunks(list:Array, prefix:String, lim:Number, parent:Group):void
        {
            if (list == null) return;
            for (var i:int = 0; i < list.length; i++) {
                var c:Object = list[i];
                var mat:Material = NycB44Shaders.staticPbrUniformMat(c.c as Array, c.m as Array);
                var g:BufferGeometry = CityTowers.makeChunkGeo(c, 4);
                var m:Mesh = addMesh(parent, g, mat, prefix + "#" + i);
                CityTowers.pushCull(_cull, m, c.bb as Array, lim);
                CityTowers.releaseChunk(c);
            }
        }

        private function buildChunkList(list:Array, mat:Material, mode:int, prefix:String, lim:Number):void
        {
            if (list == null) return;
            for (var i:int = 0; i < list.length; i++) {
                var c:Object = list[i];
                var g:BufferGeometry = CityTowers.makeChunkGeo(c, mode);
                var m:Mesh = addMesh(root, g, mat, prefix + "#" + i);
                CityTowers.pushCull(_cull, m, c.bb as Array, lim);
                CityTowers.releaseChunk(c);
            }
        }

        private static function addMesh(parent:Group, g:BufferGeometry, m:Material, name:String):Mesh
        {
            var mesh:Mesh = new Mesh(g, m);
            mesh.name = name;
            mesh.castShadow = false;
            mesh.receiveShadow = true;
            mesh.frustumCulled = false;
            parent.add(mesh);
            return mesh;
        }

        public function update(cam:Object, time:Number, focusX:Number, focusZ:Number):void
        {
            if (!ready || cam == null) return;
            var ce0:Vector.<Number> = cam.matrixWorld != null ? cam.matrixWorld.elements : null;
            if (_waterMat != null && _waterMat.uniforms != null) {
                _waterMat.uniforms["uTime"]["value"] = time;
                if (ce0 != null && ce0.length >= 16) {
                    setU3(_waterMat, "uCamRight", ce0[0], ce0[1], ce0[2]);
                    setU3(_waterMat, "uCamUp", ce0[4], ce0[5], ce0[6]);
                    setU3(_waterMat, "uCamBack", ce0[8], ce0[9], ce0[10]);
                }
            }
            var ce:Vector.<Number> = ce0;
            var cx:Number = ce != null ? ce[12] : focusX;
            var cz:Number = ce != null ? ce[14] : focusZ;

            // Full 6-plane + XZ distance pass (staggered only when far from previous? Keep every frame: ~900 AABBs is <1 ms).
            var pls:Array = CameraPlanes.compute(cam, CameraPlanes.scratch);
            var visCount:int = 0;
            for (var i:int = 0; i < _cull.length; i++) {
                var r:Object = _cull[i];
                var lim:Number = Number(r.lim);
                var dXZ:Number = CameraPlanes.boxDistanceXZ(Number(r.x0), Number(r.z0), Number(r.x1), Number(r.z1), cx, cz);
                var vis:Boolean = dXZ <= lim;
                if (vis && pls != null) {
                    vis = CameraPlanes.boxIn(pls, Number(r.x0), Number(r.y0), Number(r.z0),
                        Number(r.x1), Number(r.y1), Number(r.z1));
                }
                (r.m as Mesh).visible = vis;
                if (vis) visCount++;
            }
            culledVisible = visCount;

            if (_fe != null) _fe.update(focusX, focusZ, cam);
            if (_roof != null) { _roof.update(focusX, focusZ, cam); _roof.applyVisibility(cam); }
        }

        private static function setU3(m:ShaderMaterial, k:String, a:Number, b:Number, c:Number):void
        {
            if (m.uniforms[k] == null) { m.uniforms[k] = { value: [a, b, c] }; return; }
            var arr:Array = m.uniforms[k]["value"] as Array;
            if (arr == null || arr.length != 3) { m.uniforms[k]["value"] = [a, b, c]; return; }
            arr[0] = a; arr[1] = b; arr[2] = c;
        }

        public function summary():Object
        {
            return {
                ready: ready,
                cullRecords: cullRecords,
                culledVisible: culledVisible,
                feCalls: _fe != null ? _fe.updateCalls : 0,
                feInstances: _fe != null ? _fe.lastTotalInstances : 0,
                feVisibleBuckets: _fe != null ? _fe.lastVisibleBuckets : 0,
                roofPools: _roof != null ? _roof.lastDrawPools : 0,
                stats: statsText
            };
        }
    }
}
