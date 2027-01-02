// Build & run batch-39 NycAo / NycStreetLight / NycScreenLight probe on native D3D12 (--air-app).
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-ao-probe');
const STAGE = path.join(WORK, 'stage');

fs.rmSync(STAGE, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'AoProbe-app.xml'), path.join(STAGE, 'AoProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'AoProbe.as'), path.join(STAGE, 'src', 'AoProbe.as'));
const appBase = path.join(REPO, 'assets', 'nyc', 'v2').replace(/\\/g, '/');
fs.writeFileSync(path.join(STAGE, 'src', 'ProbePaths.as'),
  'package {\n  public class ProbePaths {\n    public static const BASE_URL:String = ' + JSON.stringify('file:///' + appBase) + ';\n  }\n}\n');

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

const baseArgs = [
  COMPILER,
  '--air-app', path.join(STAGE, 'AoProbe-app.xml'),
  '--main-class', 'AoProbe',
  '--as-class-path', path.join(REPO, 'apps', 'nyc-m36', 'src'),
  '--as-class-path', path.join(REPO, 'seam'),
  '--as-class-path', path.join(REPO, 'kit'),
  '--features', 'native-shader',
  '--extra-roots', 'asaot.three.NativeShaderRenderer,flash.display3D.Context3DNative',
];

function doBuild(manifestPath) {
  const args = manifestPath ? baseArgs.concat(['--manifest', manifestPath]) : baseArgs;
  const t0 = Date.now();
  const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
  const out = (r.stdout || '') + '\n' + (r.stderr || '');
  console.log('[nyc-ao-probe] build finished in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's status=' + r.status + (manifestPath ? ' (with local yuv shim)' : ''));
  return { status: r.status, out };
}

fs.mkdirSync(WORK, { recursive: true });
let b = doBuild(null);
if (b.status !== 0 && b.out.includes('g_diag_yuv_strided_calls')) {
  // Parallel-session in-flight extern "C" mismatch workaround (local temp artifact only, never committed).
  const ccDir = path.join(WS, 'as3compiler', 'temp', 'p39');
  fs.mkdirSync(ccDir, { recursive: true });
  const shimSrc = path.join(ccDir, 'yuv_shim.cc');
  fs.writeFileSync(shimSrc, 'int g_diag_yuv_strided_calls = 0;\n');
  const shimObj = path.join(ccDir, 'yuv_shim.obj');
  const cc = spawnSync('clang++', ['-c', '--target=i686-pc-windows-msvc', '-fms-runtime-lib=static', '-O2', shimSrc, '-o', shimObj], {
    env: { ...process.env, PATH: ['C:/Program Files/LLVM/bin', process.env.PATH || ''].join(';') }, encoding: 'utf8',
  });
  if (cc.status !== 0) { console.error('shim compile failed', cc.stderr); process.exit(1); }
  const overlay = path.join(ccDir, 'yuv-overlay.json');
  fs.writeFileSync(overlay, JSON.stringify({ objects: [shimObj.replace(/\\/g, '/')] }, null, 2));
  b = doBuild(overlay);
}
fs.writeFileSync(path.join(WORK, 'build.log'), b.out);
const exe = path.join(STAGE, 'AoProbe.exe');
if (b.status !== 0 || !fs.existsSync(exe)) {
  console.error('[nyc-ao-probe] BUILD FAILED status=' + b.status);
  console.error(b.out.split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[nyc-ao-probe] build ok -> ' + exe);

const res = await new Promise((resolve) => {
  const child = spawn(exe, [], { cwd: STAGE, env });
  let buf = '', settled = false;
  const finish = (timedOut) => {
    if (settled) return;
    settled = true;
    try { spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch {}
    resolve({ timedOut, buf });
  };
  const timer = setTimeout(() => finish(true), 150000);
  const onData = (d) => {
    buf += d.toString();
    if (buf.includes('AO-PROBE-DONE')) { clearTimeout(timer); setTimeout(() => finish(false), 600); }
  };
  child.stdout.on('data', onData);
  child.stderr.on('data', onData);
  child.on('exit', () => { clearTimeout(timer); finish(false); });
});
fs.writeFileSync(path.join(WORK, 'run.log'), res.buf);
const lines = res.buf.split(/\r?\n/).filter((l) => /PASS|FAIL|PROBE|DIAG|sampler|SHADER|error/i.test(l));
console.log(lines.join('\n'));
const doneLine = lines.filter((l) => l.includes('AO-PROBE-DONE')).pop() || '';
const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
const ok = !res.timedOut && m && Number(m[2]) === 0 && Number(m[1]) >= 30;
console.log(ok ? 'NATIVE-AO-PROBE OK ' + doneLine : 'NATIVE-AO-PROBE FAILED timedOut=' + res.timedOut + ' ' + doneLine);
process.exit(ok ? 0 : 1);
