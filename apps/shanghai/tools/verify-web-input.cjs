#!/usr/bin/env node
// verify-web-input.cjs -- real-Chrome CDP keyboard verification for Shanghai Web build.
//
// Sends trusted Input.dispatchKeyEvent events to a headed Chrome window running
// site/shanghai/index.html (built by build-sh-web.cjs) and asserts BOTH:
//   1) semantic log lines from __ascStdout for hotkeys (J/K/B/N, 1..5/0, V, Shift+5, P, [ ]);
//   2) actual screen pixel diffs for pure-visual toggles M (minimap) and H (UI panel);
//   3) zero Stage3DApp frame errors, zero shader compile failures, zero uncaught exceptions.
//
// Usage (from asaot3d root, after node apps/shanghai/tools/build-sh-web.cjs):
//   node apps/shanghai/tools/verify-web-input.cjs [--headless]
'use strict';

const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { spawn, execFileSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '..', '..', '..');
const SITE = path.join(ROOT, 'site');
const OUT = path.join(ROOT, 'temp', 'sh-web-input');
const HEADLESS = process.argv.includes('--headless');

const CHROME_CANDIDATES = [
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
];

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.wasm': 'application/wasm',
  '.data': 'application/octet-stream',
  '.ttf': 'font/ttf',
  '.json': 'application/json',
  '.png': 'image/png',
};

function startServer() {
  return new Promise((resolve) => {
    const srv = http.createServer((req, res) => {
      const u = decodeURIComponent((req.url || '/').split('?')[0]);
      let fp = path.join(SITE, u === '/' ? 'index.html' : u);
      if (!fp.startsWith(SITE)) { res.writeHead(403); res.end(); return; }
      fs.stat(fp, (err, st) => {
        if (err || !st.isFile()) { res.writeHead(404); res.end('not found: ' + u); return; }
        res.writeHead(200, { 'Content-Type': MIME[path.extname(fp)] || 'application/octet-stream' });
        fs.createReadStream(fp).pipe(res);
      });
    });
    srv.listen(0, '127.0.0.1', () => resolve({ srv, port: srv.address().port }));
  });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function main() {
  fs.mkdirSync(OUT, { recursive: true });
  const { srv, port } = await startServer();
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'sh-web-keys-'));
  const bin = CHROME_CANDIDATES.find((p) => fs.existsSync(p));
  if (!bin) throw new Error('Chrome not found');
  const flags = [
    '--remote-debugging-port=0',
    '--user-data-dir=' + profile,
    '--no-first-run', '--no-default-browser-check',
    '--disable-background-timer-throttling', '--disable-renderer-backgrounding',
    '--disable-backgrounding-occluded-windows',
    '--hide-scrollbars',
    '--autoplay-policy=no-user-gesture-required',
    '--window-position=0,0', '--window-size=1520,1000',
  ];
  if (HEADLESS) flags.push('--headless=new');
  flags.push('about:blank');
  const child = spawn(bin, flags, { stdio: 'ignore' });

  let ws = null;
  const cleanup = () => {
    try { if (ws) ws.close(); } catch (_) {}
    try { child.kill(); } catch (_) {}
    if (process.platform === 'win32') {
      try { execFileSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch (_) {}
    }
    try { srv.close(); } catch (_) {}
  };

  try {
    const activeFile = path.join(profile, 'DevToolsActivePort');
    let activeTxt = '';
    for (let i = 0; i < 100; i++) {
      if (fs.existsSync(activeFile)) { activeTxt = fs.readFileSync(activeFile, 'utf8').trim(); if (activeTxt) break; }
      await sleep(150);
    }
    const cdpPort = activeTxt.split(/\r?\n/)[0].trim();
    let pageTarget = null;
    for (let i = 0; i < 50; i++) {
      const list = await (await fetch('http://127.0.0.1:' + cdpPort + '/json')).json();
      pageTarget = list.find((t) => t.type === 'page');
      if (pageTarget) break;
      await sleep(100);
    }

    ws = new WebSocket(pageTarget.webSocketDebuggerUrl);
    await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
    let msgId = 0;
    const pending = new Map();
    const exceptions = [];
    ws.onmessage = (ev) => {
      const m = JSON.parse(ev.data);
      if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
      if (m.method === 'Runtime.exceptionThrown') {
        const d = m.params.exceptionDetails;
        const txt = d.exception && d.exception.description ? d.exception.description : d.text;
        if (String(txt).indexOf('unwind') < 0) exceptions.push(txt);
      }
    };
    const send = (method, params = {}) => new Promise((resolve, reject) => {
      const id = ++msgId;
      pending.set(id, (m) => (m.error ? reject(new Error(method + ': ' + JSON.stringify(m.error))) : resolve(m.result)));
      ws.send(JSON.stringify({ id, method, params }));
    });

    await send('Runtime.enable');
    await send('Page.enable');
    await send('Page.bringToFront');
    await send('Page.navigate', { url: 'http://127.0.0.1:' + port + '/shanghai/index.html' });

    // Wait until [Shanghai] READY appears in __ascStdout (up to 90 s)
    let ready = false;
    for (let i = 0; i < 240; i++) {
      await sleep(350);
      if (i % 20 === 19) {
        const pr = await send('Runtime.evaluate', { expression: '(window.__ascStdout||[]).length', returnByValue: true });
        console.log('  waiting for READY... ' + ((i + 1) * 0.35).toFixed(1) + 's, stdout lines=' + (pr.result ? pr.result.value : '?'));
      }
      const r = await send('Runtime.evaluate', { expression: '(window.__ascStdout||[]).join("\\n")', returnByValue: true });
      const txt = r.result && r.result.value ? String(r.result.value) : '';
      if (txt.indexOf('[Shanghai] READY') >= 0) { ready = true; break; }
    }
    if (!ready) {
      const diag = await send('Runtime.evaluate', { expression: 'JSON.stringify({href: location.href, title: document.title, out: (window.__ascStdout||[]).slice(-25), err: (window.__ascStderr||[]).slice(-25), loading: document.getElementById("asc-loading-msg") ? document.getElementById("asc-loading-msg").textContent : null})', returnByValue: true });
      console.log('DIAG not ready:', diag.result && diag.result.value);
      const shot = await send('Page.captureScreenshot', { format: 'png' });
      fs.writeFileSync(path.join(OUT, 'not-ready.png'), Buffer.from(shot.data, 'base64'));
      throw new Error('Shanghai Web page did not reach [Shanghai] READY within 90 s');
    }
    await sleep(2500); // let frames settle

    // Focus canvas by clicking open sky area (x=400, y=180, far from right panel & minimap)
    await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: 400, y: 180, button: 'left', clickCount: 1 });
    await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: 400, y: 180, button: 'left', clickCount: 1 });
    await sleep(300);

    const stdoutNow = async () => {
      const r = await send('Runtime.evaluate', { expression: '(window.__ascStdout||[]).join("\\n")', returnByValue: true });
      return String(r.result && r.result.value || '');
    };

    const results = [];
    const check = (name, ok, detail) => {
      results.push({ name, ok: !!ok, detail: String(detail || '') });
      console.log((ok ? '  PASS  ' : '  FAIL  ') + name + (detail ? '  -> ' + detail : ''));
    };

    async function dispatch(type, key, code, vk, text, modifiers) {
      await send('Input.dispatchKeyEvent', Object.assign({ type, key, code, windowsVirtualKeyCode: vk, nativeVirtualKeyCode: vk }, modifiers ? { modifiers } : {}, text ? { text } : {}));
    }

    async function pressPrintable(ch) {
      const up = ch.toUpperCase();
      const code = 'Key' + up;
      const vk = up.charCodeAt(0);
      await dispatch('keyDown', ch, code, vk, ch, 0);
      await sleep(45);
      await dispatch('keyUp', ch, code, vk, null, 0);
      await sleep(380); // frames must observe justPressed
    }

    async function expectLog(label, needle, fn) {
      const before = (await stdoutNow()).length;
      await fn();
      await sleep(400);
      const after = await stdoutNow();
      const fresh = after.slice(Math.max(0, before - 10));
      check(label, fresh.indexOf(needle) >= 0, (fresh.match(/Shanghai [^\n]+/g) || []).slice(-2).join(' | ') || fresh.slice(0, 160));
    }

    async function screenshot(name) {
      const r = await send('Page.captureScreenshot', { format: 'png' });
      const p = path.join(OUT, name + '.png');
      fs.writeFileSync(p, Buffer.from(r.data, 'base64'));
      return p;
    }

    // 1) LED show + drones linked J (twice)
    await expectLog('J turns LED show & drones OFF', 'Shanghai LED show & drones off', () => pressPrintable('j'));
    await expectLog('J turns LED show & drones ON again', 'Shanghai LED show & drones on', () => pressPrintable('j'));
    // PLAN P6 named keys V (cycle viewpoint) and L (uplight toggle off/on)
    await expectLog('V cycles viewpoint', 'Shanghai view', () => pressPrintable('v'));
    await expectLog('L turns scenic uplight OFF', 'Shanghai uplight off', () => pressPrintable('l'));
    await expectLog('L turns scenic uplight ON again', 'Shanghai uplight on', () => pressPrintable('l'));
    // 2) K standalone drones toggle (twice)
    await expectLog('K drones only OFF', 'Shanghai drones only off', () => pressPrintable('k'));
    await expectLog('K drones only ON', 'Shanghai drones only on', () => pressPrintable('k'));
    // 3) B ship horn (also enables sound first time) + N sound toggle
    await expectLog('B triggers ship horn on nearest vessel', 'Shanghai ship horn nearestDist=', () => pressPrintable('b'));
    // N toggles audio from whatever state B left it in
    {
      const before = (await stdoutNow()).length;
      await pressPrintable('n');
      await sleep(400);
      const fresh = (await stdoutNow()).slice(Math.max(0, before - 10));
      check('N key toggles audio state log', /Shanghai audio (on|off)/.test(fresh), (fresh.match(/Shanghai [^\n]+/g) || []).slice(-1)[0]);
    }
    // 4) Player modes 1..5 then 0 back to free camera
    for (let m = 1; m <= 5; m++) {
      await expectLog('Digit ' + m + ' selects player mode ' + m, 'Shanghai player mode ' + m, () => pressPrintable(String(m)));
      if (m === 1) {
        // Hold W for 650 ms to exercise continuous movement input
        await send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'w', code: 'KeyW', windowsVirtualKeyCode: 87, nativeVirtualKeyCode: 87, text: 'w' });
        await sleep(650);
        await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'w', code: 'KeyW', windowsVirtualKeyCode: 87, nativeVirtualKeyCode: 87 });
      }
    }
    await expectLog('Digit 0 returns to free camera mode 0', 'Shanghai player mode 0', () => pressPrintable('0'));
    // 5) Shift+5 selects viewpoint 5
    {
      const before = (await stdoutNow()).length;
      await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, nativeVirtualKeyCode: 16, modifiers: 8 });
      await sleep(40);
      await dispatch('keyDown', '5', 'Digit5', 53, null, 8);
      await sleep(45);
      await dispatch('keyUp', '5', 'Digit5', 53, null, 8);
      await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, nativeVirtualKeyCode: 16, modifiers: 0 });
      await sleep(500);
      const fresh = (await stdoutNow()).slice(Math.max(0, before - 10));
      check('Shift+5 jumps to viewpoint 5 (豫园湖心亭)', fresh.indexOf('Shanghai view 5:') >= 0, (fresh.match(/Shanghai view [^\n]+/g) || []).slice(-1)[0]);
    }
    // 6) P cycles preset and [ clock
    await expectLog('P cycles weather preset', 'Shanghai preset', () => pressPrintable('p'));
    {
      const before = (await stdoutNow()).length;
      await dispatch('keyDown', '[', 'BracketLeft', 219, '[', 0);
      await sleep(45);
      await dispatch('keyUp', '[', 'BracketLeft', 219, null, 0);
      await sleep(500);
      const fresh = (await stdoutNow()).slice(Math.max(0, before - 10));
      check('[ key shifts clock hour -1', fresh.indexOf('Shanghai hour ->') >= 0, (fresh.match(/Shanghai hour ->[^\n]+/g) || []).slice(-1)[0]);
    }

    // 7) M minimap toggle & H panel hide via pixel diffs (return to view 0 preset 1 first for clean baseline)
    await pressPrintable('0'); // mode already 0 (no-op)
    // Re-apply preset 1 via view 0 via Shift+0? Use view 0 Shift+0
    await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, nativeVirtualKeyCode: 16, modifiers: 8 });
    await dispatch('keyDown', '0', 'Digit0', 48, null, 8);
    await dispatch('keyUp', '0', 'Digit0', 48, null, 8);
    await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, nativeVirtualKeyCode: 16, modifiers: 0 });
    await sleep(600);
    const s0 = await screenshot('baseline');
    await pressPrintable('m'); // M off
    const sMoff = await screenshot('m-off');
    await pressPrintable('m'); // M on again
    const sMon = await screenshot('m-on');
    await pressPrintable('h'); // H hide panel
    const sHoff = await screenshot('h-hidden');
    await pressPrintable('h'); // H show again
    const sHon = await screenshot('h-shown');

    const py = [
      'from PIL import Image, ImageChops, ImageStat',
      'import json',
      'paths = ' + JSON.stringify([s0, sMoff, sMon, sHoff, sHon]),
      'def box(p, rect):',
      '    return Image.open(p).convert("RGB").crop(rect)',
      'im0 = Image.open(paths[0])',
      'w, h = im0.size',
      'mb = (12, max(0, h-345), 205, max(1, h-12))',
      'pb = (max(0, w-260), 10, max(1, w-14), min(h, 560))',
      'def mad(a, b, rect):',
      '    ia, ib = box(a, rect), box(b, rect)',
      '    return sum(ImageStat.Stat(ImageChops.difference(ia, ib)).mean)/3.0',
      'print(json.dumps({"mOffDiff": mad(paths[0], paths[1], mb), "mRestoreDiff": mad(paths[0], paths[2], mb), "hHideDiff": mad(paths[0], paths[3], pb), "hRestoreDiff": mad(paths[0], paths[4], pb), "size": [w,h], "mb": mb, "pb": pb}))',
    ].join('\n');
    const stats = JSON.parse(execFileSync('python', ['-c', py], { encoding: 'utf8' }).trim());
    console.log('pixel diffs:', JSON.stringify(stats));
    check('M key hides minimap (pixel diff > 15) & restores', stats.mOffDiff > 15 && stats.mRestoreDiff < stats.mOffDiff * 0.35, 'offDiff=' + stats.mOffDiff.toFixed(1) + ' restoreDiff=' + stats.mRestoreDiff.toFixed(1));
    check('H key hides Chinese panel (pixel diff > 15) & restores', stats.hHideDiff > 15 && stats.hRestoreDiff < stats.hHideDiff * 0.35, 'offDiff=' + stats.hHideDiff.toFixed(1) + ' restoreDiff=' + stats.hRestoreDiff.toFixed(1));

    // 8) Batch B/C experience features: Tab full-screen map modal, Esc close, Z POV style, U aerial, O GTAO, shade height grid
    const mBefore = await stdoutNow();
    await dispatch('keyDown', 'Tab', 'Tab', 9, null, 0);
    await sleep(45);
    await dispatch('keyUp', 'Tab', 'Tab', 9, null, 0);
    await sleep(800);
    const mOpenOut = await stdoutNow();
    const sMapOpen = await screenshot('map-modal');
    await dispatch('keyDown', 'Escape', 'Escape', 27, null, 0);
    await sleep(45);
    await dispatch('keyUp', 'Escape', 'Escape', 27, null, 0);
    await sleep(500);
    const mCloseOut = await stdoutNow();
    const sMapClosed = await screenshot('map-closed');
    const mapPy = [
      'from PIL import Image, ImageChops, ImageStat',
      'import json, sys',
      'a, b = Image.open(sys.argv[1]).convert("RGB"), Image.open(sys.argv[2]).convert("RGB")',
      'print(round(sum(ImageStat.Stat(ImageChops.difference(a, b)).mean) / 3.0, 2))',
    ].join('\n');
    const mapDiff = Number(execFileSync('python', ['-c', mapPy, sMapOpen, sMapClosed], { encoding: 'utf8' }).trim());
    check('Tab opens full-screen map (log + visual diff > 20)',
      mOpenOut.slice(mBefore.length).indexOf('Shanghai city map open') >= 0 && mapDiff > 20,
      'diff=' + mapDiff);
    check('Esc closes map modal (log)',
      mCloseOut.slice(mOpenOut.length).indexOf('Shanghai city map closed') >= 0, 'esc');

    const zBefore = await stdoutNow();
    await pressPrintable('z');
    await sleep(300);
    const zOut = (await stdoutNow()).slice(zBefore.length);
    check('Z cycles camera style (POV style 1 logged)', zOut.indexOf('Shanghai camera style 1') >= 0, zOut.trim().slice(-120));

    const uBefore = await stdoutNow();
    await pressPrintable('u');
    await sleep(250);
    await pressPrintable('u');
    await sleep(250);
    const uOut = (await stdoutNow()).slice(uBefore.length);
    check('U toggles aerial director on/off', uOut.indexOf('Shanghai aerial director on') >= 0 && uOut.indexOf('Shanghai aerial director off') >= 0, 'u');

    const oBefore = await stdoutNow();
    await pressPrintable('o');
    await sleep(200);
    await pressPrintable('o');
    await sleep(200);
    const oOut = (await stdoutNow()).slice(oBefore.length);
    check('O toggles GTAO off and on', oOut.indexOf('Shanghai GTAO: off') >= 0 && oOut.indexOf('Shanghai GTAO: on') >= 0, 'o');

    check('Shanghai shade height grid (shade.bin) loaded on Web', (await stdoutNow()).indexOf('shadeGrid loaded 2213x2019') >= 0, 'shadeGrid');

    // Global health checks across the whole run
    const allOut = await stdoutNow();
    const frameErrors = (allOut.match(/Stage3DApp frame error/g) || []).length;
    const compileFails = (allOut.match(/failed to compile/gi) || []).length;
    check('zero Stage3DApp frame errors over whole run', frameErrors === 0, frameErrors);
    check('zero shader compile failures', compileFails === 0, compileFails);
    check('zero uncaught JS/wasm exceptions', exceptions.length === 0, exceptions.slice(0, 2).join('; '));

    fs.writeFileSync(path.join(OUT, 'report.json'), JSON.stringify({ pass: results.every((r) => r.ok), results, stats }, null, 2));
    const passCount = results.filter((r) => r.ok).length;
    console.log('\nShanghai Web input verification: ' + passCount + '/' + results.length + (results.every((r) => r.ok) ? ' PASS' : ' FAIL'));
    cleanup();
    process.exit(results.every((r) => r.ok) ? 0 : 1);
  } catch (err) {
    console.error('verify-web-input failed:', err && err.stack || err);
    cleanup();
    process.exit(1);
  }
}

main();
