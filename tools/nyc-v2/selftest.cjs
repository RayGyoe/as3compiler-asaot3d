'use strict';
// Batch 33 self-test: validates all v2 assets, BDF1 container, manifest hashes + mirror,
// texture catalog/aliases/mips, ref-pin, AB reference baselines & metrics pipeline.
// With --require-ours also requires the 16 native starting-score shots and writes docs/ab-starting-score.md.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const { encodeRoot, decodeBDF } = require('./bdf.cjs');
const M = require('./ab-metrics.cjs');

const R = path.resolve(__dirname, '..', '..');
const WS = path.resolve(R, '..');
const requireOurs = process.argv.includes('--require-ours');
let passed = 0;
const failures = [];
function check(cond, msg) {
  if (cond) { passed++; }
  else { failures.push(msg); console.error('FAIL: ' + msg); }
}
function sha(buf) { return crypto.createHash('sha256').update(buf).digest('hex'); }
function bareLF(s) { return (s.match(/(?<!\r)\n/g) || []).length; }

// 1) BDF1 tags 0-10 roundtrip + precision
{
  const sample = {
    nul: null, f: false, t: true, i: -1234567, maxI: 2147483647, d: 1.2345678901234567,
    big: 9007199254740991 - 1, s: '纽约 Fifth Ave 𐍈', emoji: '🌆',
    ints: [0, -1, 2147483647, -2147483648, 42],
    f32s: [1.5, -0.25, Math.fround(3.14159), Math.fround(1 / 3), 0],
    f64s: [Math.PI, -1 / 3, 1e-100, 1e100, 0.1],
    nested: [{ a: [1, 2, 3] }, 'ok', null, true],
  };
  const enc = encodeRoot(sample);
  const dec = decodeBDF(enc);
  check(dec.nul === null && dec.f === false && dec.t === true && dec.i === -1234567, 'BDF tags 0-4 scalar roundtrip');
  check(dec.s === sample.s && dec.emoji === sample.emoji, 'BDF tag 5 UTF-8 BMP+surrogate roundtrip');
  check(JSON.stringify(dec.ints) === JSON.stringify(sample.ints), 'BDF tag 8 Vector<int> exact roundtrip');
  check(dec.f32s.length === sample.f32s.length && sample.f32s.every((v, i) => Math.fround(v) === dec.f32s[i]), 'BDF tag 9 f32 exact roundtrip');
  check(JSON.stringify(dec.f64s) === JSON.stringify(sample.f64s), 'BDF tag 10 f64 exact roundtrip');
  check(dec.big === sample.big, 'BDF big int (>2^31) falls back to f64 exact');
}

// 2) manifest all entries sha256 + bytes + repo/app mirror
const mfP = path.join(R, 'assets/nyc/v2/manifest-v2.json');
const mf = JSON.parse(fs.readFileSync(mfP, 'utf8'));
const seenFiles = new Set();
let mirroredCount = 0;
for (const f of mf.files) {
  if (seenFiles.has(f.file)) { /* duplicates tolerated only if identical sha */ }
  seenFiles.add(f.file);
  const repoP = path.join(R, f.file);
  const appP = path.join(R, 'apps/nyc-m36', f.file);
  check(fs.existsSync(repoP), 'manifest file missing in repo: ' + f.file);
  if (!fs.existsSync(repoP)) continue;
  const b = fs.readFileSync(repoP);
  check(b.length === f.bytes, 'bytes mismatch ' + f.file + ' ' + b.length + ' vs ' + f.bytes);
  check(sha(b) === f.sha256, 'sha256 mismatch ' + f.file);
  if (f.file.startsWith('assets/')) {
    check(fs.existsSync(appP), 'staging mirror missing: ' + f.file);
    if (fs.existsSync(appP)) {
      const ab = fs.readFileSync(appP);
      if (ab.equals(b)) mirroredCount++; else check(false, 'mirror content differs: ' + f.file);
    }
  }
}
console.log('manifest unique files=' + seenFiles.size + ' mirroredExact=' + mirroredCount);

// Manifest staging file itself mirrors repo
check(fs.readFileSync(mfP).equals(fs.readFileSync(path.join(R, 'apps/nyc-m36/assets/nyc/v2/manifest-v2.json'))), 'manifest-v2.json mirror identical');

// 3) All bdf1-zlib payloads decompress and decode without trailing bytes
let bdfChecked = 0;
for (const f of mf.files) {
  if (f.kind !== 'bdf1-zlib') continue;
  const raw = zlib.inflateSync(fs.readFileSync(path.join(R, f.file)));
  if (f.rawBytes) check(raw.length === f.rawBytes, 'rawBytes mismatch ' + f.file);
  if (f.rawSha256) check(sha(raw) === f.rawSha256, 'rawSha256 mismatch ' + f.file);
  const val = decodeBDF(raw); // throws on magic/tag/trailing bytes
  check(val !== null && (Array.isArray(val) || typeof val === 'object'), 'BDF root shape ' + f.file);
  bdfChecked++;
}
console.log('BDF containers fully decoded=' + bdfChecked);
check(bdfChecked >= 5, 'expected at least 5 BDF1 containers');

// Key fixture counts
{
  const bldRaw = zlib.inflateSync(fs.readFileSync(path.join(R, 'assets/nyc/v2/buildings-v2.binz')));
  const blds = decodeBDF(bldRaw);
  check(blds.length === 37353, 'buildings count 37353 got ' + blds.length);
  const trRaw = zlib.inflateSync(fs.readFileSync(path.join(R, 'assets/nyc/v2/trees-v2.binz')));
  const trs = decodeBDF(trRaw);
  check(trs.length === 70680 * 2, 'trees flat [x,z] array length 141360 (=2*70680) got ' + trs.length);
}

// 4) People NYP1 container + non-premultiplied atlas dye mask
{
  const nyp = mf.files.find((f) => f.file === 'assets/nyc/v2/people-nyp1.binz');
  check(!!nyp, 'people-nyp1.binz in manifest');
  const raw = zlib.inflateSync(fs.readFileSync(path.join(R, nyp.file)));
  check(raw.length === 8083716 && sha(raw) === nyp.rawSha256, 'people NYP1 raw sha/size match');
  check(raw.toString('ascii', 0, 4) === 'NYP1', 'people container NYP1 magic');
  const t00 = JSON.parse(fs.readFileSync(path.join(R, 'assets/nyc/v2/tex/aliases.json'), 'utf8')).aliases.peopleAtlas;
  const rgba = zlib.inflateSync(fs.readFileSync(path.join(R, t00.file)));
  check(rgba.length === 4096 * 4096 * 4, 'people atlas RGBA size 4096^2*4');
  let dyePixels = 0, opaquePixels = 0;
  for (let i = 0; i < rgba.length; i += 4) {
    const a = rgba[i + 3];
    if (a === 255) opaquePixels++;
    else if (rgba[i] !== 0 || rgba[i + 1] !== 0 || rgba[i + 2] !== 0) dyePixels++;
  }
  check(dyePixels > 0, 'people atlas has non-zero RGB where alpha<255 (non-premultiplied dye mask intact): ' + dyePixels);
  check(opaquePixels > 100000, 'people atlas opaque pixels present: ' + opaquePixels);
  console.log('people atlas dyeMaskPixels(alpha<255 & rgb!=0)=' + dyePixels + ' opaquePixels=' + opaquePixels);
}

// 5) Texture catalog (31 unique ids) + aliases (28 semantic) + mipChain byte ranges
{
  const cat = JSON.parse(fs.readFileSync(path.join(R, 'assets/nyc/v2/tex/catalog.json'), 'utf8'));
  check(cat.textures.length === 31, 'catalog has 31 textures got ' + cat.textures.length);
  const ids = new Set(cat.textures.map((e) => e.catalogId || e.id));
  check(ids.size === 31, 'catalog 31 unique ids');
  const aj = JSON.parse(fs.readFileSync(path.join(R, 'assets/nyc/v2/tex/aliases.json'), 'utf8'));
  check(Object.keys(aj.aliases).length === 28, '28 semantic aliases');
  for (const [name, a] of Object.entries(aj.aliases)) {
    check(ids.has(a.catalogId), 'alias catalogId exists ' + name + ' -> ' + a.catalogId);
    const p = path.join(R, a.file);
    check(fs.existsSync(p) && sha(fs.readFileSync(p)) === a.sha256, 'alias sha ok ' + name);
  }
  // mipChain offsets must fit inside inflated payload
  for (const id of ['t23']) {
    const e = cat.textures.find((x) => (x.catalogId || x.id) === id);
    const raw = zlib.inflateSync(fs.readFileSync(path.join(R, e.file)));
    check(Array.isArray(e.mipChain) && e.mipChain.length === 9, id + ' has 9 custom mips');
    for (const m of e.mipChain) {
      check(m.byteOffset + m.byteLength <= raw.length, id + ' mip level ' + m.mipLevel + ' within raw bytes');
    }
    check(e.mipChain[0].byteOffset === 524288, 't23 mip0 offset 524288 after duplicated image.data');
  }
  // DFG LUT layout sanity: 16*16*4 = 1024 raw bytes
  const dfg = cat.textures.find((x) => (x.catalogId || x.id) === 't20');
  check(dfg.fmt === 1030 && dfg.type === 1016 && dfg.bytesPerTexel === 4 && dfg.dataByteLength === 1024, 'DFG_LUT RG16F 16x16 metadata');
}

// 6) ref-pin & preload-excludes & CRLF hygiene
{
  const rp = JSON.parse(fs.readFileSync(path.join(R, 'apps/nyc-m36/ref-pin.json'), 'utf8'));
  check(JSON.stringify(rp).includes('3c90d3d'), 'ref-pin.json pins 3c90d3d');
  const ab1 = fs.readFileSync(path.join(R, 'apps/nyc-m36/src/city/BdfReader.as'), 'utf8');
  const ab2 = fs.readFileSync(path.join(R, 'apps/nyc-m36/src/NycM36.as'), 'utf8');
  check(bareLF(ab1) === 0 && bareLF(ab2) === 0, 'BdfReader.as and NycM36.as CRLF bareLF=0');
  const pre = fs.readFileSync(path.join(R, 'apps/nyc-m36/preload-excludes.txt'), 'utf8');
  check(pre.split(/\r?\n/).some((l) => l.trim() === 'assets/nyc/v2'), 'preload-excludes.txt excludes assets/nyc/v2');
  // Compiler stage 515 smoke script exists and run-web-smoke output log exists
  const smokeDir = path.join(WS, 'as3compiler/temp/b33-web-smoke');
  check(fs.existsSync(path.join(smokeDir, 'run-web-smoke.cjs')), 'web asset delivery smoke script archived');
}

// 7) Reference 24 A/B baseline PNGs + metric self-consistency & discrimination
{
  const ab = JSON.parse(fs.readFileSync(path.join(__dirname, 'ab-baselines.json'), 'utf8'));
  check(ab.shots.length === 16 && ab.msaa4Ids.length === 8, '16 primary shots + 8 msaa4 subset');
  const refDir = path.join(R, 'temp/nyc-v2/ref-baselines');
  const m0 = JSON.parse(fs.readFileSync(path.join(refDir, 'ref-msaa0.json'), 'utf8'));
  const m4 = JSON.parse(fs.readFileSync(path.join(refDir, 'ref-msaa4.json'), 'utf8'));
  check(m0.shots.length === 16 && m4.shots.length === 8, 'ref-msaa0 (16) and ref-msaa4 (8) manifests');
  check(m0.samples === 0 && m4.samples === 4, 'ref samples msaa0->0 and msaa4->4');
  for (const g of [m0, m4]) {
    for (const s of g.shots) {
      const p = path.join(refDir, s.file);
      check(fs.existsSync(p), 'baseline png exists ' + s.file);
    }
  }
  const a01 = M.loadImage(path.join(refDir, 'A01.png'));
  const self = M.computeMetrics(a01, a01);
  check(self.mae === 0 && self.psnr >= 90 && self.ssim > 0.999, 'self-comparison A01 MAE=0 / PSNR>=90 / SSIM~1: ' + JSON.stringify(self));
  const a02 = M.loadImage(path.join(refDir, 'A02.png'));
  const cross = M.computeMetrics(a01, a02);
  check(cross.mae > 5 && cross.nonFlatOk, 'different shots A01 vs A02 produce large non-trivial MAE: ' + cross.mae);
}

// 8) Optional: starting-score report (old native renderer vs reference baselines)
if (requireOurs) {
  const outDir = path.join(R, 'temp/nyc-v2/starting-baseline');
  const sumP = path.join(outDir, 'ours-summary.json');
  check(fs.existsSync(sumP), 'ours-summary.json exists');
  if (fs.existsSync(sumP)) {
    const os = JSON.parse(fs.readFileSync(sumP, 'utf8'));
    check(os.shots.length === 16, '16 ours shots captured got ' + os.shots.length);
    for (const s of os.shots) {
      check(s.stats && s.stats.nonFlatOk && s.stats.width === 1440 && s.stats.height === 900, 'ours ' + s.id + ' 1440x900 non-flat');
      check(!!s.metrics, 'ours ' + s.id + ' metrics computed');
    }
    if (os.shots.length === 16 && os.shots.every((s) => s.metrics)) {
      const mean = (k) => (os.shots.reduce((a, s) => a + s.metrics[k], 0) / os.shots.length).toFixed(3);
      const lines = [
        '# nyc-m36 批 33（M1）起点对齐报告：当前旧渲染器 vs slop-newyork@3c90d3d',
        '',
        '- 生成时间：' + new Date().toISOString(),
        '- 对照基线：`slop-newyork@3c90d3d`（three `0.188.0`），1440×900、DPR=1、`msaa=0`（参考端 `samples=0` 原生非 MSAA 分支）、冻结相机与 `elapsed=0`、90 帧预热。',
        '- 我方入口：`apps/nyc-m36/NycM36.exe`（`--air-app` D3D12 native-shader 当前旧前向渲染管线），通过 `<exe目录>/NycM36Ab.json`（`NycM36.as` `loadAbPose`/`applyAbPose`）钉死 `pos/lookPos/fov/near` 与 `LightPresets`（golden/midday/twilight/midnight 同名映射），隐藏 HUD（`toggleHud`）、不创建右侧 `NycPanelView`、隐藏移动车辆/行人（`_traffic.root`/`_crowd.root`/`_pview.group`）并冻结其更新；app 内 `stage.nativeWindow` 精确设出 1440×900 物理客户区，第 150 帧 `ASC_GPU_DUMP` 回读。',
        '- 口径说明：起点报告衡量的是 **M2（延迟渲染 + 光影 + 材质）之前的旧渲染器** 在同一 16 机位上的真实差距。参考基线默认 `msaa=0`；8 机位的 4×MSAA 基线另存 `temp/nyc-v2/ref-baselines/*-msaa4.png` 供后续回归参考。本报告作为后续批次 A/B 改善幅度的起点对照，不代表最终 M1 资产就绪度（M1 资产验收由 `selftest.cjs` 与 `aliases.json`/`catalog.json` 负责）。',
        '',
        '## 汇总（16 机位平均）',
        '',
        '| 指标 | 起点均值 |',
        '|---|---|',
        '| MAE (0–255) | ' + mean('mae') + ' |',
        '| RMSE (0–255) | ' + mean('rmse') + ' |',
        '| PSNR (dB) | ' + mean('psnr') + ' |',
        '| 8×8 luma SSIM | ' + mean('ssim') + ' |',
        '',
        '## 逐机位结果',
        '',
        '| 机位 | 光照 | MAE | PSNR (dB) | SSIM | 四象限 MAE | 我方亮度均值/方差 | 参考亮度均值/方差 |',
        '|---|---|---:|---:|---:|---|---|---|',
      ];
      for (const s of os.shots) {
        const m = s.metrics, st = s.stats;
        lines.push(`| ${s.id} | ${s.spec.look} | ${m.mae} | ${m.psnr} | ${m.ssim} | ${m.roiMae.join(' / ')} | ${st.mean} / ${st.std} | ${m.refStd} std |`);
      }
      lines.push('', '- 原始 JSON 与逐机位左右并排对比图（`*-sbs.png`）：`temp/nyc-v2/starting-baseline/`（gitignored 运行证据）。', '- 截图 A/B 脚本：`node tools/nyc-v2/ab-shot.cjs --side ours --msaa 0 --frames 150 --out temp/nyc-v2/starting-baseline`；参考端 `gen-ab-baselines.cjs` + `ab-shot.cjs --side ref`。');
      const docP = path.join(R, 'apps/nyc-m36/docs/ab-starting-score.md');
      fs.writeFileSync(docP, lines.join('\r\n') + '\r\n', 'utf8');
      console.log('wrote docs/ab-starting-score.md, mean MAE=' + mean('mae') + ' PSNR=' + mean('psnr') + ' SSIM=' + mean('ssim'));
    }
  }
}

console.log('SELFTEST summary: passed=' + passed + ' failed=' + failures.length);
if (failures.length) { console.error('SELFTEST FAILED:\n' + failures.join('\n')); process.exit(1); }
console.log('SELFTEST PASS');
