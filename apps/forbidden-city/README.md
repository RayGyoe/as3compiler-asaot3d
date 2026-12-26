# forbidden-city · 《紫禁城 · 冬至》

一个**独立于 as-aot 构建**的 Blender + Python 影片 demo：清乾隆晚期、冬至上午、雪后初晴的紫禁城，
3 分钟影片（4320 帧 @ 24 fps）。模型 / 材质 / 灯光**全部由 Python 代码生成**（不用 AI 图片、不下载
现成模型），按真实尺寸建模并记录出处（含「推定」标注）。

- 规则与进度：[`AGENTS.md`](AGENTS.md)
- 大纲与镜头表：[`OUTLINE.md`](OUTLINE.md)
- 尺寸 / 史料 / 出处：[`docs/dimensions.md`](docs/dimensions.md)

## 当前状态（2026-12-27）

| 阶段 | 状态 |
|---|---|
| P0 环境实测 + 小场景冒烟 | ✅ Blender 5.2.3 LTS / Python 3.10.11 / FFmpeg / RTX 4090 D（OPTIX）；冒烟 `renders/smoke_*.png`、`renders/smoke_preview.mp4` |
| P1 提交大纲 | ✅ `OUTLINE.md` + `docs/dimensions.md` |
| P2 太和殿样张 | ✅ `scripts/taihedian.py` → `renders/taihedian_{ext,int,caisson}_1080.png`（1920×1080） |
| P3+ | ⏳ 见 `AGENTS.md` 进度表 |

## 跑冒烟

```bash
"/d/Program Files/blender-5.2.3-windows-x64/blender.exe" --background \
  --python asaot3d/apps/forbidden-city/scripts/smoke.py
```

生成：

| 文件 | 说明 |
|---|---|
| `renders/smoke_workbench.png` | Workbench 960×540 |
| `renders/smoke_cycles.png` | Cycles GPU 960×540（自适应 16/32、阈值 0.02、反弹 10、降噪、运动模糊、AgX） |
| `renders/smoke_preview.mp4` | FFmpeg 由静帧合成的 2 s 预览（证明编码链路） |
| `scenes/smoke.blend` | 冒烟场景（不入库） |

`renders/`、`scenes/` 是产物目录，不入库（见同目录 `.gitignore`）。

## 跑太和殿样张（P2）

```bash
"/d/Program Files/blender-5.2.3-windows-x64/blender.exe" --background \
  --python asaot3d/apps/forbidden-city/scripts/taihedian.py
```

生成（每张 1080p，GPU 约 3.5 s/张）：

| 文件 | 说明 |
|---|---|
| `renders/taihedian_ext_1080.png` | 外观：三台 + 重檐庑殿顶雪屋顶 + 11 间格扇 |
| `renders/taihedian_int_1080.png` | 室内：殿内看宝座与 6 根贴金蟠龙金柱 |
| `renders/taihedian_caisson_1080.png` | 仰拍藻井：八角藻井 + 蟠龙 + 轩辕镜 |
| `scenes/taihedian.blend` | 样张场景（不入库） |
