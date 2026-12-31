#!/usr/bin/env node
// run-dump.cjs -- run Shanghai.exe natively with ASC_GPU_DUMP readback and clean teardown.
//
// Usage (from asaot3d root):
//   node apps/shanghai/tools/run-dump.cjs --out temp/sh-0.bmp --frame 180 [--timeout 90000]
//   Optional pass-through preset/keystroke automation is done separately via CDP on web;
//   native scripted runs pass env vars through (e.g. SH_PRESET, SH_VIEW -- see Shanghai.as).
//
// Uses ONLY child.kill() on the spawned PID after BMP appears (or timeout).
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawn, execFileSync } = require('node:child_process');

function arg(name, dflt) {
  const i = process.argv.indexOf('--' + name);
  return i >= 0 && process.argv[i + 1] ? process.argv[i + 1] : dflt;
}

const HERE = path.resolve(__dirname, '..');
const ROOT = path.resolve(HERE, '..', '..');
const exe = path.join(HERE, 'Shanghai.exe');
const outBmp = path.resolve(arg('out', path.join(ROOT, 'temp', 'shanghai-dump.bmp')));
const frame = Number(arg('frame', 180));
const timeoutMs = Number(arg('timeout', 120000));
const extraEnv = {};
// Accept --env KEY=VAL repeated
for (let i = 2; i < process.argv.length; i++) {
  if (process.argv[i] === '--env' && process.argv[i + 1]) {
    const kv = process.argv[i + 1];
    const eq = kv.indexOf('=');
    if (eq > 0) extraEnv[kv.slice(0, eq)] = kv.slice(eq + 1);
  }
}

// apps/shanghai/assets is a NTFS junction to <repo>/assets (created by build.sh), so
// app:/assets/shanghai/... reads canonical repo assets directly -- no copy needed.

// Inject optional deterministic startup view/preset via assets/shanghai/boot.txt
const bootPath = path.join(ROOT, 'assets', 'shanghai', 'boot.txt');
const hasView = process.argv.indexOf('--view') >= 0;
const hasPreset = process.argv.indexOf('--preset') >= 0;
const hasMode = process.argv.indexOf('--mode') >= 0;
const hasUi = process.argv.indexOf('--ui') >= 0;
const v = Number(arg('view', 0)), pr = Number(arg('preset', 1)), md = Number(arg('mode', 0));
const uiFlag = hasUi ? 1 : 0;
// Always write deterministic boot config for dump runs (clean UI by default; --ui shows panel/map).
const bootFields = [v, pr, uiFlag, md];
if (arg('cam', '')) bootFields.push(...String(arg('cam', '')).split(','));
fs.writeFileSync(bootPath, bootFields.join(','), 'utf8');

fs.mkdirSync(path.dirname(outBmp), { recursive: true });
if (fs.existsSync(outBmp)) fs.unlinkSync(outBmp);
const logPath = outBmp + '.log';
const logStream = fs.createWriteStream(logPath, { flags: 'w' });

const env = Object.assign({}, process.env, {
  ASC_GPU_DUMP: outBmp,
  ASC_GPU_DUMP_AT: String(frame)
}, extraEnv);

const t0 = Date.now();
const child = spawn(exe, [], {
  cwd: HERE,
  env,
  windowsHide: false,
  stdio: ['ignore', 'pipe', 'pipe']
});
child.stdout.on('data', (d) => logStream.write(d));
child.stderr.on('data', (d) => logStream.write(d));

let settled = false;
function finish(code, reason) {
  if (settled) return;
  settled = true;
  try { child.kill(); } catch (_) {}
  try { if (fs.existsSync(bootPath)) fs.unlinkSync(bootPath); } catch (_) {}
  // Ensure child process terminated on Windows
  try { execFileSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' }); } catch (_) {}
  setTimeout(() => {
    logStream.end();
    const elapsed = Date.now() - t0;
    const ok = fs.existsSync(outBmp) && fs.statSync(outBmp).size > 1024;
    console.log('run-dump: ' + (ok ? 'OK' : 'NO-BMP') + ' reason=' + reason +
                ' exitCode=' + code + ' elapsedMs=' + elapsed +
                ' bmpBytes=' + (fs.existsSync(outBmp) ? fs.statSync(outBmp).size : 0) +
                ' bmp=' + outBmp + ' log=' + logPath);
    process.exit(ok ? 0 : 1);
  }, 800);
}

child.on('exit', (code) => finish(code, 'process-exit'));
setTimeout(() => {
  // Give a short grace window if dump is mid-write
  finish(null, 'bmp-detected');
}, timeoutMs);
// Also poll for early finish once frame is ready (non-blocking wait, gives frames time to settle)
const poll = setInterval(() => {
  if (settled) { clearInterval(poll); return; }
  if (fs.existsSync(outBmp) && fs.statSync(outBmp).size > 1024) {
    const age = Date.now() - fs.statSync(outBmp).mtimeMs;
    // Wait 1.5 s more after dump so log flushes all pass messages
    if (age > 1500) { clearInterval(poll); finish(null, 'bmp-written'); }
  }
}, 500);
