// Build & run batch-44 NycTreesProbe in browser WebGL2 via emcc + CDP.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = process.env.PROBE_COMPILER ? path.resolve(process.env.PROBE_COMPILER) : path.join(WS, 'as3compiler', 'src', 'index.ts');
const WORK = path.join(REPO, 'temp', 'nyc-trees-web');
const STAGE = path.join(WORK, 'stage');
const SITE = path.join(WORK, 'site');

fs.rmSync(WORK, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE, 'src'), { recursive: true });
fs.copyFileSync(path.join(HERE, 'TreesProbe-app.xml'), path.join(STAGE, 'TreesProbe-app.xml'));
fs.copyFileSync(path.join(HERE, 'src', 'TreesProbe.as'), path.join(STAGE, 'src', 'TreesProbe.as'));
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
  '--air-app', path.join(STAGE, 'TreesProbe-app.xml'),
  '--main-class', 'TreesProbe',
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
  console.error('[web-b44-probe] BUILD FAILED status=' + r.status);
  console.error(((r.stdout || '') + '\n' + (r.stderr || '')).split('\n').slice(-45).join('\n'));
  process.exit(1);
}
console.log('[web-b44-probe] build ok in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.wasm': 'application/wasm', '.data': 'application/octet-stream', '.json': 'application/json', '.z': 'application/octet-stream' };
const ASSET_ROOT = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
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
const consoleErrs = [];
const seenCE = new Set();
ws.addEventListener('message', (ev) => {
  const m = JSON.parse(ev.data);
  if (m.method === 'Runtime.consoleAPICalled' && (m.params.type === 'error' || m.params.type === 'warning')) {
    const txt = (m.params.args || []).map((a) => (a.value !== undefined ? String(a.value) : (a.description || ''))).join(' ');
    if (!seenCE.has(txt)) { seenCE.add(txt); consoleErrs.push('[' + m.params.type + '] ' + txt); }
  }
  if (m.method === 'Log.entryAdded') {
    const e = m.params.entry; const txt = e.text || '';
    if ((e.level === 'error' || e.level === 'warning') && !seenCE.has(txt)) { seenCE.add(txt); consoleErrs.push('[log:' + e.level + '] ' + txt); }
  }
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
await send('Log.enable');
const hookJs = "(() => {\n  const W = WebGL2RenderingContext.prototype;\n  window.__fbDiag = [];\n  window.__errTally = {};\n  const ids = new WeakMap(); let nextId = 1;\n  function idOf(o) { if (!o) return 0; let v = ids.get(o); if (!v) { v = nextId++; ids.set(o, v); } return v; }\n  function diagCall(orig, self, args) {\n    const r = orig.apply(self, args);\n    const err = self.getError();\n    if (err !== 0) {\n      window.__errTally['0x' + err.toString(16)] = (window.__errTally['0x' + err.toString(16)] || 0) + 1;\n      if (window.__fbDiag.length < 24) {\n        const prog = self.getParameter(self.CURRENT_PROGRAM);\n        const n = self.getProgramParameter(prog, self.ACTIVE_UNIFORMS);\n        const fbo = self.getParameter(self.FRAMEBUFFER_BINDING);\n        const atts = {};\n        for (let k = 0; k < 8; k++) atts['c' + k] = idOf(self.getFramebufferAttachmentParameter(self.FRAMEBUFFER, self.COLOR_ATTACHMENT0 + k, self.FRAMEBUFFER_ATTACHMENT_OBJECT_NAME));\n        atts.depth = idOf(self.getFramebufferAttachmentParameter(self.FRAMEBUFFER, self.DEPTH_ATTACHMENT, self.FRAMEBUFFER_ATTACHMENT_OBJECT_NAME));\n        const unis = [];\n        for (let i = 0; i < n; i++) {\n          const u = self.getActiveUniform(prog, i);\n          const isSamp = (u.type === 0x8b5e || u.type === 0x8b5f || u.type === 0x8b60 || u.type === 0x8b61 || u.type === 0x8b62 || u.type === 0x8b5d || u.type === 0x8dc1 || u.type === 0x8dc0);\n          if (!isSamp) continue;\n          const loc = self.getUniformLocation(prog, u.name);\n          const unit = self.getUniform(prog, loc);\n          const prevAct = self.getParameter(self.ACTIVE_TEXTURE);\n          self.activeTexture(self.TEXTURE0 + unit);\n          const b2 = self.getParameter(self.TEXTURE_BINDING_2D);\n          const b3 = self.getParameter(self.TEXTURE_BINDING_3D);\n          const b2a = self.getParameter(self.TEXTURE_BINDING_2D_ARRAY);\n          self.activeTexture(prevAct);\n          const idsB = { u2: idOf(b2), u3: idOf(b3), u2a: idOf(b2a) };\n          const hit = Object.keys(atts).filter((ak) => atts[ak] !== 0 && (idsB.u2 === atts[ak] || idsB.u3 === atts[ak] || idsB.u2a === atts[ak]));\n          unis.push({ n: u.name, t: \"0x\" + u.type.toString(16), u: unit, b: idsB, hit: hit });\n        }\n        window.__fbDiag.push({ err: '0x' + err.toString(16), argc: args.length, fbo: idOf(fbo), atts: atts, unis: unis });\n      }\n    }\n    return r;\n  }\n  for (const k of ['drawElements','drawElementsInstanced','drawArrays','drawArraysInstanced']) {\n    const orig = W[k];\n    W[k] = function() { return diagCall(orig, this, arguments); };\n  }\n})();";
await send('Page.addScriptToEvaluateOnNewDocument', { source: hookJs });

let exitCode = 0;
try {
  await send('Page.navigate', { url: 'http://127.0.0.1:' + httpPort + '/index.html' });
  const tStart = Date.now();
  let finalSeen = false;
  while (Date.now() - tStart < 420000) {
    await sleep(200);
    let snap;
    try {
      snap = await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || []})');
    } catch { continue; }
    const o = JSON.parse(snap);
    if (o.errs.length > 0) { console.error('[web-b44-probe] page errors:', o.errs.slice(0, 3)); exitCode = 1; break; }
    if (o.out.join('\n').includes('TREES-PROBE-DONE')) { finalSeen = true; break; }
  }
  const last = JSON.parse(await evalJs('JSON.stringify({out: window.__ascStdout || [], errs: window.__ascErrors || []})'));
  fs.writeFileSync(path.join(WORK, 'web-trace.json'), JSON.stringify(last, null, 2));
  const fails = last.out.filter((l) => l.includes('FAIL') || l.includes('SHADER'));
  const keep = last.out.filter((l) => /PASS|FAIL|PROBE|TREES-PROBE-DONE|SHADER|compile/i.test(l));
  const glInfo = await evalJs("(() => { const cv = document.querySelector('canvas'); const gl = cv && cv.getContext('webgl2'); if (!gl) return 'no gl'; return JSON.stringify({cbf: !!gl.getExtension('EXT_color_buffer_float'), chf: !!gl.getExtension('EXT_color_buffer_half_float'), flin: !!gl.getExtension('OES_texture_float_linear')}); })()").catch((e) => String(e));
  console.log("=== GL extensions === " + glInfo);
  const fbDiag = await evalJs("JSON.stringify(window.__fbDiag || [])").catch((e) => String(e));
  console.log("=== GL draw errors tally ===\n" + await evalJs("JSON.stringify(window.__errTally || {})"));
  console.log("=== GL draw errors sample ===\n" + fbDiag);
  console.log("=== browser console warnings/errors (" + consoleErrs.length + ") ===\n" + consoleErrs.slice(0, 40).join("\n"));
  console.log('=== browser WebGL2 trace ===\n' + keep.join('\n'));
  const doneLine = last.out.filter((l) => l.includes('TREES-PROBE-DONE')).pop() || '';
  const m = /pass=(\d+)\s+fail=(\d+)/.exec(doneLine);
  const ok = finalSeen && exitCode === 0 && last.errs.length === 0 && fails.length === 0 && m && Number(m[2]) === 0 && Number(m[1]) >= 23;
  console.log(ok ? 'WEB-TREES-PROBE OK ' + doneLine : 'WEB-TREES-PROBE FAILED done=' + doneLine + ' fails=' + fails.length + ' errs=' + last.errs.length + ' tail=' + JSON.stringify(last.out.slice(-8)) + ' errsArr=' + JSON.stringify(last.errs.slice(0, 3)));
  if (!ok) exitCode = 1;
} catch (e) {
  console.error('[web-b44-probe] driver error: ' + e.message);
  exitCode = 1;
} finally {
  cleanup();
}
process.exit(exitCode);
