// Build & run batch-46 PeopleProbe on native D3D12 (--air-app).
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = process.env.PROBE_COMPILER ? path.resolve(process.env.PROBE_COMPILER) : path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-people-probe');
const STAGE = path.join(WORK, 'stage');

fs.rmSync(STAGE, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'PeopleProbe-app.xml'), path.join(STAGE, 'PeopleProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'PeopleProbe.as'), path.join(STAGE, 'src', 'PeopleProbe.as'));
const appBase = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2').replace(/\\/g, '/');
const goldPath = path.join(HERE, 'p46-golden.binz').replace(/\\/g, '/');
fs.writeFileSync(path.join(STAGE, 'src', 'ProbePaths.as'),
  'package {\n  public class ProbePaths {\n    public static const BASE_URL:String = ' + JSON.stringify('file:///' + appBase) + ';\n' +
  '    public static const GOLDEN_URL:String = ' + JSON.stringify('file:///' + goldPath) + ';\n  }\n}\n');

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
  '--air-app', path.join(STAGE, 'PeopleProbe-app.xml'),
  '--main-class', 'PeopleProbe',
  '--as-class-path', path.join(REPO, 'apps', 'nyc-m36', 'src'),
  '--as-class-path', path.join(REPO, 'seam'),
  '--as-class-path', path.join(REPO, 'kit'),
  '--features', 'native-shader',
  '--extra-roots', 'asaot.three.NativeShaderRenderer,flash.display3D.Context3DNative',
];

const t0 = Date.now();
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
fs.mkdirSync(WORK, { recursive: true });
fs.writeFileSync(path.join(WORK, 'build.log'), (r.stdout || '') + '\n' + (r.stderr || ''));
const exe = path.join(STAGE, 'PeopleProbe.exe');
if (r.status !== 0 || !fs.existsSync(exe)) {
  console.error('[people-probe] BUILD FAILED status=' + r.status);
  console.error(((r.stdout || '') + '\n' + (r.stderr || '')).split('\n').slice(-50).join('\n'));
  process.exit(1);
}
console.log('[people-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');
const sfail = ((r.stdout || '') + '\n' + (r.stderr || '')).match(/failed to compile/gi);
console.log('[people-probe] shader compile fail markers in build log: ' + (sfail ? sfail.length : 0));

const fdLog = path.join(WORK, 'child-raw.log');
const fd = fs.openSync(fdLog, 'w');
const res = await new Promise((resolve) => {
  const child = spawn(exe, [], { cwd: STAGE, env, stdio: ['ignore', fd, fd] });
  let settled = false;
  const finish = (timedOut) => {
    if (settled) return;
    settled = true;
    try { spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch {}
    try { fs.closeSync(fd); } catch {}
    resolve({ timedOut, buf: fs.readFileSync(fdLog, 'utf8') });
  };
  const timer = setTimeout(() => finish(true), 420000);
  const poll = setInterval(() => {
    const txt = fs.readFileSync(fdLog, 'utf8');
    if (txt.includes('PEOPLE-PROBE-DONE')) { clearTimeout(timer); clearInterval(poll); setTimeout(() => finish(false), 2000); }
  }, 400);
  child.on('exit', () => { clearTimeout(timer); clearInterval(poll); setTimeout(() => finish(false), 400); });
});
fs.writeFileSync(path.join(WORK, 'run.log'), res.buf);
const lines = res.buf.split(/\r?\n/).filter((l) => /PASS|FAIL|PeopleProbe|PeopleAssets|Error|error|probe/.test(l));
console.log(lines.join('\n'));
const doneLine = lines.filter((l) => l.includes('PEOPLE-PROBE-DONE')).pop() || '';
const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
const minPass = process.env.PROBE_MIN_PASS ? Number(process.env.PROBE_MIN_PASS) : 14;
const ok = !res.timedOut && m && Number(m[2]) === 0 && Number(m[1]) >= minPass && !/failed to compile|ERROR: 0:/.test(res.buf);
console.log(ok ? 'NATIVE-PEOPLE-PROBE OK ' + doneLine : 'NATIVE-PEOPLE-PROBE FAILED timedOut=' + res.timedOut + ' ' + doneLine);
process.exit(ok ? 0 : 1);
