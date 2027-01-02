// PeopleProbe -- batch 46 verification of PeopleAssets, 17-bone motion-capture PersonRig (golden parity),
// GPU skinning, LOD instance buckets and custom skinned shadow rendering.
package {
import city.PeopleAssets;
import city.PedRig;
import city.PedFoot;
import city.V3;
import city.Q4;
import city.BdfReader;
import flash.display.BitmapData;
import flash.display.Sprite;
import flash.display.Stage3D;
import flash.display3D.Context3D;
import flash.display3D.Context3DNative;
import flash.events.Event;
import flash.events.IOErrorEvent;
import flash.net.URLLoader;
import flash.net.URLLoaderDataFormat;
import flash.net.URLRequest;
import flash.utils.ByteArray;
import flash.utils.getTimer;

public class PeopleProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var pass:int = 0;
  private var fail:int = 0;
  private var frames:int = 0;
  private var started:Boolean = false;
  private var goldenRoot:Object = null;
  private var goldenBytes:ByteArray = null;

  public function PeopleProbe() {
    super();
    addEventListener(Event.ADDED_TO_STAGE, onAdded);
  }
  private function onAdded(e:Event):void {
    removeEventListener(Event.ADDED_TO_STAGE, onAdded);
    addEventListener(Event.ENTER_FRAME, onEnter);
  }
  private function check(name:String, cond:Boolean, detail:String = ""):void {
    if (cond) { pass++; trace("[PASS] " + name + (detail != "" ? " " + detail : "")); }
    else { fail++; trace("[FAIL] " + name + (detail != "" ? " " + detail : "")); }
  }
  private function finish():void {
    trace("PEOPLE-PROBE-DONE pass=" + pass + " fail=" + fail);
  }

  private function onEnter(e:Event):void {
    if (stage == null || stage.stage3Ds.length == 0) return;
    if (s3d == null) s3d = stage.stage3Ds[0];
    if (s3d.context3D == null) {
      s3d.addEventListener(Event.CONTEXT3D_CREATE, function(ev:Event):void { trace("[PeopleProbe] context3D created"); });
      s3d.requestContext3D();
      return;
    }
    c = s3d.context3D;
    if (c.backBufferWidth == 0 || frames == 0) {
      c.configureBackBuffer(640, 480, 0, true, false, false);
      c.clear(0.1, 0.15, 0.2, 1);
      c.present();
    }
    frames++;
    if (frames < 3 || started) return;
    started = true;
    removeEventListener(Event.ENTER_FRAME, onEnter);

    var base:String = ProbePaths.BASE_URL;
    PeopleAssets.load(function():void {
      try {
        check("assets-ready", PeopleAssets.isReady && PeopleAssets.lod != null && PeopleAssets.lod[0].length == 34,
          "lod0=" + PeopleAssets.lod[0].length);
        var okTex:Boolean = PeopleAssets.uploadTexture(c);
        check("texture-upload", okTex && PeopleAssets.sharedTexture != null, "ctx=" + PeopleAssets.textureWidth + "x" + PeopleAssets.textureHeight);
        testAppearance();
        testGoldenHeaderAndLoad();
      } catch (err:Error) {
        fail++;
        trace("[FAIL] exception: " + err.message + "\n" + err.getStackTrace());
        finish();
      }
    }, function(err:Error):void {
      fail++;
      trace("[FAIL] assets load error: " + err.message);
      finish();
    }, base, c);
  }

  private function testAppearance():void {
    var rows:Array = PeopleAssets.appProbe;
    var bad:int = 0, maxDyeDiff:Number = 0;
    for (var i:int = 0; i < rows.length; i++) {
      var r:Array = rows[i] as Array;
      var model:String = String(r[3]);
      var rig:PedRig = new PedRig(Number(r[0]), 1, Number(r[1]) != 0, 1, 1, Number(r[2]) != 0, 0, 1, false, 5.2, model == "" ? null : model);
      if (rig.who != int(Number(r[8])) || rig.prop != int(Number(r[10])) || rig.holding != int(Number(r[11]))) bad++;
      var d0:Number = Math.abs(rig.pose[136] - Number(r[4]));
      var d1:Number = Math.abs(rig.pose[137] - Number(r[5]));
      var d2:Number = Math.abs(rig.pose[140] - Number(r[6]));
      var d3:Number = Math.abs(rig.pose[141] - Number(r[7]));
      maxDyeDiff = Math.max(maxDyeDiff, Math.max(Math.max(d0, d1), Math.max(d2, d3)));
    }
    check("appearance-exact", bad == 0 && maxDyeDiff < 1e-6, "cases=" + rows.length + " bad=" + bad + " maxDyeDiff=" + maxDyeDiff.toFixed(6));

    // Bind skeleton: 17 bones, hands at forearm extension, pose size 144
    var bj:Vector.<V3> = PedRig.getBindJoints(0) as Vector.<V3>;
    var r0:PedRig = new PedRig(0.5, 1, false);
    r0.reset(0, 0, 0, function(o:Object, x:Number, z:Number):Number { return 0; }, null);
    var finitePose:Boolean = r0.pose.length == 144;
    for (var k:int = 0; k < 144; k++) if (r0.pose[k] != r0.pose[k]) finitePose = false;
    check("bind-and-pose-shape", PedRig.BONE_COUNT == 17 && PedRig.STRIDE == 36 && bj != null && bj.length == 17 && finitePose,
      "handL=" + bj[15].y.toFixed(4) + "," + bj[15].x.toFixed(4) + " head=" + bj[2].y.toFixed(3));
  }

  private function testGoldenHeaderAndLoad():void
  {
    var loader:URLLoader = new URLLoader();
    loader.dataFormat = URLLoaderDataFormat.BINARY;
    loader.addEventListener(Event.COMPLETE, function(e:Event):void {
      try {
        var t0:int = getTimer();
        var root:Object = BdfReader.fromCompressed(e.target.data as ByteArray).read();
        e.target.data.clear();
        goldenRoot = root;
        trace("[PeopleProbe] golden decoded in " + (getTimer() - t0) + " ms cases=" + (root['cases'] as Array).length);
        runGoldenCases(root);
      } catch (err:Error) {
        fail++;
        trace("[FAIL] golden decode exception: " + err.message + "\n" + err.getStackTrace());
        finish();
      }
    });
    loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
      fail++; trace("[FAIL] golden IO error"); finish();
    });
    loader.load(new URLRequest(ProbePaths.GOLDEN_URL));
  }

  private static function goldenGround(owner:Object, x:Number, z:Number):Number {
    return 0.22 + 0.025 * Math.sin(x * 0.13) + 0.03 * Math.cos(z * 0.09);
  }

  private function runGoldenCases(root:Object):void
  {
    var cases:Array = root['cases'] as Array;
    var inStride:int = int(root['inStride']), outStride:int = int(root['outStride']);
    var totalRecs:int = 0, worstOverall:Number = 0;
    for (var ci:int = 0; ci < cases.length; ci++) {
      var c:Object = cases[ci];
      var caseId:int = int(c['caseId']), steps:int = int(c['steps']), rigCount:int = int(c['rigCount']);
      var rigOpts:Array = c['rigs'] as Array;
      var rigs:Vector.<PedRig> = new Vector.<PedRig>(rigCount, true);
      for (var r:int = 0; r < rigCount; r++) {
        var o:Object = rigOpts[r];
        var model:String = (o['model'] == null || String(o['model']) == "") ? null : String(o['model']);
        rigs[r] = new PedRig(Number(o['seed']), Number(o['scale']), Number(o['female']) != 0,
          Number(o['armSwing']), Number(o['stride']), o['extras'] === true || Number(o['extras']) != 0,
          Number(o['slouch']), Number(o['hips']), o['athletic'] === true, Number(o['jump']), model);
      }
      var input:Vector.<Number> = c['input'] as Vector.<Number>;
      var expected:Vector.<Number> = c['expected'] as Vector.<Number>;
      var maxErr:Number = 0, overCnt:int = 0, whoErr:int = 0, nonFinite:int = 0;
      var maxWhere:String = "";
      var pts:Vector.<Number> = new Vector.<Number>(51, true);
      var fixedFrom:Vector.<Number> = new Vector.<Number>(144, true);
      var ridePos:V3 = new V3(), rideQ:Q4 = new Q4();
      for (var s:int = 0; s < steps; s++) {
        for (var r2:int = 0; r2 < rigCount; r2++) {
          var inB:int = (s * rigCount + r2) * inStride;
          var outB:int = (s * rigCount + r2) * outStride;
          var rig:PedRig = rigs[r2];
          var dt:Number = input[inB];
          var mode:int = int(input[inB + 223]);
          var p0:Number = input[inB + 215], p1:Number = input[inB + 216], p2:Number = input[inB + 217];
          for (var kf:int = 0; kf < 144; kf++) fixedFrom[kf] = input[inB + 59 + kf];
          if (mode == 0) {
            rig.talking = input[inB + 6]; rig.waiting = input[inB + 7] > 0.5;
            rig.update(dt, input[inB + 1], input[inB + 2], input[inB + 3], goldenGround, null, input[inB + 4], true);
          } else if (mode == 1) {
            for (var kp:int = 0; kp < 51; kp++) pts[kp] = input[inB + 8 + kp];
            rig.fromRagdoll(pts);
          } else if (mode == 2) {
            rig.rise(p0, input[inB + 1], input[inB + 2], input[inB + 3], p1, p2 == 0 ? PeopleAssets.proneRise : PeopleAssets.supineRise);
          } else if (mode == 3) {
            rig.blendPose(fixedFrom, p0);
          } else if (mode == 4) {
            ridePos.set(input[inB + 1], input[inB + 2], input[inB + 3]);
            rideQ.set(input[inB + 4], input[inB + 5], input[inB + 6], input[inB + 7]);
            rig.ride(ridePos, rideQ, p0, 0.72, -0.05, 0.95, 0.42, 0.25, 0.28, 0.04, 0.17,
              0, 0.85, 0.35, 0, 0.4, 1, p1);
          } else if (mode == 5) {
            ridePos.set(input[inB + 1], input[inB + 2], input[inB + 3]);
            rideQ.set(input[inB + 4], input[inB + 5], input[inB + 6], input[inB + 7]);
            rig.sit(ridePos, rideQ, 0, 0.52, -0.05, 0.28, 0.78, 0.38, -0.28, 0.78, 0.38, 0.22, 0.12, 0.42, -0.22, 0.12, 0.42,
              0.05, p0, p1, 0.14);
          }
          for (var k:int = 0; k < 144; k++) {
            var got:Number = rig.pose[k];
            if (got != got || got == Number.POSITIVE_INFINITY || got == Number.NEGATIVE_INFINITY) nonFinite++;
            var d:Number = Math.abs(got - expected[outB + k]);
            if (d > maxErr) { maxErr = d; maxWhere = "s=" + s + " r=" + r2 + " k=" + k + " got=" + got.toFixed(5) + " exp=" + expected[outB + k].toFixed(5); }
            if (d > 1e-3) overCnt++;
          }
          if (rig.who != int(expected[outB + 144]) || rig.holding != int(expected[outB + 145]) || rig.prop != int(expected[outB + 146]) || rig.act != int(expected[outB + 147])) whoErr++;
        }
      }
      totalRecs += steps * rigCount;
      worstOverall = Math.max(worstOverall, maxErr);
      trace("[PeopleProbe] case " + caseId + " maxErr=" + maxErr.toFixed(7) + " over1e-3=" + overCnt + " stateDiff=" + whoErr + " nonFinite=" + nonFinite + " where=" + maxWhere);
      check("golden-case-" + caseId, overCnt == 0 && maxErr < 1e-3 && nonFinite == 0 && whoErr == 0,
        "recs=" + (steps * rigCount) + " maxErr=" + maxErr.toFixed(7) + " over=" + overCnt + " stateDiff=" + whoErr);
    }
    trace("[PeopleProbe] golden summary records=" + totalRecs + " poseFloatsChecked=" + (totalRecs * 144) + " worstMaxErr=" + worstOverall.toFixed(7));
    finish();
  }
}
}

