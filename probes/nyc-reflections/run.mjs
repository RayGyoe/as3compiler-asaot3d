// Build & run batch-40 NycReflections (SSR + ReprojectedBeauty + heightmap building reflections) probe on native D3D12 (--air-app).
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = process.env.ASC_PROBE_COMPILER || path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-reflections-probe');
const STAGE = path.join(WORK, 'stage');

fs.rmSync(STAGE, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'ReflectionsProbe-app.xml'), path.join(STAGE, 'ReflectionsProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'ReflectionsProbe.as'), path.join(STAGE, 'src', 'ReflectionsProbe.as'));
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
  '--air-app', path.join(STAGE, 'ReflectionsProbe-app.xml'),
  '--main-class', 'ReflectionsProbe',
  '--as-class-path', path.join(REPO, 'apps', 'nyc-m36', 'src'),
  '--as-class-path', path.join(REPO, 'seam'),
  '--as-class-path', path.join(REPO, 'kit'),
  '--features', 'native-shader',
  '--extra-roots', 'asaot.three.NativeShaderRenderer,flash.display3D.Context3DNative',
];

function doBuild() {
  const args = baseArgs;
  const t0 = Date.now();
  const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
  const out = (r.stdout || '') + '\n' + (r.stderr || '');
  console.log('[nyc-reflections-probe] build finished in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's status=' + r.status);
  return { status: r.status, out };
}

fs.mkdirSync(WORK, { recursive: true });
const b = doBuild();
fs.writeFileSync(path.join(WORK, 'build.log'), b.out);
const exe = path.join(STAGE, 'ReflectionsProbe.exe');
if (b.status !== 0 || !fs.existsSync(exe)) {
  console.error('[nyc-reflections-probe] BUILD FAILED status=' + b.status);
  console.error(b.out.split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[nyc-reflections-probe] build ok -> ' + exe);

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
    if (buf.includes('REFL-PROBE-DONE')) { clearTimeout(timer); setTimeout(() => finish(false), 600); }
  };
  child.stdout.on('data', onData);
  child.stderr.on('data', onData);
  child.on('exit', (code, signal) => { buf += '\n[child-exit code=' + code + ' signal=' + signal + ']\n'; clearTimeout(timer); finish(false); });
});
fs.writeFileSync(path.join(WORK, 'run.log'), res.buf);
const lines = res.buf.split(/\r?\n/).filter((l) => /PASS|FAIL|PROBE|DIAG|sampler|SHADER|error/i.test(l));
console.log(lines.join('\n'));
const doneLine = lines.filter((l) => l.includes('REFL-PROBE-DONE')).pop() || '';
const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
const ok = !res.timedOut && m && Number(m[2]) === 0 && Number(m[1]) >= 14;
console.log(ok ? 'NATIVE-REFLECTIONS-PROBE OK ' + doneLine : 'NATIVE-REFLECTIONS-PROBE FAILED timedOut=' + res.timedOut + ' ' + doneLine);
process.exit(ok ? 0 : 1);
