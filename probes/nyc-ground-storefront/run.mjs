// Build & run batch-43 GroundStorefrontProbe on native D3D12 (--air-app).
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = process.env.PROBE_COMPILER ? path.resolve(process.env.PROBE_COMPILER) : path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-ground-storefront-probe');
const STAGE = path.join(WORK, 'stage');

fs.rmSync(STAGE, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'GroundStorefrontProbe-app.xml'), path.join(STAGE, 'GroundStorefrontProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'GroundStorefrontProbe.as'), path.join(STAGE, 'src', 'GroundStorefrontProbe.as'));
const assetRoot = fs.existsSync(path.join(REPO, 'assets', 'nyc', 'v2', 'tables', 'tables-manifest.json')) ? path.join(REPO, 'assets', 'nyc', 'v2') : path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
const appBase = assetRoot.replace(/\\/g, '/');
fs.writeFileSync(path.join(STAGE, 'src', 'ProbePaths.as'),
  'package {\n  public class ProbePaths {\n    public static const BASE_URL:String = ' + JSON.stringify('file:///' + appBase + '/') + ';\n  }\n}\n');
// NycGroundTex resolves app:/assets/nyc/v2/tex/b43-ground-storefront.binz on native.
fs.mkdirSync(path.join(STAGE, 'assets', 'nyc', 'v2', 'tex'), { recursive: true });
fs.copyFileSync(path.join(assetRoot, 'tex', 'b43-ground-storefront.binz'), path.join(STAGE, 'assets', 'nyc', 'v2', 'tex', 'b43-ground-storefront.binz'));

const extraPath = [
  'C:/Program Files/LLVM/bin',
  path.join(WS, 'as3compiler', 'temp', 'toolshim'),
  path.join(WS, 'as3compiler', 'temp', 'ccshim'),
].filter((p) => fs.existsSync(p));
const env = {
  ...process.env,
  PATH: extraPath.join(path.delimiter) + path.delimiter + (process.env.PATH || ''),
  AIRSDK_HOME: process.env.AIRSDK_HOME || 'D:/Adobe/Flex_Sdk/AIRSDK_51.5.1',
  ASC_AUDIO_NULL: '1',
};

const args = [
  COMPILER,
  '--air-app', path.join(STAGE, 'GroundStorefrontProbe-app.xml'),
  '--main-class', 'GroundStorefrontProbe',
  '--as-class-path', path.join(REPO, 'apps', 'nyc-m36', 'src'),
  '--as-class-path', path.join(REPO, 'seam'),
  '--as-class-path', path.join(REPO, 'kit'),
  '--features', 'native-shader',
  '--extra-roots', 'asaot.three.NativeShaderRenderer,flash.display3D.Context3DNative',
);

const t0 = Date.now();
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
fs.mkdirSync(WORK, { recursive: true });
fs.writeFileSync(path.join(WORK, 'build.log'), (r.stdout || '') + '\n' + (r.stderr || ''));
const exe = path.join(STAGE, 'GroundStorefrontProbe.exe');
if (r.status !== 0 || !fs.existsSync(exe)) {
  console.error('[ground-storefront-probe] BUILD FAILED status=' + r.status);
  console.error(((r.stdout || '') + '\n' + (r.stderr || '')).split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[ground-storefront-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');

const res = await new Promise((resolve) => {
  const child = spawn(exe, [], { cwd: STAGE, env });
  let buf = '', settled = false;
  const finish = (timedOut) => {
    if (settled) return;
    settled = true;
    try { spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch {}
    resolve({ timedOut, buf });
  };
  const timer = setTimeout(() => finish(true), 120000);
  const onData = (d) => {
    buf += d.toString();
    if (buf.includes('GROUND-STOREFRONT-PROBE-DONE')) { clearTimeout(timer); setTimeout(() => finish(false), 600); }
  };
  child.stdout.on('data', onData);
  child.stderr.on('data', onData);
  child.on('exit', () => { clearTimeout(timer); finish(false); });
});
fs.writeFileSync(path.join(WORK, 'run.log'), res.buf, 'utf8');
const lines = res.buf.split(/\r?\n/).filter((l) => /PASS|FAIL|PROBE|DONE|failed|error/i.test(l) && !/CreateGraphicsPipelineState/.test(l));
console.log(lines.join('\n'));
const badPso = (res.buf.match(/CreateGraphicsPipelineState failed/g) || []).length;
const m = /GROUND-STOREFRONT-PROBE-DONE pass=(\d+)\s+fail=(\d+)/.exec(res.buf);
const ok = m && Number(m[2]) === 0 && Number(m[1]) >= 24 && badPso === 0 && !res.timedOut;
console.log(ok ? ('NATIVE-GROUND-STOREFRONT OK ' + m[0]) : ('NATIVE-GROUND-STOREFRONT FAILED badPso=' + badPso + ' timedOut=' + res.timedOut + ' match=' + (m && m[0])));
process.exit(ok ? 0 : 1);
