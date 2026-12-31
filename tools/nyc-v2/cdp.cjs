'use strict';
// Minimal CDP client + headless Chrome launcher (WebGPU enabled) over Node WebSocket.
const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawn } = require('child_process');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function findChrome() {
  const c = [
    process.env.CHROME_BIN,
    'C:/Program Files/Google/Chrome/Application/chrome.exe',
    'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
    'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  ].filter(Boolean);
  const hit = c.find((p) => fs.existsSync(p));
  if (!hit) throw new Error('Chrome/Edge not found');
  return hit;
}

async function launchChrome({ width = 1440, height = 900, headless = true, extraArgs = [] } = {}) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'nyc-ab-chrome-'));
  const args = [
    '--remote-debugging-port=0',
    '--user-data-dir=' + profile,
    '--no-first-run',
    '--no-default-browser-check',
    '--mute-audio',
    '--window-size=' + width + ',' + height,
    '--enable-unsafe-webgpu',
    '--ignore-gpu-blocklist',
    ...extraArgs,
    'about:blank',
  ];
  if (headless) args.splice(0, 0, '--headless=new');
  const child = spawn(findChrome(), args, { stdio: 'ignore' });
  const marker = path.join(profile, 'DevToolsActivePort');
  let port = 0;
  for (let i = 0; i < 200; i++) {
    if (fs.existsSync(marker)) {
      const v = parseInt(fs.readFileSync(marker, 'utf8').split('\n')[0], 10);
      if (v > 0) { port = v; break; }
    }
    await sleep(100);
  }
  if (!port) { try { child.kill('SIGKILL'); } catch (e) {} throw new Error('DevToolsActivePort timeout'); }
  const http = require('http');
  const list = await new Promise((res, rej) => {
    const req = http.get('http://127.0.0.1:' + port + '/json/list', (r) => {
      let b = ''; r.on('data', (d) => b += d); r.on('end', () => { try { res(JSON.parse(b)); } catch (e) { rej(e); } });
    });
    req.on('error', rej);
  });
  const page = list.find((t) => t.type === 'page');
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  let seq = 0;
  const pending = new Map();
  const consoleLines = [];
  ws.addEventListener('message', (ev) => {
    const m = JSON.parse(ev.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
    else if (m.method === 'Runtime.consoleAPICalled') {
      const txt = (m.params.args || []).map((a) => a.value !== undefined ? String(a.value) : (a.description || '')).join(' ');
      consoleLines.push(txt.slice(0, 500));
      if (consoleLines.length > 400) consoleLines.shift();
    } else if (m.method === 'Runtime.exceptionThrown') {
      consoleLines.push('EXCEPTION: ' + JSON.stringify(m.params.exceptionDetails).slice(0, 400));
    }
  });
  await new Promise((r, j) => { ws.addEventListener('open', r); ws.addEventListener('error', j); });
  const send = (method, params = {}, timeoutMs = 120000) => new Promise((resolve, reject) => {
    const id = ++seq;
    const t = setTimeout(() => reject(new Error('CDP timeout ' + method)), timeoutMs);
    pending.set(id, (m) => { clearTimeout(t); m.error ? reject(new Error(method + ': ' + JSON.stringify(m.error))) : resolve(m.result); });
    ws.send(JSON.stringify({ id, method, params }));
  });
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
  const evalExpr = async (expression, timeoutMs = 120000) => {
    const r = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true }, timeoutMs);
    if (r.exceptionDetails) {
      throw new Error('eval exception: ' + (r.exceptionDetails.exception && r.exceptionDetails.exception.description || JSON.stringify(r.exceptionDetails)).slice(0, 800));
    }
    return r.result ? r.result.value : undefined;
  };
  const screenshot = async (file) => {
    const r = await send('Page.captureScreenshot', { format: 'png' }, 120000);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, Buffer.from(r.data, 'base64'));
    return file;
  };
  const close = async () => {
    try { ws.close(); } catch (e) {}
    try { child.kill('SIGKILL'); } catch (e) {}
    await sleep(400);
    try { fs.rmSync(profile, { recursive: true, force: true }); } catch (e) {}
  };
  return { child, send, eval: evalExpr, screenshot, close, consoleLines };
}

module.exports = { launchChrome, sleep, findChrome };
