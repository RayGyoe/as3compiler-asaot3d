package city
{
    // Batch 46 people asset loader (b46-people.binz = BDF1 geometry templates + prepared motion-capture clips;
    // b46-people-tex.binz = B46TEX1 un-premultiplied RGBA atlas). Uses BdfReader like CityTrees.
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.Context3DTextureFilter;
    import flash.display3D.Context3DMipFilter;
    import flash.display3D.Context3DWrapMode;
    import flash.display3D.textures.Texture;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.filesystem.File;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.utils.ByteArray;
    import flash.utils.Dictionary;
    import flash.utils.Endian;
    import flash.utils.getTimer;
    import flash.system.System;

    public class PeopleAssets
    {
        public static var isReady:Boolean = false;
        public static var loading:Boolean = false;

        // lod[lv][m] where m in 0..31 = scanned model, 32 = phone prop, 33 = cup prop
        public static var lod:Array = null;
        // motionByName[0|1][clipName] = { name, frames, length, data:Vector.<Number> } (8 joints x 4 quat components per frame)
        public static var motionByName:Array = [{}, {}];
        public static var motionList:Array = null;
        public static var tones:Array = null;
        public static var modelNames:Array = null;
        public static var atlas:Object = null;
        public static var appProbe:Array = null;

        // rise descriptors as Objects matching reference PRONE_RISE / SUPINE_RISE
        public static var proneRise:Object = null;
        public static var supineRise:Object = null;

        public static var modelCount:int = 32;
        public static var MODEL_PHONE:int = 32;
        public static var MODEL_CUP:int = 33;
        public static var MODEL_COUNT:int = 34;

        public static var textureReady:Boolean = false;
        public static var textureWidth:int = 2048;
        public static var textureHeight:int = 2048;
        private static var _texBytes:ByteArray = null;
        public static var sharedTexture:Texture = null;

        public static function motionFor(female:int):Object
        {
            return motionByName[female != 0 ? 1 : 0];
        }

        public static function template(lv:int, model:int):Object
        {
            if (lod == null || lv < 0 || lv > 2) return null;
            if (model < 0) model = 0;
            if (model >= MODEL_COUNT) model = MODEL_COUNT - 1;
            return lod[lv][model];
        }

        public static function defaultBaseUrl(ctx:Context3D = null):String
        {
            var isWeb:Boolean = ctx != null && ctx.driverInfo != null && ctx.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var base:String = isWeb ? "./assets/nyc/v2/"
                : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/") + "/");
            return base;
        }

        // Load both data packs and build a GPU texture once Context3D is available (or when a context is supplied).
        private static var _pDone:Boolean = false, _tDone:Boolean = false;
        private static var _cbReady:Function = null, _cbErr:Function = null;
        private static var _loadCtx:Context3D = null;

        public static function load(onReady:Function = null, onError:Function = null, baseUrl:String = null, ctx:Context3D = null):void
        {
            if (isReady)
            {
                if (ctx != null) uploadTexture(ctx);
                if (onReady != null) onReady();
                return;
            }
            if (loading) return;
            loading = true;
            _pDone = false; _tDone = false;
            _cbReady = onReady; _cbErr = onError; _loadCtx = ctx;
            var base:String = baseUrl != null ? baseUrl : defaultBaseUrl(ctx);
            if (base.charAt(base.length - 1) != "/") base += "/";

            var l1:URLLoader = new URLLoader();
            l1.dataFormat = URLLoaderDataFormat.BINARY;
            l1.addEventListener(Event.COMPLETE, onPeopleLoaded);
            l1.addEventListener(IOErrorEvent.IO_ERROR, onPeopleIoErr);
            l1.load(new URLRequest(base + "b46-people.binz"));

            var l2:URLLoader = new URLLoader();
            l2.dataFormat = URLLoaderDataFormat.BINARY;
            l2.addEventListener(Event.COMPLETE, onTexLoaded);
            l2.addEventListener(IOErrorEvent.IO_ERROR, onTexIoErr);
            l2.load(new URLRequest(base + "b46-people-tex.binz"));
        }

        private static function loadMaybeFinish():void
        {
            if (_pDone && _tDone)
            {
                isReady = true;
                loading = false;
                trace("[PeopleAssets] ready lod0 templates=" + lod[0].length + " motionSex0Clips=" + motionList[0].length);
                if (_loadCtx != null) uploadTexture(_loadCtx);
                if (_cbReady != null) _cbReady();
            }
        }
        private static function onPeopleLoaded(e:Event):void
        {
            try {
                var t0:int = getTimer();
                var ba:ByteArray = e.target.data as ByteArray;
                parsePeopleBdf(BdfReader.fromCompressed(ba).read());
                ba.clear();
                System.gc();
                trace("[PeopleAssets] b46-people decoded in " + (getTimer() - t0) + " ms");
                _pDone = true;
                loadMaybeFinish();
            } catch (err:Error) {
                loading = false;
                trace("[PeopleAssets] parse b46-people failed: " + err.message + "\n" + err.getStackTrace());
                if (_cbErr != null) _cbErr(err);
            }
        }
        private static function onPeopleIoErr(ev:IOErrorEvent):void
        {
            loading = false;
            if (_cbErr != null) _cbErr(new Error("PeopleAssets IO error b46-people.binz"));
        }
        private static function onTexLoaded(e:Event):void
        {
            try {
                var ba:ByteArray = e.target.data as ByteArray;
                parseTexturePack(ba);
                e.target.data.clear();
                _tDone = true;
                loadMaybeFinish();
            } catch (err:Error) {
                loading = false;
                trace("[PeopleAssets] parse b46-people-tex failed: " + err.message);
                if (_cbErr != null) _cbErr(err);
            }
        }
        private static function onTexIoErr(ev:IOErrorEvent):void
        {
            loading = false;
            if (_cbErr != null) _cbErr(new Error("PeopleAssets IO error b46-people-tex.binz"));
        }

        public static function toNumVec(o:*):Vector.<Number>
        {
            if (o is Vector.<Number>) return o as Vector.<Number>;
            if (o is Vector.<int>) {
                var vi:Vector.<int> = o as Vector.<int>;
                var a:Vector.<Number> = new Vector.<Number>(vi.length, true);
                for (var i:int = 0; i < vi.length; i++) a[i] = vi[i];
                return a;
            }
            if (o is Array) {
                var ar:Array = o as Array;
                var b:Vector.<Number> = new Vector.<Number>(ar.length, true);
                for (var j:int = 0; j < ar.length; j++) b[j] = Number(ar[j]);
                return b;
            }
            throw new Error("PeopleAssets expected numeric vector/array");
        }

        private static function parsePeopleBdf(root:Object):void
        {
            if (root == null || String(root['kind']) != 'b46-people-v1') throw new Error("unexpected b46-people kind");
            atlas = root['atlas'];
            tones = root['tones'] as Array;
            modelNames = root['modelNames'] as Array;
            appProbe = root['appProbe'] as Array;

            // build rise objects with Vector rows for fast solveRise indexing
            var kr:Object = root['keys'];
            proneRise = makeRiseObject(kr['prone']);
            supineRise = makeRiseObject(kr['supine']);

            var rawLod:Array = root['lod'] as Array;
            lod = new Array(3);
            for (var lv:int = 0; lv < 3; lv++) {
                var rowRaw:Array = rawLod[lv] as Array;
                var row:Array = new Array(MODEL_COUNT);
                for (var m:int = 0; m < MODEL_COUNT; m++) {
                    var t:Object = rowRaw[m];
                    row[m] = {
                        nv: int(t['nv']), ni: int(t['ni']),
                        pos: toNumVec(t['pos']), nrm: toNumVec(t['nrm']),
                        uv: toNumVec(t['uv']), skin: toNumVec(t['skin']),
                        idx: toNumVec(t['idx'])
                    };
                }
                lod[lv] = row;
            }

            var rawMot:Array = root['motion'] as Array;
            motionList = new Array(2);
            for (var s:int = 0; s < 2; s++) {
                var arr:Array = rawMot[s] as Array;
                motionList[s] = arr;
                var byName:Object = {};
                for (var c:int = 0; c < arr.length; c++) {
                    var cl:Object = arr[c];
                    var clip:Object = { name: String(cl['name']), frames: int(cl['frames']), length: Number(cl['length']), data: toNumVec(cl['data']) };
                    byName[clip['name']] = clip;
                }
                motionByName[s] = byName;
            }
        }

        private static function makeRiseObject(ko:Object):Object
        {
            var out:Object = { duration: Number(ko['duration']), forward: Number(ko['forward']), kneePole: null, poses: new Vector.<Vector.<Number>>() };
            if (ko['kneePole'] != null) out['kneePole'] = toNumVec(ko['kneePole']);
            var pArr:Array = ko['poses'] as Array;
            var rows:Vector.<Vector.<Number>> = new Vector.<Vector.<Number>>(pArr.length, true);
            for (var i:int = 0; i < pArr.length; i++) rows[i] = toNumVec(pArr[i]);
            out['poses'] = rows;
            return out;
        }

        private static function parseTexturePack(ba:ByteArray):void
        {
            ba.uncompress();
            ba.endian = Endian.BIG_ENDIAN;
            ba.position = 0;
            var magic:String = ba.readUTFBytes(7);
            if (magic != "B46TEX1") throw new Error("bad people tex magic " + magic);
            ba.position = 7;
            textureWidth = int(ba.readUnsignedInt());
            textureHeight = int(ba.readUnsignedInt());
            // remaining bytes are tightly packed BGRA8 starting at byte offset 15 (7 magic + 4 w + 4 h)
            ba.position = 15;
            if (ba.bytesAvailable != textureWidth * textureHeight * 4) throw new Error("unexpected tex payload size " + ba.bytesAvailable);
            // Split R and B for native BGRA context uploads? Context3DNative uploadTextureRegion format "rgba" is supported
            // directly; keep raw RGBA in ByteArray for direct upload via Context3D.uploadTextureFromByteArray / region.
            _texBytes = new ByteArray();
            ba.readBytes(_texBytes, 0, ba.bytesAvailable);
            _texBytes.position = 0;
            ba.clear();
            textureReady = true;
        }

        public static function get textureBytes():ByteArray { return _texBytes; }

        // Upload via Context3DNative so RGBA channel order is consistent native vs Web (see NycTables pattern).
        // Source pack stores BGRA bytes: native fmtId 0 (B8G8R8A8) uploads in place; WebGL2 fmtId 0
        // (GL_RGBA8 + GL_RGBA) needs a one-time BGRA->RGBA swap before uploadTextureRegion.
        public static function uploadTexture(ctx:Context3D):Boolean
        {
            if (!textureReady || _texBytes == null || ctx == null) return false;
            if (sharedTexture != null && _uploadedCtx == ctx) return true;
            var t0:int = getTimer();
            var isWeb:Boolean = ctx.driverInfo != null && ctx.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var payload:ByteArray = _texBytes;
            if (isWeb) {
                var sw:ByteArray = new ByteArray();
                var n:int = textureWidth * textureHeight;
                var src:ByteArray = _texBytes;
                src.position = 0;
                for (var i:int = 0; i < n; i++) {
                    var o:int = i * 4;
                    sw.writeByte(src[o + 2]);
                    sw.writeByte(src[o + 1]);
                    sw.writeByte(src[o]);
                    sw.writeByte(src[o + 3]);
                }
                sw.position = 0;
                payload = sw;
            }
            var c3n:Context3DNative = Context3DNative.fromContext(ctx);
            trace("[PeopleAssets] upload step1 createTexture w=" + textureWidth + " h=" + textureHeight + " payloadLen=" + payload.length);
            sharedTexture = c3n.createTexture(textureWidth, textureHeight, "bgra", false, false);
            trace("[PeopleAssets] upload step2 uploadTextureRegion sharedTex=" + (sharedTexture != null));
            payload.position = 0;
            c3n.uploadTextureRegion(sharedTexture, 0, 0, textureWidth, textureHeight, payload, 0);
            trace("[PeopleAssets] upload step3 done");
            _uploadedCtx = ctx;
            trace("[PeopleAssets] texture uploaded " + textureWidth + "x" + textureHeight + " web=" + isWeb + " ms=" + (getTimer() - t0));
            return true;
        }

        private static var _uploadedCtx:Context3D = null;
    }
}
