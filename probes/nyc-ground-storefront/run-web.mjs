// Build & run batch-43 GroundStorefrontProbe in browser WebGL2 via emcc + CDP.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = process.env.PROBE_COMPILER ? path.resolve(process.env.PROBE_COMPILER) : path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-ground-storefront-web');
const STAGE = path.join(WORK, 'stage');
const SITE = path.join(WORK, 'site');

fs.rmSync(WORK, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'GroundStorefrontProbe-app.xml'), path.join(STAGE, 'GroundStorefrontProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'GroundStorefrontProbe.as'), path.join(STAGE, 'src', 'GroundStorefrontProbe.as'));
fs.writeFileSync(path.join(STAGE, 'src', 'ProbePaths.as'),
  'package {\n  public class ProbePaths {\n    public static const BASE_URL:String = "./assets/nyc/v2/";\n  }\n}\n');
fs.mkdirSync(SITE, { recursive: true });

const env = {
  ...process.env,
  EMSDK_HOME: process.env.EMSDK_HOME || path.join(WS, 'build-tools', 'skia-src', 'third_party', 'externals', 'emsdk'),
  AIRSDK_HOME: process.env.AIRSDK_HOME || 'D:/Adobe/Flex_Sdk/AIRSDK_51.5.1',
  PATH: [
    path.join(WS, 'as3compiler', 'temp', 'toolshim'),
    path.join(WS, 'build-tools', 'skia-src', 'third_party', 'externals', 'emsdk'),
    path.join(WS, 'as3compiler', 'temp', 'ccshim'),
    'C:/Program Files/LLVM/bin',
    process.env.PATH || '',
  ].join(path.delimiter),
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
  '--target', 'wasm',
  '--package', 'web',
  '-o', path.join(SITE, 'index'),
];

const t0 = Date.now();
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
fs.writeFileSync(path.join(WORK, 'build.log'), (r.stdout || '') + '\n' + (r.stderr || ''));
if (r.status !== 0 || !fs.existsSync(path.join(SITE, 'index.html'))) {
  console.error('[web-ground-storefront-probe] BUILD FAILED status=' + r.status);
  console.error(((r.stdout || '') + '\n' + (r.stderr || '')).split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[web-ground-storefront-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');

const MIME = { '.binz': 'application/octet-stream', '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.wasm': 'application/wasm', '.data': 'application/octet-stream', '.json': 'application/json', '.z': 'application/octet-stream' };
const ASSET_ROOT = fs.existsSync(path.join(REPO, 'assets', 'nyc', 'v2', 'tables', 'tables-manifest.json')) ? path.join(REPO, 'assets', 'nyc', 'v2') : path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
const server = http.createServer((req, res) => {
  let rel = decodeURIComponent((req.url || '/').split('?')[0]);
  let baseDir = SITE;
  if (rel.startsWith('/assets/nyc/v2/')) {
    baseDir = ASSET_ROOT;
    rel = rel.slice('/assets/nyc/v2/'.length);
  } else {
    if (rel.endsWith('/')) rel += 'index.html';
    rel = rel.replace(/^\/+/, '');
  }
  const file = path.join(baseDir, path.normalize(rel));
  if (!file.startsWith(baseDir) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    res.writeHead(404); res.end('404'); return;
  }
  res.writeHead(200, { 'content-type': MIME[path.extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-store', 'access-control-allow-origin': '*' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((res) => server.listen(0, '127.0.0.1', res));
const httpPort = server.address().port;

const CHROME = [
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
].find((p) => fs.existsSync(p));
if (!CHROME) { console.error('no chrome/edge found'); process.exit(1); }

const profile = path.join(WORK, 'chrome-profile');
const chrome = spawn(CHROME, [
  '--headless=new', '--remote-debugging-port=0', '--user-data-dir=' + profile,
  '--no-first-run', '--no-default-browser-check', '--disable-background-timer-throttling',
  '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows',
  '--enable-unsafe-swiftshader', '--use-angle=swiftshader', '--mute-audio', '--window-size=640,480', 'about:blank',
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((res) => setTimeout(res, ms));
const portFile = path.join(profile, 'DevToolsActivePort');
let cdpPort = 0;
for (let i = 0; i < 200; i++) {
  if (fs.existsSync(portFile)) { cdpPort = parseInt(fs.readFileSync(portFile, 'utf8').split('\n')[0], 10); if (cdpPort > 0) break; }
  await sleep(150);
}
if (!cdpPort) { console.error('chrome did not open DevTools port'); try { chrome.kill(); } catch {} process.exit(1); }

async function pickTarget() {
  for (let i = 0; i < 60; i++) {
    try {
      const list = await (await fetch('http://127.0.0.1:' + cdpPort + '/json/list')).json();
      const p = list.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
      if (p) return p;
    } catch {}
    await sleep(150);
  }
  throw new Error('no page target');
}
const target = await pickTarget();
const ws = new WebSocket(target.webSocketDebuggerUrl);
let seq = 0;
const pending = new Map();
ws.addEventListener('message', (ev) => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) {
    const { resolve, reject } = pending.get(m.id);
    pending.delete(m.id);
    if (m.error) reject(new Error(m.error.message)); else resolve(m.result);
  }
});
await new Promise((res, rej) => { ws.addEventListener('open', res); ws.addEventListener('error', rej); });
function send(method, params = {}, timeoutMs = 20000) {
  return new Promise((resolve, reject) => {
    const id = ++seq;
    const timer = setTimeout(() => { if (pending.delete(id)) reject(new Error('CDP timeout ' + method)); }, timeoutMs);
    pending.set(id, { resolve: (v) => { clearTimeout(timer); resolve(v); }, reject: (e) => { clearTimeout(timer); reject(e); } });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evalJs(expression) {
  const r2 = await send('Runtime.evaluate', { expression, returnByValue: true });
  if (r2.exceptionDetails) throw new Error('eval failed: ' + JSON.stringify(r2.exceptionDetails).slice(0, 300));
  return r2.result.value;
}

function cleanup() {
  try { ws.close(); } catch {}
  try { chrome.kill('SIGKILL'); } catch {}
  try { server.close(); } catch {}
}
process.on('exit', cleanup);

await send('Page.enable');
await send('Runtime.enable');

let exitCode = 0;
try {
  await send('Page.navigate', { url: 'http://127.0.0.1:' + httpPort + '/index.html' });
  const tStart = Date.now();
  let finalSeen = false;
  while (Date.now() - tStart < 240000) {
    await sleep(200);
    let snap;
    try {
      snap = await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || []})');
    } catch { continue; }
    const o = JSON.parse(snap);
    if (o.errs.length > 0) { console.error('[web-ground-storefront-probe] page errors:', o.errs.slice(0, 3)); exitCode = 1; break; }
    if (o.out.join('\n').includes('GROUND-STOREFRONT-PROBE-DONE')) { finalSeen = true; break; }
  }
  const last = JSON.parse(await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || []})'));
  fs.writeFileSync(path.join(WORK, 'web-trace.json'), JSON.stringify(last, null, 2));
  const fails = last.out.filter((l) => l.includes('FAIL') || l.includes('SHADER') || /shader.*(error|failed)|compile.*failed|link.*failed/i.test(l));
  const keep = last.out.filter((l) => /PASS|FAIL|PROBE|GROUND-STOREFRONT-PROBE-DONE|SHADER|compile/i.test(l));
  console.log('=== browser WebGL2 trace ===\n' + keep.join('\n'));
  const doneLine = last.out.filter((l) => l.includes('GROUND-STOREFRONT-PROBE-DONE')).pop() || '';
  const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
  const ok = finalSeen && exitCode === 0 && last.errs.length === 0 && fails.length === 0 && m && Number(m[2]) === 0 && Number(m[1]) >= 24;
  console.log(ok ? 'WEB-GROUND-STOREFRONT-PROBE OK ' + doneLine : 'WEB-GROUND-STOREFRONT-PROBE FAILED done=' + doneLine + ' fails=' + fails.length + ' errs=' + last.errs.length + ' tail=' + JSON.stringify(last.out.slice(-8)) + ' errsArr=' + JSON.stringify(last.errs.slice(0, 3)));
  if (!ok) exitCode = 1;
} catch (e) {
  console.error('[web-ground-storefront-probe] driver error: ' + e.message);
  exitCode = 1;
} finally {
  cleanup();
}
process.exit(exitCode);
