'use strict';
// Capture deterministic reference (or AOT app) baseline screenshots for ab-baselines.json.
// Usage: node tools/nyc-v2/ab-shot.cjs --side ref [--msaa 0,4] [--shots A01,A02] [--frames 90] [--out dir]
const fs = require('fs');
const path = require('path');
const M = require('./ab-metrics.cjs');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');

function argVal(name, dflt) {
  const i = process.argv.indexOf(name);
  return i >= 0 && process.argv[i + 1] !== undefined ? process.argv[i + 1] : dflt;
}

function luminanceStats(img) {
  let sum = 0, sum2 = 0;
  const n = img.width * img.height;
  for (let i = 0; i < n; i++) {
    const p = i * 4;
    const y = 0.2126 * img.data[p] + 0.7152 * img.data[p + 1] + 0.0722 * img.data[p + 2];
    sum += y; sum2 += y * y;
  }
  const mean = sum / n;
  const std = Math.sqrt(Math.max(0, sum2 / n - mean * mean));
  return { mean: +mean.toFixed(3), std: +std.toFixed(3), nonFlatOk: std > 8, width: img.width, height: img.height };
}

async function runRef(msaaList, onlyIds, outRoot, frames) {
  const R = path.resolve(__dirname, '..', '..');
  const refDir = path.join(R, 'temp/refnew/slop-3c90d3d');
  const baselines = JSON.parse(fs.readFileSync(path.join(__dirname, 'ab-baselines.json'), 'utf8'));
  const allShots = baselines.shots.concat(baselines.extraVariants || []);
  fs.mkdirSync(outRoot, { recursive: true });

  const srv = await startAbServer({ refDir, cacheDir: path.join(R, 'temp/three-cdn-cache') });
  console.log('ab server at ' + srv.url);
  const summary = { side: 'ref', server: srv.url, groups: [] };
  try {
    for (const msaa of msaaList) {
      let cdp = null;
      for (let a = 0; a < 6 && !cdp; a++) {
        try { cdp = await launchChrome({ width: 1440, height: 900, headless: true }); }
        catch (e) { console.log('chrome launch retry: ' + e.message.slice(0, 100)); await sleep(300); }
      }
      if (!cdp) throw new Error('chrome launch failed');
      try {
        const url = srv.url + '/' + (msaa === 0 ? '?msaa=0' : '');
        await cdp.send('Page.navigate', { url });
        const t0 = Date.now();
        let ready = false;
        while (Date.now() - t0 < 150000) {
          ready = await cdp.eval('!!(window.__ab && typeof window.__ab.prepare === "function")').catch(() => false);
          if (ready) break;
          await sleep(500);
        }
        if (!ready) throw new Error('reference __ab not ready for msaa=' + msaa);
        const prep = await cdp.eval('window.__ab.prepare()', 120000);
        const info = await cdp.eval('window.__ab.info()');
        console.log('msaa=' + msaa + ' info: ' + JSON.stringify(info));
        if (info.canvasW !== 1440 || info.canvasH !== 900 || info.dpr !== 1) {
          throw new Error('canvas/DPR mismatch: ' + JSON.stringify(info));
        }
        const shots = allShots.filter((s) => {
          if (onlyIds) return onlyIds.includes(s.id);
          if (msaa === 0) return !String(s.id).includes('-');
          return baselines.msaa4Ids.includes(s.id);
        });
        const groupRec = { msaa, samples: info.samples, shots: [] };
        summary.groups.push(groupRec);
        for (const s of shots) {
          const spec = { pos: s.pos, lookPos: s.lookPos, fov: s.fov, near: s.near, look: s.look, hud: 'off', dynamic: false };
          const ts = Date.now();
          const applied = await cdp.eval('window.__ab.applyShot(' + JSON.stringify(spec) + ')', 60000);
          const r = await cdp.eval('window.__ab.renderFrames(' + frames + ')', 360000);
          const suffix = msaa === 0 ? '' : '-msaa' + msaa;
          const file = path.join(outRoot, s.id + suffix + '.png');
          await cdp.screenshot(file);
          const img = M.loadImage(file);
          const st = luminanceStats(img);
          const rec = {
            id: s.id, file: path.basename(file), spec, lookApplied: applied && applied.activePreset,
            ms: Date.now() - ts, stats: st, renderRet: r,
          };
          groupRec.shots.push(rec);
          console.log(`${s.id} (msaa=${msaa}) ${rec.ms} ms std=${st.std} mean=${st.mean} size=${st.width}x${st.height} nonFlat=${st.nonFlatOk}`);
          if (!st.nonFlatOk || st.width !== 1440 || st.height !== 900) {
            throw new Error('non-flat or wrong-size reference baseline: ' + s.id + ' ' + JSON.stringify(st));
          }
        }
        fs.writeFileSync(path.join(outRoot, `ref-msaa${msaa}.json`), JSON.stringify(groupRec, null, 2) + '\n');
      } finally {
        await cdp.close();
      }
    }
  } finally {
    await srv.close();
  }
  fs.writeFileSync(path.join(outRoot, 'ref-summary.json'), JSON.stringify(summary, null, 2) + '\n');
  console.log('REFERENCE BASELINES DONE');
}

async function runOurs(msaaList, onlyIds, outRoot, frames, refDir) {
  const { spawn, spawnSync } = require('child_process');
  const R = path.resolve(__dirname, '..', '..');
  const appDir = path.join(R, 'apps', 'nyc-m36');
  const exe = path.join(appDir, 'NycM36.exe');
  if (!fs.existsSync(exe)) throw new Error('NycM36.exe missing: ' + exe);
  const baselines = JSON.parse(fs.readFileSync(path.join(__dirname, 'ab-baselines.json'), 'utf8'));
  const allShots = baselines.shots.concat(baselines.extraVariants || []);
  const shots = allShots.filter((s) => onlyIds ? onlyIds.includes(s.id) : !String(s.id).includes('-'));
  fs.mkdirSync(outRoot, { recursive: true });
  const poseFile = path.join(appDir, 'NycM36Ab.json');
  const refRoot = refDir || path.join(R, 'temp/nyc-v2/ref-baselines');
  let groupRec = { side: 'ours', exe, msaa: 'native-forward', dumpFrame: frames, refRoot, shots: [] };
  const prevSum = path.join(outRoot, 'ours-summary.json');
  if (onlyIds && fs.existsSync(prevSum)) {
    try { const prev = JSON.parse(fs.readFileSync(prevSum, 'utf8')); if (Array.isArray(prev.shots)) groupRec.shots = prev.shots.filter((x) => !onlyIds.includes(x.id)); } catch (e) {}
  }
  let metricKeys = null;
  const runOne = async (s, attempt) => {
    const spec = { pos: s.pos, lookPos: s.lookPos, fov: s.fov, near: s.near, look: s.look, hud: 'off', dynamic: false };
    if (spec.near === undefined || spec.near === null) delete spec.near;
    fs.writeFileSync(poseFile, JSON.stringify(spec, null, 2));
    const bmp = path.join(outRoot, '_tmp-' + s.id + '-' + attempt + '.bmp');
    const logP = path.join(outRoot, '_log-' + s.id + '.log');
    if (fs.existsSync(bmp)) fs.unlinkSync(bmp);
    const lfd = fs.openSync(logP, 'w');
    const ts = Date.now();
    const child = spawn(exe, [], {
      cwd: appDir,
      env: { ...process.env, ASC_GPU_DUMP: bmp, ASC_GPU_DUMP_AT: String(frames), ASC_AUDIO_NULL: '1' },
      stdio: ['ignore', lfd, lfd],
    });
    fs.closeSync(lfd);
    try {
      const deadline = Date.now() + 120000;
      let stable = false, lastSize = -1;
      while (Date.now() < deadline) {
        if (fs.existsSync(bmp)) {
          const sz = fs.statSync(bmp).size;
          if (sz > 1000000 && sz === lastSize) {
            await new Promise((r) => setTimeout(r, 600));
            if (fs.existsSync(bmp) && fs.statSync(bmp).size === sz) { stable = true; break; }
          }
          lastSize = sz;
        }
        await new Promise((r) => setTimeout(r, 250));
      }
      if (!stable) throw new Error('BMP dump timeout for ' + s.id);
      const img = M.loadImage(bmp);
      const st = luminanceStats(img);
      const rec = { id: s.id, file: s.id + '.png', spec, attempt, ms: Date.now() - ts, stats: st, logTail: fs.readFileSync(logP, 'utf8').split(/\r?\n/).filter(Boolean).slice(-8).join(' | ') };
      if (st.nonFlatOk && st.width === 1440 && st.height === 900) {
        M.savePng(path.join(outRoot, rec.file), img);
        const refPng = path.join(refRoot, s.id + '.png');
        if (fs.existsSync(refPng)) {
          const refImg = M.loadImage(refPng);
          rec.metrics = M.computeMetrics(refImg, img);
          if (!metricKeys) metricKeys = Object.keys(rec.metrics);
          rec.sideBySide = path.join(outRoot, s.id + '-sbs.png');
          M.writeSideBySide(rec.sideBySide, refImg, img);
        }
        return rec;
      }
      throw new Error('ours non-flat or wrong size: ' + s.id + ' ' + JSON.stringify(st));
    } finally {
      try { spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch (e) {}
      if (fs.existsSync(bmp)) try { fs.unlinkSync(bmp); } catch (e) {}
    }
  };
  try {
    for (const s of shots) {
      let rec = null, lastErr = null;
      for (let attempt = 1; attempt <= 3 && !rec; attempt++) {
        try { rec = await runOne(s, attempt); }
        catch (e) {
          lastErr = e;
          console.log('ours ' + s.id + ' attempt ' + attempt + ' failed: ' + e.message);
          await new Promise((r) => setTimeout(r, 1200));
        }
      }
      if (!rec) throw lastErr || new Error('shot failed ' + s.id);
      groupRec.shots = groupRec.shots.filter((x) => x.id !== s.id).concat([rec]);
      groupRec.shots.sort((x, y) => x.id.localeCompare(y.id));
      fs.writeFileSync(path.join(outRoot, 'ours-summary.json'), JSON.stringify(groupRec, null, 2) + '\n');
      console.log('ours ' + s.id + ' ' + rec.ms + 'ms std=' + rec.stats.std + ' metrics=' + JSON.stringify(rec.metrics));
    }
  } finally {
    if (fs.existsSync(poseFile)) try { fs.unlinkSync(poseFile); } catch (e) {}
  }
  console.log('OURS SHOTS DONE count=' + groupRec.shots.length + ' metricKeys=' + JSON.stringify(metricKeys));
}

(async () => {
  const side = argVal('--side', 'ref');
  const msaa = String(argVal('--msaa', '0')).split(',').map(Number);
  const shotsArg = argVal('--shots', null);
  const onlyIds = shotsArg ? shotsArg.split(',') : null;
  const R = path.resolve(__dirname, '..', '..');
  const outRoot = path.resolve(argVal('--out', path.join(R, 'temp/nyc-v2/ref-baselines')));
  const frames = Number(argVal('--frames', '90'));
  if (side === 'ref') await runRef(msaa, onlyIds, outRoot, frames);
  else if (side === 'ours') await runOurs(msaa, onlyIds, outRoot, Number(argVal('--frames', '150')), argVal('--ref-dir', null));
  else throw new Error('side not implemented yet: ' + side);
})().catch((e) => { console.error(e); process.exit(1); });
