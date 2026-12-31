// BdfReader -- AS3 reader for the BDF1 big-endian container written by
// tools/nyc-v2/bdf.cjs (nyc-m36 roadmap v2 batch 33 data pipeline).
//
// Companion to ByteArray.uncompress() for the packed `.binz` files in
// `assets/nyc/v2/`:
//   var ba:ByteArray = event.target.data as ByteArray; // URLLoader BINARY
//   var reader:BdfReader = BdfReader.fromCompressed(ba);
//   var root:Object = reader.read();
//
// Tags and layout must stay in lock-step with tools/nyc-v2/bdf.cjs:
//   0 null | 1 false | 2 true | 3 int32 | 4 double | 5 UTF-8 string
//   6 Array | 7 Object | 8 Vector.<int> | 9 Vector.<Number>(f32) | 10 Vector.<Number>(f64)
// ByteArray's default endian is BIG_ENDIAN, which is what BDF1 writes.
package city
{
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    public class BdfReader
    {
        private var _ba:ByteArray;

        public function BdfReader(ba:ByteArray)
        {
            _ba = ba;
        }

        // Uncompress a `.binz` buffer in place and verify the 4-byte magic.
        public static function fromCompressed(ba:ByteArray):BdfReader
        {
            ba.uncompress();
            return fromUncompressed(ba);
        }

        public static function fromUncompressed(ba:ByteArray):BdfReader
        {
            ba.endian = Endian.BIG_ENDIAN;
            ba.position = 0;
            if (ba.bytesAvailable < 4)
            {
                throw new Error("BdfReader: truncated header");
            }
            var magic:String = ba.readUTFBytes(4);
            if (magic != "BDF1")
            {
                throw new Error("BdfReader: bad magic '" + magic + "'");
            }
            return new BdfReader(ba);
        }

        public function read():*
        {
            var tag:int = _ba.readUnsignedByte();
            if (tag == 0) return null;
            if (tag == 1) return false;
            if (tag == 2) return true;
            if (tag == 3) return _ba.readInt();
            if (tag == 4) return _ba.readDouble();
            if (tag == 5)
            {
                var slen:uint = _ba.readUnsignedInt();
                return _ba.readUTFBytes(slen);
            }
            if (tag == 6)
            {
                var acount:int = int(_ba.readUnsignedInt());
                var arr:Array = new Array(acount);
                for (var i:int = 0; i < acount; i++) arr[i] = read();
                return arr;
            }
            if (tag == 7)
            {
                var ocount:int = int(_ba.readUnsignedInt());
                var o:Object = new Object();
                for (var j:int = 0; j < ocount; j++)
                {
                    var klen:uint = _ba.readUnsignedInt();
                    var key:String = _ba.readUTFBytes(klen);
                    o[key] = read();
                }
                return o;
            }
            if (tag == 8)
            {
                var icount:int = int(_ba.readUnsignedInt());
                var vi:Vector.<int> = new Vector.<int>(icount, true);
                for (var k:int = 0; k < icount; k++) vi[k] = _ba.readInt();
                return vi;
            }
            if (tag == 9)
            {
                var fcount:int = int(_ba.readUnsignedInt());
                var vf:Vector.<Number> = new Vector.<Number>(fcount, true);
                for (var m:int = 0; m < fcount; m++) vf[m] = _ba.readFloat();
                return vf;
            }
            if (tag == 10)
            {
                var dcount:int = int(_ba.readUnsignedInt());
                var vd:Vector.<Number> = new Vector.<Number>(dcount, true);
                for (var n:int = 0; n < dcount; n++) vd[n] = _ba.readDouble();
                return vd;
            }
            throw new Error("BdfReader: unknown tag " + tag);
        }
    }
}
