// Build and run the native-mip-region Stage3D GPU probe (stage 516).
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const WS = path.resolve(REPO, '..');
const COMPILER = path.join(WS, 'as3compiler', 'src', 'index.ts');
const OUT_DIR = path.join(REPO, 'temp', 'native-mip-region');
fs.mkdirSync(OUT_DIR, { recursive: true });
const OUT = path.join(OUT_DIR, 'probe');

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
  path.join(HERE, 'probe.as'),
  '--features', 'native-shader',
  '--manifest', path.join(HERE, 'probe.build.json'),
  '-o', OUT,
  '--run',
];

console.log('[probe] node', args.join(' '));
const r = spawnSync(process.execPath, args, { cwd: REPO, env, stdio: 'inherit', timeout: 300000 });
process.exit(r.status ?? 1);
