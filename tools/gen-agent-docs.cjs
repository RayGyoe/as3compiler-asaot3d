#!/usr/bin/env node
// Generate skills/asaot3d/references/api.md from the AS3 sources (no dependencies).
'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const KIT_ROOT = path.join(ROOT, 'kit', 'asaot', 'three');
const EXTRA_SOURCES = [
  path.join(ROOT, 'seam', 'asaot', 'three', 'app', 'Stage3DApp.as'),
];
const OUT_FILE = path.join(ROOT, 'skills', 'asaot3d', 'references', 'api.md');
const CURATED_FILE = path.join(__dirname, 'agent-docs-curated.md');

// Classes whose complete extracted public method/getter/setter/const surface is
// printed. Other classes still appear in the package index with their heritage.
const FULL_CLASSES = new Set([
  'Object3D', 'Scene', 'Mesh',
  'Camera', 'PerspectiveCamera', 'OrthographicCamera',
  'BufferGeometry', 'Material', 'MeshBasicMaterial', 'MeshStandardMaterial', 'ShaderMaterial',
  'BoxGeometry', 'PlaneGeometry', 'SphereGeometry',
  'Vector3', 'Quaternion', 'Color', 'Texture',
  'Loader', 'FileLoader', 'ImageLoader', 'TextureLoader', 'CubeTextureLoader', 'ObjectLoader', 'GLTFLoader',
  'Stage3DApp',
]);

function walkAs(dir, out = []) {
  for (const name of fs.readdirSync(dir).sort()) {
    const p = path.join(dir, name);
    const st = fs.statSync(p); // follows directory symlinks, as specified
    if (st.isDirectory()) walkAs(p, out);
    else if (st.isFile() && p.endsWith('.as')) out.push(p);
  }
  return out;
}

// Same-length mask so indices into `raw` stay valid. Comments are always blanked;
// string bodies are blanked only in `struct` so braces/parens inside GLSL strings
// cannot confuse delimiter matching. String contents in `text` are untouched.
function maskSource(src, maskStrings) {
  const out = src.split('');
  let state = 'code';
  let quote = '';
  for (let i = 0; i < src.length; i++) {
    const c = src[i];
    const n = src[i + 1];
    if (state === 'line') {
      if (c === '\n') state = 'code';
      else out[i] = ' ';
    } else if (state === 'block') {
      if (c === '*' && n === '/') { out[i] = out[i + 1] = ' '; i++; state = 'code'; }
      else if (c !== '\n') out[i] = ' ';
    } else if (state === 'string') {
      if (maskStrings && c !== '\n') out[i] = ' ';
      if (c === '\\') {
        if (maskStrings && i + 1 < src.length && src[i + 1] !== '\n') out[i + 1] = ' ';
        i++;
      } else if (c === quote) {
        state = 'code';
      }
    } else if (c === '/' && n === '/') {
      out[i] = out[i + 1] = ' '; i++; state = 'line';
    } else if (c === '/' && n === '*') {
      out[i] = out[i + 1] = ' '; i++; state = 'block';
    } else if (c === "'" || c === '"') {
      quote = c; state = 'string';
      if (maskStrings) out[i] = ' ';
    }
  }
  return out.join('');
}

function matchPair(s, openIdx, openCh, closeCh) {
  let depth = 0;
  for (let i = openIdx; i < s.length; i++) {
    if (s[i] === openCh) depth++;
    else if (s[i] === closeCh) {
      depth--;
      if (depth === 0) return i;
    }
  }
  throw new Error(`Unbalanced ${openCh}${closeCh} at character ${openIdx}`);
}

function normWs(s) {
  return s.replace(/\s+/g, ' ').trim();
}

function mdCode(s) {
  return '`' + s.replace(/\|/g, '\\|').replace(/`/g, '\\`') + '`';
}

function formatConstValue(type, rawValue) {
  const v = rawValue.trim();
  if (type === 'String' && (v.startsWith('"') || v.startsWith("'"))) {
    // Show the literal with its escapes visible and surrounding quotes explicit.
    return v;
  }
  return v;
}

function parseClassFile(file, classes) {
  const raw = fs.readFileSync(file, 'utf8');
  const text = maskSource(raw, false);
  const struct = maskSource(raw, true);
  const pkgMatch = /\bpackage\s*([A-Za-z0-9_.]*)\s*\{/.exec(struct);
  const pkg = pkgMatch ? pkgMatch[1] : '';
  const rel = path.relative(ROOT, file).split(path.sep).join('/');

  const classRe = /\bpublic\s+(?:final\s+)?class\s+([A-Za-z_]\w*)\s*([^{]*)\{/g;
  let m;
  while ((m = classRe.exec(struct)) !== null) {
    const name = m[1];
    const openBrace = m.index + m[0].lastIndexOf('{');
    const closeBrace = matchPair(struct, openBrace, '{', '}');
    const tail = normWs(m[2]);
    const ext = /\bextends\s+([\w.:]+)/.exec(tail);
    const imp = /\bimplements\s+(.+)$/.exec(tail);
    const extendsType = ext ? ext[1] : '';
    const implementsTypes = imp ? imp[1].split(',').map(normWs).filter(Boolean) : [];

    const bodyText = text.slice(openBrace + 1, closeBrace);
    const bodyStruct = struct.slice(openBrace + 1, closeBrace);

    const consts = [];
    const constRe = /\bpublic\s+static\s+const\s+([A-Za-z_]\w*)\s*:\s*([\w.<>]+)\s*=/g;
    let cm;
    while ((cm = constRe.exec(bodyStruct)) !== null) {
      const valStart = cm.index + cm[0].length;
      // Find the terminating semicolon (string semicolons are blanked in struct).
      let end = valStart;
      while (end < bodyStruct.length && bodyStruct[end] !== ';') end++;
      const rawVal = bodyText.slice(valStart, end).trim();
      if (!rawVal) continue;
      const type = cm[2];
      let shown = normWs(rawVal);
      if (shown.length > 240) shown = shown.slice(0, 237) + '...';
      consts.push({ name: cm[1], type, value: shown });
    }

    const methods = [];
    const fnRe = /\bpublic\s+(?:(static)\s+)?function\s+(?:(get|set)\s+)?([A-Za-z_]\w*)\s*\(/g;
    let fm;
    while ((fm = fnRe.exec(bodyStruct)) !== null) {
      const isStatic = Boolean(fm[1]);
      const accessor = fm[2] || '';
      const methodName = fm[3];
      if (!accessor && methodName === name) continue; // constructor omitted
      const openParen = fm.index + fm[0].lastIndexOf('(');
      const closeParen = matchPair(bodyStruct, openParen, '(', ')');
      let after = closeParen + 1;
      while (after < bodyStruct.length && /\s/.test(bodyStruct[after])) after++;
      let end = after;
      while (end < bodyStruct.length && bodyStruct[end] !== '{' && bodyStruct[end] !== ';') end++;
      const returnPart = normWs(bodyText.slice(after, end));
      const params = normWs(bodyText.slice(openParen + 1, closeParen));
      const prefix = `${isStatic ? 'static ' : ''}${accessor ? accessor + ' ' : ''}${methodName}`;
      const sig = `${prefix}(${params})${returnPart && returnPart.startsWith(':') ? returnPart : ''}`;
      if (!methods.some((x) => x.sig === sig)) methods.push({ name: methodName, accessor, sig });
    }
    methods.sort((a, b) => a.sig.localeCompare(b.sig));

    classes.push({
      pkg, name, extendsType, implementsTypes, consts, methods,
      source: rel,
      full: FULL_CLASSES.has(name),
    });
  }
}

function heritage(c) {
  const parts = [];
  if (c.extendsType) parts.push(`extends ${c.extendsType}`);
  if (c.implementsTypes.length) parts.push(`implements ${c.implementsTypes.join(', ')}`);
  return parts.length ? parts.join(' ') : '(no superclass)';
}

function generate() {
  const files = walkAs(KIT_ROOT).concat(EXTRA_SOURCES);
  const classes = [];
  for (const f of files) parseClassFile(f, classes);
  classes.sort((a, b) => (a.pkg + '.' + a.name).localeCompare(b.pkg + '.' + b.name));

  const byPkg = new Map();
  for (const c of classes) {
    if (!byPkg.has(c.pkg)) byPkg.set(c.pkg, []);
    byPkg.get(c.pkg).push(c);
  }

  const lines = [];
  lines.push('<!-- GENERATED by tools/gen-agent-docs.cjs from kit/ and seam/ -- DO NOT HAND-EDIT -->');
  lines.push('');
  lines.push('# asaot3d API reference (extracted from source)');
  lines.push('');
  lines.push(`Source scan: ${files.length} AS3 files (kit/asaot/three plus seam/asaot/three/app/Stage3DApp.as), ${classes.length} public classes.`);
  lines.push('Regenerate: `node tools/gen-agent-docs.cjs`; verify freshness: `npm run check:agent-docs` (or `node tools/gen-agent-docs.cjs --check`).');
  lines.push('Constructors and non-public members are omitted below; read the listed file for constructor parameters and public `var` fields. The geometry base class in this kit is `BufferGeometry` (there is no `Geometry` class).');
  lines.push('');
  lines.push('## Full package/class index');
  lines.push('');
  for (const pkg of [...byPkg.keys()].sort()) {
    const list = byPkg.get(pkg);
    lines.push(`### \`${pkg || '(default package)'}\` (${list.length})`);
    lines.push('');
    for (const c of list) {
      lines.push(`- ${mdCode(c.name)} ${heritage(c)}${c.full ? ' **[full API below]**' : ''}`);
    }
    lines.push('');
  }

  lines.push('## Core classes: public methods, accessors, and static constants');
  lines.push('');
  for (const c of classes.filter((x) => x.full)) {
    lines.push(`### \`${c.pkg ? c.pkg + '.' : ''}${c.name}\``);
    lines.push('');
    lines.push(`${heritage(c)}. Source: \`${c.source}\`.`);
    lines.push('');
    if (c.consts.length) {
      lines.push('Static constants:');
      for (const k of c.consts) {
        lines.push(`- ${mdCode(`${k.name}:${k.type} = ${k.value}`)}`);
      }
      lines.push('');
    }
    if (c.methods.length) {
      lines.push('Methods / properties:');
      for (const m of c.methods) lines.push(`- ${mdCode(m.sig)}`);
      lines.push('');
    }
  }

  const curated = fs.readFileSync(CURATED_FILE, 'utf8').trim();
  if (!curated.includes('D1') || !curated.includes('D18')) {
    throw new Error('tools/agent-docs-curated.md must contain the verified D1-D18 table');
  }
  lines.push(curated);
  lines.push('');
  return lines.join('\n');
}

const output = generate();
const check = process.argv.slice(2).includes('--check');
if (check) {
  let current = null;
  try { current = fs.readFileSync(OUT_FILE, 'utf8'); } catch (_) { /* missing */ }
  if (current !== output) {
    console.error(`api.md is stale or missing: run node tools/gen-agent-docs.cjs (${Buffer.byteLength(output)} expected bytes)`);
    process.exit(1);
  }
  console.log(`api.md --check OK (${Buffer.byteLength(output)} bytes)`);
} else {
  fs.mkdirSync(path.dirname(OUT_FILE), { recursive: true });
  fs.writeFileSync(OUT_FILE, output);
  console.log(`wrote ${path.relative(ROOT, OUT_FILE)} (${Buffer.byteLength(output)} bytes)`);
}
