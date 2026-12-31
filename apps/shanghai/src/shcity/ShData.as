// ShData.as -- binary fixture reader for assets/shanghai/city.bin (SHC1 v1).
//
// Layout (big-endian, written by tools/gen-shanghai.cjs; keep in sync):
//   magic 'SHC1', i32 version=1, originLon f32, originLat f32,
//   region 4xf32 (x0,z0,x1,z1), eastCore 4xf32, westCore 4xf32
//   2  land quads:   i32 n, n * 8 f32 (xa,la, xb,lb, xb,rb, xa,ra)
//   3  water quads:  i32 n, n * 8 f32
//   4  park tris:    i32 n, n * 6 f32 (x0,z0,x1,z1,x2,z2)
//   5  buildings:    i32 n, per bld: i16 nPts, i8 style, i8 detail, i8 hSrc,
//                    f32 h, f32 cx, f32 cz, nPts * 2 i16 (dx,dz in 0.1 m from c)
//   6  roads:        i32 n, per r: i8 hc, i8 lanes, u16 flags, f32 width, i32 nPts,
//                    nPts * 3 f32 (x, y, z) -- y is height above water (0 m base)
//   7  lane graph:   i32 nNodes, per node (f32 x, f32 z, i32 outStart, i32 outCount),
//                    i32 nEdges, per edge (i32 from, i32 to, f32 len, f32 speed,
//                    i8 allowBus, i32 nPts, nPts * 3 f32 (x,y,z))
//   8  river route:  i32 n, n * 3 f32 (x, z, halfWidth)
//      ferries:      i32 n, n * 4 f32 (ax, az, bx, bz)
//   9  trees:        i32 n, n * 2 f32 (x, z)
//  10  landmarks:    i32 n, per lm: UTF (u16 len + utf8 bytes) key,
//                    f32 x, y, z, yaw, p1, p2, p3
//  11  roofs:        5 style blocks: i32 nTris, nTris * 7 f32 (x0,z0,x1,z1,x2,z2,y)
package shcity
{
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    import asaot.three.loaders.FileLoader;

    public class ShData
    {
        public var lon0:Number, lat0:Number;
        public var rx0:Number, rz0:Number, rx1:Number, rz1:Number;
        public var ex0:Number, ez0:Number, ex1:Number, ez1:Number;
        public var wx0:Number, wz0:Number, wx1:Number, wz1:Number;

        public var landQ:Vector.<Number> = new Vector.<Number>();
        public var waterQ:Vector.<Number> = new Vector.<Number>();
        public var parkT:Vector.<Number> = new Vector.<Number>();

        // Buildings: parallel per-building metadata + flat world-space ring coords.
        public var nB:int = 0;
        public var bN:Vector.<int> = new Vector.<int>();
        public var bStyle:Vector.<int> = new Vector.<int>();
        public var bDetail:Vector.<int> = new Vector.<int>();
        public var bHSrc:Vector.<int> = new Vector.<int>();
        public var bH:Vector.<Number> = new Vector.<Number>();
        public var bStart:Vector.<int> = new Vector.<int>(); // vertex index into bXZ
        public var bCX:Vector.<Number> = new Vector.<Number>();
        public var bCZ:Vector.<Number> = new Vector.<Number>();
        public var bXZ:Vector.<Number> = new Vector.<Number>();

        // Roads
        public var nR:int = 0;
        public var rHC:Vector.<int> = new Vector.<int>();
        public var rLanes:Vector.<int> = new Vector.<int>();
        public var rFlags:Vector.<int> = new Vector.<int>(); // 1 bridge, 2 tunnel, 4 oneway, 8 core, 16 foot
        public var rW:Vector.<Number> = new Vector.<Number>();
        public var rStart:Vector.<int> = new Vector.<int>(); // vertex index into rXYZ
        public var rCnt:Vector.<int> = new Vector.<int>();
        public var rXYZ:Vector.<Number> = new Vector.<Number>();

        // Directed lane graph
        public var nGN:int = 0;
        public var gX:Vector.<Number> = new Vector.<Number>();
        public var gZ:Vector.<Number> = new Vector.<Number>();
        public var gOutStart:Vector.<int> = new Vector.<int>();
        public var gOutCount:Vector.<int> = new Vector.<int>();
        public var nGE:int = 0;
        public var eFrom:Vector.<int> = new Vector.<int>();
        public var eTo:Vector.<int> = new Vector.<int>();
        public var eSpeed:Vector.<Number> = new Vector.<Number>();
        public var eAllowBus:Vector.<int> = new Vector.<int>();
        public var eStart:Vector.<int> = new Vector.<int>(); // vertex index into ePts/eCum
        public var eCnt:Vector.<int> = new Vector.<int>();
        public var ePts:Vector.<Number> = new Vector.<Number>(); // flat x,y,z
        public var eCum:Vector.<Number> = new Vector.<Number>(); // cumulative arc length at each vertex

        public var nRR:int = 0;
        public var rrX:Vector.<Number> = new Vector.<Number>();
        public var rrZ:Vector.<Number> = new Vector.<Number>();
        public var rrHW:Vector.<Number> = new Vector.<Number>();

        public var nF:int = 0;
        public var ferryQ:Vector.<Number> = new Vector.<Number>();

        public var nTrees:int = 0;
        public var treeX:Vector.<Number> = new Vector.<Number>();
        public var treeZ:Vector.<Number> = new Vector.<Number>();

        public var nLM:int = 0;
        public var lmKey:Vector.<String> = new Vector.<String>();
        public var lmX:Vector.<Number> = new Vector.<Number>();
        public var lmY:Vector.<Number> = new Vector.<Number>();
        public var lmZ:Vector.<Number> = new Vector.<Number>();
        public var lmYaw:Vector.<Number> = new Vector.<Number>();
        public var lmP1:Vector.<Number> = new Vector.<Number>();
        public var lmP2:Vector.<Number> = new Vector.<Number>();
        public var lmP3:Vector.<Number> = new Vector.<Number>();

        // Roof triangle soup per facade style (index 0..4): 7 floats per triangle.
        public var roofT:Array = [null, null, null, null, null];

        private var _loadMs:Number = 0;

        public function get loadMs():Number { return _loadMs; }

        public function load(url:String, onReady:Function, onError:Function):void
        {
            var loader:FileLoader = new FileLoader();
            loader.setResponseType("arraybuffer");
            var self:ShData = this;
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
            if (ba == null) throw new Error("ShData: empty ByteArray");
            ba.endian = Endian.BIG_ENDIAN;
            var magic:String = ba.readUTFBytes(4);
            if (magic != "SHC1") throw new Error("ShData: bad magic '" + magic + "'");
            var ver:int = ba.readInt();
            if (ver != 1) throw new Error("ShData: unsupported version " + ver);

            lon0 = ba.readFloat(); lat0 = ba.readFloat();
            rx0 = ba.readFloat(); rz0 = ba.readFloat(); rx1 = ba.readFloat(); rz1 = ba.readFloat();
            ex0 = ba.readFloat(); ez0 = ba.readFloat(); ex1 = ba.readFloat(); ez1 = ba.readFloat();
            wx0 = ba.readFloat(); wz0 = ba.readFloat(); wx1 = ba.readFloat(); wz1 = ba.readFloat();

            var i:int, j:int, k:int, n:int;

            n = ba.readInt();
            landQ.length = n * 8;
            for (i = 0; i < n * 8; i++) landQ[i] = ba.readFloat();

            n = ba.readInt();
            waterQ.length = n * 8;
            for (i = 0; i < n * 8; i++) waterQ[i] = ba.readFloat();

            n = ba.readInt();
            parkT.length = n * 6;
            for (i = 0; i < n * 6; i++) parkT[i] = ba.readFloat();

            nB = ba.readInt();
            bN.length = nB; bStyle.length = nB; bDetail.length = nB; bHSrc.length = nB;
            bH.length = nB; bStart.length = nB; bCX.length = nB; bCZ.length = nB;
            for (i = 0; i < nB; i++) {
                var np:int = ba.readUnsignedShort();
                bN[i] = np;
                bStyle[i] = ba.readUnsignedByte();
                bDetail[i] = ba.readUnsignedByte();
                bHSrc[i] = ba.readUnsignedByte();
                bH[i] = ba.readFloat();
                bCX[i] = ba.readFloat();
                bCZ[i] = ba.readFloat();
                bStart[i] = bXZ.length >> 1;
                for (j = 0; j < np; j++) {
                    var dx:Number = ba.readShort() * 0.1;
                    var dz:Number = ba.readShort() * 0.1;
                    bXZ.push(bCX[i] + dx, bCZ[i] + dz);
                }
            }

            nR = ba.readInt();
            for (i = 0; i < nR; i++) {
                rHC.push(ba.readUnsignedByte());
                rLanes.push(ba.readUnsignedByte());
                rFlags.push(ba.readUnsignedShort());
                rW.push(ba.readFloat());
                var rnp:int = ba.readInt();
                rStart.push(rXYZ.length / 3);
                rCnt.push(rnp);
                for (j = 0; j < rnp * 3; j++) rXYZ.push(ba.readFloat());
            }

            nGN = ba.readInt();
            gX.length = nGN; gZ.length = nGN; gOutStart.length = nGN; gOutCount.length = nGN;
            for (i = 0; i < nGN; i++) {
                gX[i] = ba.readFloat();
                gZ[i] = ba.readFloat();
                gOutStart[i] = ba.readInt();
                gOutCount[i] = ba.readInt();
            }
            nGE = ba.readInt();
            var eCumCur:Number = 0;
            for (i = 0; i < nGE; i++) {
                eFrom.push(ba.readInt());
                eTo.push(ba.readInt());
                var elen:Number = ba.readFloat();
                eSpeed.push(ba.readFloat());
                eAllowBus.push(ba.readUnsignedByte());
                var enp:int = ba.readInt();
                eStart.push(ePts.length / 3);
                eCnt.push(enp);
                var runLen:Number = 0, ox:Number = 0, oy:Number = 0, oz:Number = 0, curX:Number = 0, curY:Number = 0, curZ:Number = 0;
                for (k = 0; k < enp; k++) {
                    curX = ba.readFloat(); curY = ba.readFloat(); curZ = ba.readFloat();
                    if (k > 0) runLen += Math.sqrt((curX - ox) * (curX - ox) + (curY - oy) * (curY - oy) + (curZ - oz) * (curZ - oz));
                    ox = curX; oy = curY; oz = curZ;
                    ePts.push(curX, curY, curZ);
                    eCum.push(runLen);
                }
            }

            nRR = ba.readInt();
            rrX.length = nRR; rrZ.length = nRR; rrHW.length = nRR;
            for (i = 0; i < nRR; i++) {
                rrX[i] = ba.readFloat(); rrZ[i] = ba.readFloat(); rrHW[i] = ba.readFloat();
            }
            nF = ba.readInt();
            ferryQ.length = nF * 4;
            for (i = 0; i < nF * 4; i++) ferryQ[i] = ba.readFloat();

            nTrees = ba.readInt();
            treeX.length = nTrees; treeZ.length = nTrees;
            for (i = 0; i < nTrees; i++) { treeX[i] = ba.readFloat(); treeZ[i] = ba.readFloat(); }

            nLM = ba.readInt();
            for (i = 0; i < nLM; i++) {
                var ulen:int = ba.readUnsignedShort();
                lmKey.push(ba.readUTFBytes(ulen));
                lmX.push(ba.readFloat());
                lmY.push(ba.readFloat());
                lmZ.push(ba.readFloat());
                lmYaw.push(ba.readFloat());
                lmP1.push(ba.readFloat());
                lmP2.push(ba.readFloat());
                lmP3.push(ba.readFloat());
            }

            for (var st:int = 0; st < 5; st++) {
                var rn:int = ba.readInt();
                var rvec:Vector.<Number> = new Vector.<Number>(rn * 7, true);
                for (i = 0; i < rn * 7; i++) rvec[i] = ba.readFloat();
                roofT[st] = rvec;
            }

            _loadMs = new Date().getTime() - t0;
        }

        // Landmark position lookup by key (-1 if absent). Returns index.
        public function findLandmark(key:String):int
        {
            for (var i:int = 0; i < nLM; i++) if (lmKey[i] == key) return i;
            return -1;
        }
    }
}
