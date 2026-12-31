'use strict';
// Generate tools/nyc-v2/ab-baselines.json from computed-poses.json (measured from reference cameraSystem).
const fs = require('fs');
const path = require('path');

const R = path.resolve(__dirname, '..', '..');
const cp = JSON.parse(fs.readFileSync(path.join(R, 'temp/nyc-v2/computed-poses.json'), 'utf8'));
const P = cp.poses;

const defs = [
  ['A01', '第五大道南向街谷（5th & 42nd 望 ESB）', 'preset:fifthAve', 'golden'],
  ['A02', '时代广场十字路（Duffy Sq 望 One Times Sq）', 'preset:timesSquare', 'golden'],
  ['A03', '时代广场夜景', 'preset:timesSquare', 'midnight'],
  ['A04', '时代广场 Blue hour', 'preset:timesSquare', 'twilight'],
  ['A05', '克莱斯勒 + GCT 街角（Park & 42nd）', 'preset:chryslerGCT', 'golden'],
  ['A06', 'ESB 86 层观景台俯瞰', 'preset:observatory', 'midday'],
  ['A07', 'Bryant Park 草坪望 NYPL', 'preset:bryantPark', 'golden'],
  ['A08', '中央公园南端树冠望 Pond', 'preset:centralPark', 'golden'],
  ['A09', '东河上空望 FDR / Queensboro / 天际线', 'preset:waterfront', 'golden'],
  ['A10', '高空无人机鸟瞰 Midtown', 'preset:drone', 'midday'],
  ['A11', '默认开局追尾玩家出租车（empire）', 'land:empire-chase', 'golden'],
  ['A12', 'Times Square 落点追尾广角', 'land:timessq-chase', 'golden'],
  ['A13', 'Manhattanhenge 34 街正对落日', 'land:henge-chase', 'golden'],
  ['A14', 'One World Trade Center 仰望', 'land:owtc-chase', 'midday'],
  ['A15', '直升机驾驶舱视角悬停 (0,120,200)', 'land:heli-pov', 'golden'],
  ['A16', 'twilight 第五大道南向', 'preset:fifthAve', 'twilight'],
];
const extraVariants = [
  ['A12-action', 'Times Square 低机位 action 视角', 'land:timessq-action', 'golden'],
];

const msaa4Ids = ['A01', 'A02', 'A03', 'A05', 'A07', 'A10', 'A11', 'A13'];
const out = {
  refCommit: '3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2',
  resolution: [1440, 900], dpr: 1, frames: 90, elapsed: 0,
  primary: { msaa: 0, hud: 'off', dynamic: false, note: '隐藏移动车辆/行人/直升机模型但保留信号灯/街具与灯光组；samples<=1 参考原生非 MSAA 分支' },
  msaa4Ids,
  shots: defs.map(([id, name, key, look]) => ({
    id, name, sourceKey: key,
    pos: P[key].pos, lookPos: P[key].lookPos, fov: P[key].fov, near: P[key].near,
    look, hud: 'off', dynamic: false,
    entity: P[key].entity || null,
  })),
  extraVariants: extraVariants.map(([id, name, key, look]) => ({
    id, name, sourceKey: key,
    pos: P[key].pos, lookPos: P[key].lookPos, fov: P[key].fov, near: P[key].near,
    look, hud: 'off', dynamic: false, entity: P[key].entity || null,
  })),
};
const file = path.join(__dirname, 'ab-baselines.json');
fs.writeFileSync(file, JSON.stringify(out, null, 2) + '\n', 'utf8');
console.log('wrote ' + file + ' shots=' + out.shots.length + ' variants=' + out.extraVariants.length);
