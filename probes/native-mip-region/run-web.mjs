// Build and run the WebGL2 native-mip-region probe in our own headless Chrome via CDP.
// Verifies E-G1 FBO pool stability + LRU overflow eviction with a WebGL2 hook, plus
// E-G2 / E-G3 / E-G5 in real browser WebGL2.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'native-mip-region-web');
const STAGE = path.join(WORK, 'stage');
const SITE = path.join(WORK, 'site');

fs.rmSync(WORK, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.cpSync(path.join(HERE, 'web', 'ProbeWeb-app.xml'), path.join(STAGE, 'ProbeWeb-app.xml'));
fs.cpSync(path.join(HERE, 'web', 'src', 'ProbeWeb.as'), path.join(STAGE, 'src', 'ProbeWeb.as'));
fs.mkdirSync(SITE, { recursive: true });

const env = {
  ...process.env,
  EMSDK_HOME: process.env.EMSDK_HOME || path.join(WS, 'build-tools', 'skia-src', 'third_party', 'externals', 'emsdk'),
};
console.log('[web-probe] EMSDK_HOME=' + env.EMSDK_HOME);

const args = [
  COMPILER,
  '--air-app', path.join(STAGE, 'ProbeWeb-app.xml'),
  '--main-class', 'ProbeWeb',
  '--features', 'native-shader',
  '--target', 'wasm',
  '--package', 'web',
  '-o', path.join(SITE, 'index'),
];

const t0 = Date.now();
console.log('[web-probe] building wasm...');
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'pipe', encoding: 'utf8', timeout: 420000, maxBuffer: 64 * 1024 * 1024 });
fs.writeFileSync(path.join(WORK, 'build.log'), (r.stdout || '') + '\n' + (r.stderr || ''));
if (r.status !== 0 || !fs.existsSync(path.join(SITE, 'index.html'))) {
  console.error('[web-probe] BUILD FAILED status=' + r.status);
  const tail = ((r.stdout || '') + (r.stderr || '')).split('\n').slice(-45).join('\n');
  console.error(tail);
  process.exit(1);
}
console.log('[web-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');

// ---- static HTTP server ----
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.wasm': 'application/wasm', '.data': 'application/octet-stream' };
const server = http.createServer((req, res) => {
  let rel = decodeURIComponent((req.url || '/').split('?')[0]);
  if (rel.endsWith('/')) rel += 'index.html';
  const file = path.join(SITE, path.normalize(rel).replace(/^[\\/]+/, ''));
  if (!file.startsWith(SITE) || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    res.writeHead(404); res.end('404'); return;
  }
  res.writeHead(200, { 'content-type': MIME[path.extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-store' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((res) => server.listen(0, '127.0.0.1', res));
const httpPort = server.address().port;

// ---- Chrome via CDP ----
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
  '--enable-unsafe-swiftshader', '--mute-audio', '--window-size=640,480', 'about:blank',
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
function send(method, params = {}, timeoutMs = 15000) {
  return new Promise((resolve, reject) => {
    const id = ++seq;
    const timer = setTimeout(() => { if (pending.delete(id)) reject(new Error('CDP timeout ' + method)); }, timeoutMs);
    pending.set(id, { resolve: (v) => { clearTimeout(timer); resolve(v); }, reject: (e) => { clearTimeout(timer); reject(e); } });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evalJs(expression) {
  const r = await send('Runtime.evaluate', { expression, returnByValue: true });
  if (r.exceptionDetails) throw new Error('eval failed: ' + JSON.stringify(r.exceptionDetails).slice(0, 300));
  return r.result.value;
}

const HOOK = `
window.__fboStats = { create: 0, del: 0 };
(function() {
  if (typeof WebGL2RenderingContext === 'undefined') return;
  var p = WebGL2RenderingContext.prototype;
  var oc = p.createFramebuffer, od = p.deleteFramebuffer;
  p.createFramebuffer = function() { window.__fboStats.create++; return oc.apply(this, arguments); };
  p.deleteFramebuffer = function() { window.__fboStats.del++; return od.apply(this, arguments); };
})();
`;

function cleanup() {
  try { ws.close(); } catch {}
  try { chrome.kill('SIGKILL'); } catch {}
  try { server.close(); } catch {}
}
process.on('exit', cleanup);

await send('Page.enable');
await send('Runtime.enable');
await send('Page.addScriptToEvaluateOnNewDocument', { source: HOOK });

let exitCode = 0;
try {
  await send('Page.navigate', { url: 'http://127.0.0.1:' + httpPort + '/index.html' });
  const tStart = Date.now();
  let s1 = null, s2 = null, warmupAt = 0, f32At = 0, finalSeen = false;
  while (Date.now() - tStart < 180000) {
    await sleep(40);
    let snap;
    try {
      snap = await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || [], fbo: window.__fboStats || {create:-1,del:-1}})');
    } catch { continue; }
    const o = JSON.parse(snap);
    const txt = o.out.join('\n');
    if (o.errs.length > 0) {
      console.error('[web-probe] page errors:', o.errs.slice(0, 3));
      exitCode = 1;
      break;
    }
    if (!s1 && txt.includes('EG1-WARMUP-DONE')) {
      s1 = o.fbo; warmupAt = Date.now();
      console.log('[web-probe] warm-up snapshot fbo=' + JSON.stringify(s1));
    }
    if (!s2 && txt.includes('EG1-32FRAMES-DONE')) {
      s2 = o.fbo; f32At = Date.now();
      console.log('[web-probe] frame-32 snapshot fbo=' + JSON.stringify(s2) + ' windowMs=' + (f32At - warmupAt));
    }
    if (txt.includes('WEB-PROBE-DONE')) { finalSeen = true; console.log('[web-probe] final fbo=' + JSON.stringify(o.fbo)); break; }
  }
  const last = JSON.parse(await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || []})'));
  const fails = last.out.filter((l) => l.includes('FAIL'));
  const summaries = last.out.filter((l) => /DONE|PASS|SUMMARY/.test(l));
  console.log('=== browser trace (filtered) ===\n' + summaries.join('\n'));
  const checks = [];
  const check = (cond, label) => { checks.push([cond, label]); console.log((cond ? 'OK  ' : 'BAD ') + label); };
  check(s1 !== null && s2 !== null, 'captured S1 (warm-up) and S2 (after 32 frames x 32 sets) FBO stats');
  if (s1 && s2) {
    const dCreate = s2.create - s1.create, dDel = s2.del - s1.del;
    check(dCreate < 8 && dDel < 8, 'E-G1 FBO create/delete counts do not grow across 32 frames of 32 sets (dCreate=' + dCreate + ', dDel=' + dDel + ')');
  }
  check(finalSeen, 'reached WEB-PROBE-DONE within timeout');
  check(last.errs.length === 0, 'zero uncaught page errors');
  if (!finalSeen) console.log('raw __ascStdout head/tail: ' + JSON.stringify(last.out.slice(0, 20)) + ' ... ' + JSON.stringify(last.out.slice(-15)) + ' errs=' + JSON.stringify(last.errs.slice(0,4)));
  check(fails.length === 0 && last.out.some((l) => l.startsWith('WEB-PROBE-DONE pass=') && !l.includes('fail=0') === false), 'all in-browser checks pass (fail=0, FAIL lines=' + fails.length + ')');
  if (!checks.every(([c]) => c)) exitCode = 1;
} catch (e) {
  console.error('[web-probe] driver error: ' + e.message);
  exitCode = 1;
} finally {
  cleanup();
}
process.exit(exitCode);
