#!/usr/bin/env node
// build-sh-web.cjs -- build Shanghai web page and wire its CJK fallback font into FONT_URLS.
//
// Why a wrapper instead of editing tools/build-web.cjs: the gallery rewrites every page's
// `var FONT_URLS = [...]` to `['../fonts/Arial.ttf']`, and Arial has no CJK glyphs. Fonts are
// registered in order via `sk_fontmgr_register_data`, so appending our MiSans UI subset after
// Arial keeps Latin HUD text on Arial and lets Chinese asaotui labels fall back to the subset.
// Subset generation: python apps/shanghai/tools/subset_ui_font.py (see repo script below).
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const HERE = path.resolve(__dirname, '..');
const ROOT = path.resolve(HERE, '..', '..');

const outIdx = process.argv.indexOf('--out');
const outDir = outIdx >= 0 ? process.argv[outIdx + 1] : 'site';
const args = [path.join(ROOT, 'tools', 'build-web.cjs'), '--only', 'shanghai', '--out', outDir];

console.log('build-sh-web: running build-web.cjs --only shanghai --out ' + outDir);
execFileSync(process.execPath, args, { cwd: ROOT, stdio: 'inherit' });

const htmlPath = path.join(ROOT, outDir, 'shanghai', 'index.html');
if (!fs.existsSync(htmlPath)) throw new Error('expected built page not found: ' + htmlPath);

const fontSrc = path.join(ROOT, 'assets', 'shanghai', 'fonts', 'Shanghai-UI.ttf');
const fontDst = path.join(ROOT, outDir, 'fonts', 'Shanghai-UI.ttf');
if (!fs.existsSync(fontSrc)) throw new Error('subset font missing: ' + fontSrc);
fs.mkdirSync(path.dirname(fontDst), { recursive: true });
fs.copyFileSync(fontSrc, fontDst);

let html = fs.readFileSync(htmlPath, 'utf8');
const re = /var FONT_URLS = \[[^\]]*\];/;
if (!re.test(html)) throw new Error('generated page has no FONT_URLS declaration');
html = html.replace(re, 'var FONT_URLS = ' + JSON.stringify(['../fonts/Arial.ttf', '../fonts/Shanghai-UI.ttf']) + ';');
fs.writeFileSync(htmlPath, html, 'utf8');
console.log('build-sh-web: wired FONT_URLS (Arial + Shanghai-UI subset ' +
            fs.statSync(fontSrc).size + ' bytes) into ' + htmlPath);
