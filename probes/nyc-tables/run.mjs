// Build & run batch-35 NycTables/NycShaderLib probe on native D3D12 (--air-app).
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-tables-probe');
const STAGE = path.join(WORK, 'stage');

fs.rmSync(STAGE, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'TablesProbe-app.xml'), path.join(STAGE, 'TablesProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'TablesProbe.as'), path.join(STAGE, 'src', 'TablesProbe.as'));
const appBase = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2').replace(/\\/g, '/');
const baseUrl = 'file:///' + appBase;
fs.writeFileSync(path.join(STAGE, 'src', 'ProbePaths.as'),
  'package {\n  public class ProbePaths {\n    public static const BASE_URL:String = ' + JSON.stringify(baseUrl) + ';\n  }\n}\n');

const extraPath = [
  'C:/Program Files/LLVM/bin',
  path.join(WS, 'as3compiler', 'temp', 'toolshim'),
  path.join(WS, 'as3compiler', 'temp', 'ccshim'),
].filter((p) => fs.existsSync(p));
const env = {
  ...process.env,
  PATH: extraPath.join(path.delimiter) + path.delimiter + (process.env.PATH || ''),
  AIRSDK_HOME: process.env.AIRSDK_HOME || 'D:/Adobe/Flex_Sdk/AIRSDK_51.5.1',
};

const args = [
  COMPILER,
  '--air-app', path.join(STAGE, 'TablesProbe-app.xml'),
  '--main-class', 'TablesProbe',
  '--as-class-path', path.join(REPO, 'apps', 'nyc-m36', 'src'),
  '--features', 'native-shader',
];

const t0 = Date.now();
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
fs.mkdirSync(WORK, { recursive: true });
fs.writeFileSync(path.join(WORK, 'build.log'), (r.stdout || '') + '\n' + (r.stderr || ''));
const exe = path.join(STAGE, 'TablesProbe.exe');
if (r.status !== 0 || !fs.existsSync(exe)) {
  console.error('[native-tables-probe] BUILD FAILED status=' + r.status);
  console.error(((r.stdout || '') + '\n' + (r.stderr || '')).split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[native-tables-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's -> ' + exe);

const doneP = new Promise((resolve) => {
  const child = spawn(exe, [], { cwd: STAGE, env });
  let buf = "", settled = false;
  const finish = (timedOut) => {
    if (settled) return;
    settled = true;
    try { spawnSync("taskkill", ["/pid", String(child.pid), "/T", "/F"], { stdio: "ignore" }); } catch {}
    try { child.kill("SIGKILL"); } catch {}
    resolve({ timedOut, buf });
  };
  const timer = setTimeout(() => finish(true), 150000);
  const onData = (d) => {
    buf += d.toString();
    if (buf.includes("TABLES-PROBE-DONE")) { clearTimeout(timer); setTimeout(() => finish(false), 600); }
  };
  child.stdout.on("data", onData);
  child.stderr.on("data", onData);
  child.on("exit", () => { clearTimeout(timer); finish(false); });
});
const res = await doneP;
const out = res.buf;
fs.writeFileSync(path.join(WORK, "run.log"), out);
const lines = out.split(/\r?\n/).filter((l) => /PASS|FAIL|SUMMARY|TABLES-LOADED|TABLES-PROBE-DONE|PMREM-GOLDEN-TRUTH|SHADER|Error|error/.test(l));
console.log(lines.join("\n"));
const doneLine = lines.filter((l) => l.includes("TABLES-PROBE-DONE")).pop() || "";
const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
const ok = !res.timedOut && m && Number(m[2]) === 0 && Number(m[1]) >= 18;
console.log(ok ? "NATIVE-TABLES-PROBE OK " + doneLine : "NATIVE-TABLES-PROBE FAILED timedOut=" + res.timedOut + " " + doneLine);
process.exit(ok ? 0 : 1);
