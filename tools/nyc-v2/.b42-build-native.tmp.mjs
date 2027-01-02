// Build nyc-m36 native AOT executable with the same arguments as tools/build-demo.sh
// (without Git Bash `ln -sfn`, which fails on Windows without symlink privileges).
// cwd for the compiler MUST be the asaot3d repo root (relative manifest paths).
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = "C:/Users/rayle/Desktop/as3compiler-aot/as3compiler/temp/p40/snap-root/src/index.ts";
const DESCR = path.join(REPO, 'apps', 'nyc-m36', 'NycM36-app.xml');

const extraPath = [
  'C:/Program Files/LLVM/bin',
  path.join(WS, 'as3compiler', 'temp', 'ccshim'),
  path.join(process.env.USERPROFILE || '', 'scoop/shims'),
].filter((p) => fs.existsSync(p));

const env = {
  ...process.env,
  PATH: extraPath.join(path.delimiter) + path.delimiter + (process.env.PATH || ''),
  AIRSDK_HOME: process.env.AIRSDK_HOME || 'D:/Adobe/Flex_Sdk/AIRSDK_51.5.1',
};

const args = [
  COMPILER,
  '--air-app', DESCR,
  '--main-class', 'NycM36',
  '--as-class-path', 'seam',
  '--as-class-path', 'kit',
  '--features', 'native-shader',
  '--extra-roots', 'asaot.three.NativeShaderRenderer',
  '--as-class-path', '../asaotui/seam',
  '--as-class-path', '../asaotui/kit',
];

const t0 = Date.now();
console.log('[nyc-native] node ' + args.slice(1).join(' '));
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'inherit' });
const exe = path.join(REPO, 'apps', 'nyc-m36', 'NycM36.exe');
if (r.status !== 0 || !fs.existsSync(exe)) {
  console.error('[nyc-native] FAILED status=' + r.status + ' exeExists=' + fs.existsSync(exe));
  process.exit(r.status || 1);
}
console.log('[nyc-native] ok -> ' + exe + ' in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');
