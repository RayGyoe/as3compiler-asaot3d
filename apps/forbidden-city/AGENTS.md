# AGENTS.md — forbidden-city（紫禁城 · 冬至）规则与进度

> 这是 `asaot3d/apps/` 下的一个**独立 Blender + Python 影片 demo**（不是 as-aot 的 AS3 构建产物，
> 不参与 `apps/<demo>/build.sh` 与 web gallery）。目标：用纯代码（Python）在 Blender 里重建乾隆晚期
> 冬至雪后的紫禁城，并渲染一部 3 分钟影片。

## 硬规则（来自任务书，不得违反）

1. **全部代码生成**：模型、材质、灯光一律由 Python 脚本生成；**不使用 AI 图片**，**不下载现成模型**。
2. **画面中无人物、无脚印**。
3. **真实尺寸 + 可追溯**：每个构件尺寸写进 `docs/dimensions.md`，带出处；查不到的**单独标明「推定」**。
4. **实例化**：相同构件（栏杆望柱、斗栱、椽、瓦、窗棂、地面砖……）用共享网格 + 共享材质
   （collection instance / linked duplicate / geometry nodes），不重复造 mesh。
5. **镜头纪律**：每个镜头只拍一个主体、只做一个动作；**35mm 为主**；安静处放长、高潮时加快剪切；
   **重鼓落在换画面那一帧**。
6. **两阶段渲染**：
   - Workbench 预览：`960×540`、`24 FPS`、带音乐、完整 3 分钟；确认镜头后才做 1080P 样张。
   - 正式渲染：**Cycles + GPU**，`1920×1080`、`24 FPS`、自适应采样（最小 16 / 最大 32）、
     噪波阈值 `0.02`、最大反弹 `10`、降噪开、运动模糊开、`AgX` 色彩管理；
     **每帧独立保存**、**支持断点续渲**、**同一时间只运行一个渲染任务**。
7. **每阶段都要实际渲染并检查**穿模、闪烁、缺帧。
8. **审查机制**：安排子 agent 分别审查 **建筑 / 材质 / 光影 / 镜头** 四项，优先修改最差的一项。
9. **正式渲染前抽帧测试**，估算所需时间，**等用户确认后再开正式渲染**。
10. 当前阶段 → 下一阶段的门禁见下表「进度」；不跳过「提交大纲」「确认镜头」「确认正式渲染」三道门。

## 本机环境（已实测，2026-12-27）

| 项 | 值 |
|---|---|
| Blender | **5.2.3 LTS**（`D:\Program Files\blender-5.2.3-windows-x64\blender.exe`，不在 PATH，脚本用全路径） |
| Python | 3.10.11（Microsoft Store 版，`python` 在 PATH） |
| FFmpeg | 在 PATH（`D:\ffmpeg\bin\ffmpeg.exe`） |
| GPU | **NVIDIA GeForce RTX 4090 D**（Cycles 支持 CUDA + OPTIX，设备列表已确认） |
| CPU / RAM | Intel Core i9-14900K（24C/32T） / 63.8 GB |
| 磁盘 | C: 148 GB 空闲（够放 4320 帧 1080p PNG + 中间产物） |

**精度档位（据上表）**：几何按实测尺寸 1:1 建模，材质程序化（Noise / Voronoi / 砖缝），
同类构件实例化共享；正式渲染直接上 1080p Cycles GPU，不做 720p 过渡。

## 目录与命令

```
apps/forbidden-city/
├── AGENTS.md          ← 本文件（规则 + 进度）
├── README.md          ← 使用说明
├── OUTLINE.md         ← 大纲（本轮交付，待确认）
├── docs/dimensions.md ← 尺寸 / 史料 / 出处 / 推定标注
├── scripts/smoke.py   ← 阶段 0 冒烟：小场景跑通 Workbench + Cycles GPU
├── scripts/render_smoke.py ← 之后：渲染辅助（本阶段暂未建）
├── scenes/            ← 生成的 .blend（不入库）
└── renders/           ← 渲染输出（不入库）
```

```bash
# 冒烟（阶段 0）
"/d/Program Files/blender-5.2.3-windows-x64/blender.exe" --background \
  --python apps/forbidden-city/scripts/smoke.py
# 后续所有渲染脚本同理，用全路径 blender --background --python <script> [-- args]
```

## 进度

| 阶段 | 内容 | 状态 |
|---|---|---|
| P0 | 检查电脑（Blender/Python/FFmpeg）+ 小场景跑通 Workbench / Cycles GPU / FFmpeg | ✅ 2026-12-27（冒烟见 `renders/smoke_*.png`） |
| P1 | 提交大纲（OUTLINE.md + dimensions.md） | ✅ 2026-12-27 |
| P2 | 太和殿样张（外观 + 室内宝座/金柱/藻井） | ✅ 2026-12-27，3 张 1080P：`renders/taihedian_{ext,int,caisson}_1080.png`（`scripts/taihedian.py`） |
| P3 | 整座城建模（午门/金水桥/太和门/三大殿/后三宫/御花园/西六宫/角楼/护城河） | ⏳ 未开始 |
| P4 | Workbench 预览 960×540@24 + 音乐 + 镜头确认 | ⏳ 未开始 |
| P5 | 1080P 样张 | ⏳ 未开始 |
| P6 | 抽帧估时 → **等用户确认** → Cycles GPU 正式渲染（断点续渲） | ⏳ 未开始 |
| P7 | 子 agent 四维审查（建筑/材质/光影/镜头）与修复循环 | ⏳ 每阶段执行（P2 自查见下） |
| P8 | FFmpeg 合成成片 + 交付 | ⏳ 未开始 |

### P2 自查发现的问题（下一轮优先修）

- 斗拱仍是简化块体（无昂/翘/踩的层次），且只沿柱网一圈。
- 屋顶无翼角起翘、无瓦当滴水，檐口只是一条矩形带。
- 正吻是方块拼出的近似，近景会像玩具；走兽也是方块。
- 梁枋/天花为纯色与棋盘格，无和玺彩画纹样；彩画与金箔无纹理细部。
- 室内宝座/屏风为盒体近似，缺浮雕龙纹与宝座前陈设（宝象/甪端/仙鹤/香亭）。
- 台基缺须弥座束腰、螭首；三台只做了太和殿矩形段（工字形整组留给 P3）。
- 未见薄雾（P3 加）。
- 金柱为直圆柱，未做沥粉贴金云龙浮雕。

## 变更记录

- 2026-12-27：建立目录；环境实测（Blender 5.2.3 / Python 3.10.11 / FFmpeg / RTX 4090 D）；
  冒烟脚本 `scripts/smoke.py` 跑通 Workbench + Cycles GPU；提交 `OUTLINE.md` 与 `docs/dimensions.md`。
- 2026-12-27：P2 `scripts/taihedian.py` 生成太和殿（三台 8.13 m、11×5 间柱网 72 柱、重檐庑殿顶、
  正吻 3.4 m、走兽 10×4、6 根贴金蟠龙金柱、宝座、宝屏、藻井与轩辕镜），出 3 张 1080P 样张；
  修了一轮几何毛病：斗拱穿出檐口、室内漏天、金柱与柱网重叠、天花格栅跨藻井洞、台阶与御路浮空。
