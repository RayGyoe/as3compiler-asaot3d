# nyc-m36 ← slop-newyork（three.js 原版）差距分析与复刻路线图 v2

> **当前对照基线（pin 死，不随线上漂移）**：`mrdoob/slop-newyork` @ **`3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2`**
> （2026-12-31，PR #43 `Rework every vehicle in code, inside and out`）。
> 2027-01-01 实测线上 `https://mrdoob.github.io/slop-newyork/` 就是该版本。
> 本地只读工作树：`asaot3d/temp/refnew/slop-3c90d3d`（`git worktree add --detach`，勿在其中改业务源码）。
> 旧基线 `c6426ce`（2026-12-08）距新版有 **206 个提交**，旧差距表与批次 1–31 记录完整移至文末「附录 A」归档，**不再作为对齐目标**。

> **2027-01-01 用户已拍板的三条决策**
> 1. **本轮只出详细对标路线图，批准前不动实现代码。** 本文件与 README 顶部索引为唯一改动。
> 2. **Web 端也必须全画质**：不降 GTAO / SSR 采样数、不额外降低内部分辨率比例。若 WebGL2 掉帧，只能优化引擎与 pass 成本（合批、状态缓存、数学等价 pass 合并、参考原生自带的距离 LOD / early-out、遮挡剔除），**禁止用「降档换帧率」蒙混过关**。
> 3. **目标：与新版几乎 100% 对齐。** 口径为「数据 / 几何 / 贴图 / 常量 / 骨骼数据 / HUD 外观与交互接近 100%，整体观感 ≥ 95%，静态同机位 A/B 达到 §1.4 的量化阈值」。不承诺虚假的「逐像素 100% 相同」，原因与残余差异全部显式列在 §1.3 与 §9，绝不静默降级。

---

## 1. 目标口径、验收度量与「100%」的诚实边界

### 1.1 基线钉死与对照源权威

- 所有模块、常量、几何、材质、色值、按键映射一律以 `temp/refnew/slop-3c90d3d`（`3c90d3d`）文件内容为准；旧代码凭记忆写的常量一律重新核对。
- 线上参考会继续更新，**A/B 基线只打本地 `3c90d3d` 静态服务**（不走外网 mrdoob 页面做回归），保证回归可复现。
- three.js 版本 pin 在参考 importmap 指定的 **`three@0.188.0`**（`index.html` importmap 已核实）。其 PBR BRDF / AgX / SSR / GTAO / Denoise / Bloom / FSR1 / PMREM 源码已下载缓存在 `asaot3d/temp/refnew/three-0.188-src/`（批 33 已把所需子集复制到 `tools/vendor/three-0.188-ref/` 并附 three.js MIT LICENSE 与 LICENSE-slop-newyork，防 `temp/` 被清理后丢底本）。

### 1.2 三档对齐度（Tier A / B / C）

| 等级 | 含义 | 验收方式 | 目标 |
|---|---|---|---|
| **Tier A（精确一致）** | 离线数据记录数与数值、几何顶点/索引模板、烘焙 PNG 贴图像素、字体文件字节、常量表、骨骼 bind 数据与同一帧同一输入算出的骨骼局部变换、固定机位坐标/FOV | 离线脚本对拍（Node 直跑参考函数 vs 我们的数据产物）；AS3 单元/启动断言输出计数与抽样值 | **100% 数值一致**（浮点数组允许 < 1e-5 相对舍入差；烘焙 PNG 要求 RGBA 逐字节相等） |
| **Tier B（同公式同参数）** | BRDF（GGX + dfgLUT + 多次散射）、PCSS 软阴影、GTAO、SSR、高度图建筑反射、`street-light`/`city-light` 体积分量、延迟光照上下文、自动曝光与 `LOOKS`、Bloom、AgX、sRGB、FSR1 | 在本地参考的 **原生 `samples=1` 单采样分支**（`deferred.js` 自带 `if (samples <= 1)` 分支）与我方单采样管线对拍；再切回默认 4×MSAA 比最终效果 | 同机位预热 90 帧后 PSNR ≥ 34 dB、MAE(0–255) ≤ 4.5 |
| **Tier C（近似但视觉难辨）** | 子像素轮廓解析（单采样 vs 参考 4×MSAA 自定义 resolve；或 SSAA 采样格位置差）、GTAO/SSR 噪声相位与历史帧缓冲初值、HLSL vs WGSL 浮点收缩/FMA 与 `fwidth` 导数微差、音频 PCM 离线还原 | 固定机位对默认全画质线上等价参考截图比对 + 分区 ROI 复核 | PSNR ≥ 32 dB、MAE ≤ 5.5、ROI 主观并排「不放大找茬难一眼区分」 |

### 1.3 为什么「字面逐像素 100% 相同」做不到（不隐瞒的 5 个根因）

1. **编译链不同**：参考是 TSL → WGSL → Chrome Dawn/Tint（D3D12），我们是手写 GLSL ES 3.00 → glslang/SPIR-V → SPIRV-Cross → HLSL `d3dcompiler`（Web 端直跑 GLSL）。两边指令重排、FMA 收缩、`pow/exp/sqrt` 精度和四边形导数 `fwidth` 步进都存在驱动/编译器级微差（哪怕 C 侧有 `-ffp-contract=off`，HLSL shader 编译器的 fp contract 是另一条编译参数链，需在引擎批核查 `D3DCOMPILE_FP_CONTRACT_OFF`）。
2. **参考默认 4×MSAA 自定义解析依赖硬件子像素采样位置**：`deferred.js` 硬编码 WebGPU 4×MSAA 位置 `[0.375,0.125], [0.875,0.375], [0.125,0.625], [0.625,0.875]` 做逐样本 `load(coord, sampleIndex)`、平面斜率延展与 `edges` 掩码。D3D12 侧我们的后端 `setRenderTargetSamples` **目前直接返回 0（只支持单采样 RT）**；WebGL2 的 GLSL ES 3.00 **规范没有 `sampler2DMS`**（ES 3.1 才有）。所以我们 P1 采用参考自身也支持的 `samples=1` 分支 + 后处理 AA + FSR1（P2 可选 SSAA），子像素轮廓混合不会与 4×MSAA 逐像素相等。
3. **SSR 读的是「上一帧 lit scene」重投影**（`reprojectedBeauty`）：跳机位瞬间历史缓冲内容取决于过去帧，必须固定步进预热让历史与曝光收敛。就算收敛后，相机/物体移动中的重投影边缘 alpha 衰减对浮点误差敏感，逐帧动态对比不会每帧 bit 级一致。
4. **屏幕空间噪声抖动序列**：SSR `_noiseIndex` 逐帧累加、GTAO 若有 `frameId` 旋转项、`interleavedGradientNoise(screenCoordinate)`，两边起始帧号/坐标取整差 1 像素就会换一张噪声图案。A/B 规程用「预热固定 N 帧 + 复位噪声计数器 + 固定相机像素尺寸」对齐相位，消除人为假差异；自由运行时相位差只表现为细微颗粒感差异，不改变平均画面。
5. **音频与平台 API**：`AudioWorklet` / `PannerNode(HRTF)` / 实时滤波变调在 `flash.media` 模型里不存在（§9 给离线预烘 + 双耳卷积缓解方案，波形不逐样本一致）；`localStorage` 无内建。

### 1.4 量化 A/B 指标与防假绿纪律

- **主指标**：每机位 `ref.png`（本地 `3c90d3d` 固定版）、`ours.png`（native 用 `ASC_GPU_DUMP` 帧缓冲回读，**禁止用可能被遮挡/阴影污染的 Windows 窗口截图**；web 用 CDP `Page.captureScreenshot` 并核 `__ascErrors=[]`）、`diff.png`（放大 4 倍绝对差热力图）、`metrics.json`（MAE、RMSE、PSNR、简化 8×8 块 SSIM、四象限 ROI MAE）。
- **通过线**：
  - Tier B 诊断对拍（对参考 `samples=1` 同分支）：PSNR ≥ 34 dB、MAE ≤ 4.5，且 `gSurface`（albedo）/ `gNormal`（法线）单独缓冲对拍 MAE ≤ 2/255（**先把 G-buffer 写对，再看打光，不在最终图上瞎调颜色凑数**）。
  - Tier C 终态对拍（对参考默认 4×MSAA 全画质）：PSNR ≥ 32 dB、MAE ≤ 5.5；车漆/水洼/橱窗/广告牌 4 个 ROI 单独 MAE ≤ 6.0。
- **防假绿三条铁律**（吸取本仓库历史假绿教训）：
  1. **非平坦门槛**：参考图或本图的亮度方差低于阈值、或 95% 像素等于同一 clear 色、或全黑/全白 → 直接判失败（杜绝「两台都崩成黑屏所以 PSNR ∞」）。
  2. **后端真实断言**：每次 A/B 日志必须打印参考 `renderer.backend.isWebGPUBackend === true`、我方 native D3D12 设备名 / web `UNMASKED_RENDERER_WEBGL` 非 `SwiftShader`（除非专门注明是软件栅格对照实验）。web 测试断言 `__ascErrors.length === 0` 且 G-buffer 编译链接日志零 error。
  3. **单批回归计数**：任何一批替换旧模块后，打印新数据记录计数（如楼数、塔退台数、车模板数、树实例数、行人骨数），与离线 `pack-nyc-v2` 输出对拍，防「夹具漏注册走降级路」。

---

## 2. 基线现状对照与差距全景（`3c90d3d` vs 当前 nyc-m36）

### 2.1 线上实测事实与离线数据解包实测

线上无头 Chrome（1440×900、DPR=1、RTX 4090 D、WebGPU 后端，`canvas.getContext('webgl2')` 返回 null 确认非 WebGL）实测：

- 标题改为 `Slop New York`；启动阶段显示 `Compiling scene shaders... X / 611 batches`（611 个烘焙批次在加载时预热 shader）。
- console 启动日志原文：
  - `[boroughs] 117731 buildings {"signature":57,"upper":8085,"bronx":14126,"queens":12883,"queenseast":4788,"bknorth":11598,"bksouth":20244,"nj":9169,"njheights":34406,"njwest":763,"bayonne":1553,"si":11} built in 179 ms`
  - `[streetDetails] 54863 trees (24495 street trees)`
  - `[init] renderer 2684ms, lighting 38ms, cityGrid 660ms, boroughs 185ms, landmarks 30ms, blocks 1264ms, cityLight 461ms, streetDetails 1047ms, traffic 485ms, roadPaint 95ms, controllers 121ms, culling 737ms, ui 12ms, postFX 139ms, compile 5969ms, warmup 1353ms, firstFrame 0ms, gpu 393ms`
- HUD 帧率读数：默认街景 60 fps、Midday 60、Walk 60、Central Park 60，Times Square Night / Drone 高空 56–60 fps（注意：它已是 `0.75` 渲染比例 + FSR1 放大出来的全画质）。

新版 `.bin` 文件不是 gzip，而是 `js/unpack.js` 的**自适应算术编码 + 混合神经网络预测器**（587 行 JS）。已在 Node 中离线实跑 `unpack` 验证成功（无需在 AS3 运行时移植它）：

| 参考文件 | 文件大小 | 离线 `unpack` 结果（实测耗时） |
|---|---|---|
| `building-geodata.bin` | 306,251 B | 数组 **37,353** 行 `[height, decade, parts]`（627 ms） |
| `tower-geodata.bin` | 91,634 B | 数组 **613** 条 `[x, z, material, slabs, roofs]`（172 ms） |
| `nyc-geodata.bin` | 232,915 B | GEO 对象：`manhattan` 1,374 环、`upperManhattan` 966、`streets` 132、`avenues` 22、`plazas` 2、`roads` 3,246、`blocks` 2,691、`parks` 116、`piers` 69，另有 `frame/islands/boroughs/roadGraph/centralPark/bridges/landmarks/points`（472 ms） |
| `park-geodata.bin` | 132,288 B | `{ survey, points, index }`：USGS 1 m LiDAR 高程栅格（`survey`）+ OSM 矢量要素点/路径（`points`/`index`）（423 ms） |

### 2.2 参考新版模块 → 我方 AS3 模块逐项对照表

下表覆盖 `3c90d3d` 中决定视觉与完整度的模块（完整 99 个文件清单已在 `temp/refnew/slop-3c90d3d/js/` 核对）：

| 域 | 参考模块（行数 / 新版状态） | 关键职责 | 我方现有模块 | 处置（批次） |
|---|---|---|---|---|
| 数据解码 | `unpack.js` (587 新)、`city-data.js` (20 新)、`building-geodata.js` (23)、`tower-geodata.js` (25 新)、`park-geodata.js` (54 新)、`city-config.js` (743) | 神经算术解包；塔退台/屋顶、地理全量解码；传送点/路名/大道表 | `CityData.as` (146 L，只读旧 `island.bin` 中城+岛段) | 新增离线 `tools/pack-nyc-v2.mjs` + AS3 `CityDataV2.as`；旧 `CityData` 过渡后退役（33） |
| 塔楼/地标几何 | `towers.js` (117 新，命名地标立面归属)、`landmarks.js` (676) | 613 条退台板（含 `overhang`、洞口 `holes`）+ 8 种坡/圆/葱头/孟莎屋顶；手工地标 11+ 与 `towers` 分工 | `CityLandmarks.as` (1,159 L)、`CityBuilder.as` 内普通盒楼 | 新增 `CityTowers.as`（多边形棱柱 loft + 耳切三角化）；核对 `towers.js` 命名表避免与手工地标/调查楼壳重画（44） |
| 外区 11.7 万楼与街网 | `boroughs.js` (3,306)、`city-grid.js` (3,187)、`building-footprints.js` (181)、`building-details.js` (158)、`buildings.js` (754)、`batching.js` (103) | 外区 12 区楼群（含 signature/upper/bronx/queens 等 11.7 万栋）、街块切割、底层店铺四边形、屋檐/水塔/设备 | `CityIsland.as` (930 L)、`CityOuter.as` (526 L)、`CityBuilder.as` (3,241 L) 部分 | 离线烘焙分桶实例流 + 材质合并；旧中城窗内固定 3,384 栋近似退役；去重 `island.bin` 旧叠加层（41/44） |
| 立面 TSL 材质 | `tsl-materials.js` (**4,037 行 / 226 KB**)：1–1100 窗/室内/街面店/门/招牌；1053–1770 楼群 hash/地标/屋顶；1770–1970 车漆/叶透光/风；2119–3577 铺装/积水/路面/水面 IFFT/草 | 视差公寓室内、窗帘/房间灯、远景亮窗聚簇、砖石幕墙细节、canyon AO、店面招牌图集、 wet puddle 场、Grass canopy Fresnel 削弱等 | `CityNative.as` (735 L) 位图 tile 材质 + `CityTextures.as` (1,511 L) 256×512 tile | 新建 `NycShaderLib.as`（GLSL 片段库）+ 分样式 G-buffer fragment 重写；旧立面位图 tile 仅保留给超远 impostor（若参考无 impostor 立面则直接退役）（41–43） |
| 橱窗与店面 | `shop-interiors.js` (**779 新**)、`storefront-details.js` (277)、`billboards.js` (366 新)、`billboard-ads.js` (**589 新**) | 橱窗真 3D 内景（货架/冷柜/家具/顶灯）、店外构件、时代广场广告框与灯泡框、canvas 程序化广告画（可乐/M&M's 风格等） | 无真内景；广告牌贴图简易 | 新增 `ShopInteriors.as`（实例化店型部件）；`billboard-ads` 用无头 Chrome 离线跑参考绘制函数导出 PNG，像素 1:1（33/43） |
| 消防梯 | `fire-escapes.js` (**440 行，+26%**) | 新版消防梯几何 | 嵌在 `CityBuilder` 旧段 | 拆为 `FireEscapes.as` 按新版重做并实例化（44） |
| 地面纹理与 PBR | `ground-textures.js` (**255 新**) + `tsl-materials.js` 路面/积水段 + `road-paint.js` (287) | 沥青/混凝土程序 canvas 纹理（albedo/normal/roughness）、积水 Fresnel `F0=0.02`、磨损补丁、标线 | `CityNative` 灰板 + 平面镜反射 + `road-paint` 近似 | 离线 Chrome 烘焙 `ground-textures` PNG；GLSL 重写积水/粗糙度/Bump 微法线；接 SSR/建筑反射/PMREM（43） |
| 渲染管线 | `rendering.js` (147 新)、`deferred.js` (365 新)、`post-processing.js` (169，+50%)、`building-reflections.js` (138 新) | G-buffer 6 MRT、GTAO、SSR 上一帧重投影、高度图建筑反射、延迟光照上下文、forward 叠层、测光自动曝光/LOOKS/Bloom/AgX/FSR1 | 无后期链；`CityNative.FS` 内直接 ACES+sRGB；`CityReflection.as` 平面镜反射 | 新增通用 `seam/asaot/three/DeferredPipeline.as`（引擎层可复用全屏 pass / RT 池 / UboWriter）+ `src/city/NycDeferred.as`；**退役 `CityReflection` 平面镜 pass**（35–40） |
| 光照/阴影/天光 | `lighting.js` (442)、`city-light.js` (327 新)、`street-light.js` (166 新)、`soft-shadows.js` (90 新) | `SunLight` 2 级联（4096×2048 图集，即 2×2048）、PCSS Vogel 软阴影、远景高度图 `shade` 阴影、128×16×128 街谷天光/反弹光体、Times Sq 屏幕光 3D 体、大气天空 + PMREM、高度积分 Mie 雾 | `LightPresets.as` (285)、`SkyRig.as` (503)、`CityShadow.as` (282，单 2048 R32F)、`CityProbe.as` (112) | 重写 `CityShadow`（2 张独立 2048² `depth32f` 纹理 + PCSS + 远景 `shade`）、`SkyRig`（大气天穹 + 2D PMREM）；新增 `StreetLightVolumes.as`（FS 2D 图集替 3D 体/compute）（35/38/39） |
| 剔除与预热 | `scene-culling.js` (466，+37%)、`occlusion-culling.js` (110 新)、`shader-warmup.js` (120 新)、`loading.js` (82 新) | `G_BUFFER/FORWARD/DEFERRED/LIGHTING` 四层位标记、`shadowStandIn` 代理、按组盒 GPU occlusion query、611 批编译预热、加载文案 | 简单距离/视锥过滤；启动即渲 | `NycCulling` 模块按新版层标记与距离 LOD 重写；occlusion query 仅在需要压 draw 时加后端查询接口（纯性能零像素影响）；加载/预热 UI 照抄（37/52） |
| 树 | `trees.js` (1,254)、`tree-impostors.js` (108 新)、`tree-geodata.bin` (93 KB 新格式)、`park-trees.js` (89 新)、`tree-placements.js` (83) | 54,863 树（24,495 行道树）位置、树种 LOD（枝干管/叶簇卡）、impostor 远景、风摆、Barré-Brisebois 叶片透光 | `CityIsland` 树 quad + `CityBuilder` 交叉叶卡（9 卡） | 新增 `CityTreesV2.as`（枝干管 + 叶簇 LOD + 离线叶图集 + 远 impostor + 风摆 + 叶片透光 forward 材质）（45） |
| 行人数据与动画 | `people-data.js` (55 新)、`people.bin.gz` (3.67 MB)、`people.webp` (1.65 MB)、`pedestrians.js` (2,104)、`gait.js` (160 新)、`pedestrian-system.js` (1,300)、`pedestrian-routes.js` (358)、`pedestrian-steering.js` (88 新)、`ragdoll.js` (974)、`building-collision.js` (215 same) | Microsoft Rocketbox 蒙皮人物多 LOD（Int16 位置 / Int8 法线 / Uint16 UV / Uint8 skin / Int16 clip 关键帧）+ WebP 染色掩码贴图；IK 步态/clip 混合/避让/过街/17+ 骨 ragdoll/建筑碰撞 | `PedRender.as` (241)、`PedRig.as` (2,878，15 骨盒体)、`Crowd.as` (2,087)、`Ragdoll.as` (1,135)、`PedNav/PedRoutes/PedMover` | 离线转 `people-v2.bin`（保留附 MIT `people-LICENSE.txt`）；新增 `PeopleMesh.as` + `PedAnimator.as` + `PedSkinRenderer.as`（GPU LBS UBO 起步，`uploadTextureRegion` 骨骼纹理实例化收口）；旧盒体人渲染退役；行为层与 `Crowd/Ragdoll` 按新版重 diff（46） |
| 车辆几何与材质 | `modelling.js` (571 新)、`car-body.js` (383 新)、`car-models.js` (148 新)、`car-parts.js` (472 新)、`car-specs.js` (421 新)、`car-decals.js` (72 新)、`cars.js` (319，-88%，只留车队逻辑) | 纯代码横截面 loft 圆润车身、轮拱、玻璃曲面、后视镜/灯组/格栅/轮辐/车牌 `7Y48`/出租顶灯/门贴；clearcoat 车漆；多车型模板 | `VehShape.as` (90)、`TrafficRender.as` (550)、`PlayerRender.as` (916) 盒+梯形拼装 | 新增 `Modelling.as`（loft/lathe/倒角/平滑法线组）+ `CarModels.as`（离线或一次构建共享几何模板）+ `CarRender.as`（实例化 + clearcoat PBR）；旧 `TrafficRender/PlayerRender` 车体盒替换（47） |
| 交通/物理/公交/单车 | `traffic.js` (2,607)、`vehicle-physics.js` (163 same)、`vehicle-lights.js` (79 same)、`bus.js` (246，-69%)、`bicycle.js` (165 新) | IDM/红绿灯/转向/高速车流、车灯 SpotLight/PointLight 投射、碰撞火花、SAT 接触、公交 7 行 LED 牌、单车车架与辐条轮 | `Traffic.as` (2,353，旧版 port)、`Colliders.as` (429) | 重 diff `Traffic.as` 接入新灯池 UBO、SAT 接触、漂移/碰撞粒子、公交/单车新几何（47/48） |
| 直升机 | `helicopter.js` (**1,094 行，+136%**) | 新版机身与内饰、主/尾旋翼扫掠模糊盘与 motion uniform、旋翼下洗气流、飞行物理、探照灯 | `PlayerRender` 盒体直升机 | 新增 `HelicopterModel.as` + 重写玩家直升机控制/材质（48） |
| 控制器与相机 | `controllers.js` (1,676，+26%)、`cameras.js` (410)、`gamepad-controls.js` (179)、`touch-controls.js` (178) | Walk/Run/Shift Sprint/C Walk/Space Jump、手刹漂移、鸣笛、4 模式切换、3 视角 + 8 场景相机、`SPEED_FOV`、遮挡拉近 `closeness`、触屏手刹按钮 | `Controllers.as` (880)、`Cameras.as` (570) | 重写四模式状态机细节与 `CAMERA_PRESETS` 11 项；web 键盘已通（阶段 512）；触屏手刹用单点鼠标/pointer 兼容触发；Gamepad 与多点捏合进 §9（50） |
| HUD / 菜单 / 罗盘 / 地图 | `interface.js` (448 新，取代旧 ui)、`compass.js` (154 新)、`nyc-map.js` (1,035)、`walk-map.js` (262 新)、`city-config.js` (`getLocationLabel` / `TELEPORT_LOCATIONS`) | 极简 HUD（罗盘+地标菱形与 ft/mi 距离、左下路口名、底部按键胶囊、右下大号 mph、左上 fps、右上 ☰）、`Esc` 多 tab 抽屉菜单、`Barlow Semi Condensed` 字体、新地图与步行图 | `NycHud.as` (2,215)、`NycPanelState/View.as`、`NycMap.as` (1,719)、`NycPlaces.as` (339) | 默认 HUD 全面替换为 `NycMinimalHud.as` + `NycCompass.as` + `NycMenuDrawer.as`（旧侧栏移为 Options 调试开关，默认关闭）；地图接入新 GEO 图层；内嵌 Barlow 字体（49） |
| 音频 | `audio-system.js` (772)、`audio-vehicles.js` (640 新)、`audio-events.js` (675)、`audio-sources.js` (311)、`audio-synthesis.js` (534)、`audio-footsteps.js` (109 新)、`audio-acoustics.js` (106)、`audio-worker.js` (26 新) | AudioWorklet 实时合成、发动机 rpm/load、滑胎、旋翼、脚步地面材质、HRTF/声学遮挡 | `AudioSynth.as` (1,463)、`CityAudio.as` (1,010)（27 批 PCM 预烤 + 固定池） | 用参考合成器离线 Node 渲染高密样本网格 + 运行时双通道交叉淡化过渡；HRTF 用离线预卷积双耳样本逼近（51） |

---

## 3. 参考新版渲染管线逐 Pass 规格（已核对源码与 three@0.188.0 节点源）

### 3.1 全流程与分辨率换算（DPR 含义必须算对）

参考 `rendering.js` 关键事实（已读全文核实）：

- `pixelRatio = min(window.devicePixelRatio || 1, 2)`，`renderScale = min(0.75, 1/ratio)`。
- `RENDER_SCALE` 与 GTAO / SSR / Bloom 的 `resolutionScale` 乘的是 **drawing buffer 物理像素尺寸**：
  - 证据：`rendering.js` 写 `aoPass.resolutionScale = 0.375 / ratio`、`ssrPass.resolutionScale = 0.75 / ratio`、`colorGrade.bloomPass.setResolutionScale(0.35 / ratio)`，源码注释明确说「GTAO/SSR 的效果在每 CSS 像素上的效果宽度按 CSS 像素定义，所以物理像素比例要除 ratio」。
  - 因此在 **DPR = 1**（我们的 native 1440×900 窗口和当前 web 测试）时：场景内部分辨率 `0.75` 物理 = `0.75` CSS，GTAO `0.375` 物理，SSR `0.75` 物理，Bloom `0.35` 物理，最后 FSR1 放大回 `1.0` 物理输出。
  - **这就是参考的「全画质」参数，不是我们额外降档。** 实现统一以物理像素计算尺寸：`W_scene = round(W_backbuffer * RENDER_SCALE)`（DPR=1 时即 `0.75*W`），各效果 pass 按上面物理比例写，不要再乘一次 DPR。
- 参考 `main.js` 使用 `new THREE.WebGPURenderer({ antialias: !isFirefox, powerPreference: 'high-performance', reversedDepthBuffer: true })` → **4×MSAA + 32 位 reversed depth**。
  - `deferred.js` **原生支持 `samples <= 1`**：`const edges = samples > 1 ? ... : null`；`separated` 里 `if (samples <= 1) { data.element(3).assign(vec4(depthAt(coord), 1, 0, 0)); return data; }`；`litScene` 中 `if (samples > 1)` 才做边缘邻域加权。
  - **P1 方案采用参考自身的 `samples = 1` 分支**，G-buffer 单采样渲染在 `RENDER_SCALE`（0.75），与 `scenePass` 共享同一尺寸 `depth32f` 深度纹理。后 AA（FXAA/SMAA 或仅靠 FSR1 EASU）+ 参考原版 FSR1 保证放大边缘。P2 可选 SSAA 升级判据见 §3.4，绝不影响全画质采样参数。

```text
[影子] 2 级联各 2048×2048 depth32f（PCSS 采样；楼体 shadowStandIn 代理）
[地图] 4 m 高度图纹理 heights + 增量远景阴影高度 shade（FS 写 R32F/RGBA16F）
[体光] street-light 128×16×128 天光/反弹体 → 2D 图集 2048×128 RGBA16F（FS 按 SLABS=32 分块更新）
       city-light 屏幕光 3D 体 → 2D 图集 RGBA16F（FS 按 SCREEN_LIGHT_PARTS=4 轮询更新）
[G-buffer] MRT ×6 + depth32f（尺寸 Ws×Hs = RENDER_SCALE × 物理画布），只画不透明 deferred 材质（surface.a=0）
   ├─ gOut (rgbaHalfFloat)     = (emissive.rgb, diffuseColor.a)
   ├─ gNormal (rg16f, NEAREST) = octNormal.xy
   ├─ gVelocity (rgbaHalfFloat)= (velUV.x, velUV.y, velocityViewZ, materialAO)
   ├─ gSurface (RGBA8, NEAREST)= (sqrt(diffuseColor.rgb), isForward=0)
   ├─ gGloss (RGBA8, NEAREST)  = (1 - roughness, metalness>0 ? max(metalness,1/255) : 0)   // 8bit 量化与参考一致
   └─ gNormalSq (R8, NEAREST)  = dot(octNormal, octNormal) / 2      // 单采样分支不读此值，但为 MRT 完整性与对齐保留
[效果] GTAO（物理分辨率 0.375，radius=2.0，samples=16，DIRECTIONS=3）→ 空间 DenoiseNode（fast 非时域 2 pass，step=1,3）
[反射] ReprojectedBeauty（上一帧 scenePass 输出按 velUV 重投影，屏幕边缘 0.1 smoothstep 衰减）
       → SSR（物理分辨率 0.75，quality=0.25→16 粗步，binaryRefine=true，maxDistance=42，thickness=0.85，blurQuality=1 模糊 mip 链）
       → BuildingReflections（0.75，SSR 与 PMREM/天空之间用城市高度图 24 步 raymarch 补建筑反射，写 reflections RT）
[延迟光] DeferredLighting 全屏三角形（物理分辨率 0.75，depthTest=false，采样上列 G-buffer + 阴影 + GTAO + 体光 + 灯 UBO + PMREM）
         上下文：AO = gtao * streetLight.visibility；
                 IndirectDiffuse = streetLight.bounce * gtao（+ 屏幕光体/ambient hemisphere 分量按参考 LightingContext）；
                 IndirectSpecular = sceneReflections（已做多反弹镜面遮蔽修正）
         输出 lit RGB（alpha=1 标记已照亮像素）
[Forward] scenePass：同尺寸 Ws×Hs、共享 G-buffer 的 depth32f（不清深度）：
         1) DeferredBackground 全屏 pass：直接拷贝 lighting 输出（本 P1 单采样下 litScene 与 lighting 数学等价，省掉中间 litScene 拷贝 RT）
         2) 画 forward 对象：带 PBR 湿路面/积水（如参考留 forward）或自定义光照树叶、玻璃/透明件、unlit 自发光件、天空天穹
            （forward 材质写深度或按参考 depthWrite 规则，不透明 forward 物如沥青写深度，透明玻璃不写深度）
         输出 scenePassColor（RGBA16F）
[后期] PostProcessing（物理分辨率 0.75）：
         1) meter：1×1 ping-pong RT 存 adapted 曝光倍率（32×18 采样 log 均值，无 compute）
         2) bloom：bloomInput = exposed * min(1, 8/peak) → bright pass（阈值 threshold、smoothWidth=0.30）+ 5 级可分离高斯 H/V（bloomFactors=[1,.8,.6,.4,.2]，resolutionScale=0.35 物理）→ bloom 合成纹理
         3) colorGrade：exposed*adapted*balance + bloom → 阴影/高光分离 → contrast → vibrance → vignette → AgX → RICHNESS=1.4 饱和 → sRGB
[放大] FSR1：EASU（12 tap）→ HalfFloat RT → RCAS（5 tap 抗过冲）→ 画进 Stage3D back buffer（_native.setBackBuffer()）
[合成] Context3D.present() → 引擎既有 Skia GPU 纹理把 Stage3D 结果与 2D HUD（TextField/View）无回读合成上屏
```

> **重要架构锚点（不可破坏）**：最后 FSR1 必须渲染到 **`_native.setBackBuffer()` 的 Stage3D back buffer**，而不是绕过 Stage3D 直写窗口 swapchain。后端 `stage3d_d3d.cc` 的呈现链是 `Context3D` 离屏渲染 → `s3d_get_render_target` → `as_skia_gpu_draw_texture` → Skia 叠加 2D 显示列表。走回这条链，现有的 `TextField` / asaotui HUD 和 web canvas 呈现就能原样工作，不需要重写 2D UI 渲染。

### 3.2 MRT 六通道与我方格式精确映射

参考 `deferred.js` `createGBufferMRT()` 原文已核对，字段对应关系如下（我方 `setRenderTargets` 数组顺序必须与 fragment shader `layout(location = 0..5) out vec4` 严格一一对应）：

| index / 名称 | 参考写入表达式 | 参考格式与采样 | 我方 `Context3DNative` 格式字符串（fid） | 我方采样要求与备注 |
|---|---|---|---|---|
| 0 `gOut` | `forMaterial(vec4(emissive, diffuseColor.a), forwardVal)` | HalfFloat（默认）, linear | `'rgbaHalfFloat'`（fid 4，RGBA16F） | `emissive` 可 > 1（HDR 自发光，供 Bloom 阈值）；filter 用 NEAREST 防跨物插值（全屏光照用 `texelFetch` 更稳） |
| 1 `gNormal` | `packNormalToOctahedral(normalView)` | RGFormat HalfFloat, **Nearest**（注释：八面体法线跨折痕不能滤） | `'rg16f'`（fid 6，RG16F） | 用 `setSamplerStateAtStage(1, unit, 'clamp', 'nearest', 'nearest')` 或全部 `texelFetch`；视角空间法线 |
| 2 `gVelocity` | `vec4(velocity, velocityViewZ, forMaterial(ao, 1))` | HalfFloat, linear | `'rgbaHalfFloat'`（fid 4，RGBA16F） | **`.a` 是材质 AO，`.b` 是 `velocityViewZ`**（不是 ao 也不在 g）。`viewZ` 上百米必须 16F 不能 8 bit。本帧 UV 速度用 `uPrevViewProj` 与当前 clip 求差（树 sway 等自身运动小，参考 `tsl-materials` 行 1819 注释也说可忽略，移动车另加 prev-pos 属性精算） |
| 3 `gSurface` | `forMaterial(vec4(sqrt(diffuseColor.rgb), 0), vec4(0,0,0,1))` | `UnsignedByteType`, RGBA（代码里把 type 改 UnsignedByte） | `'bgra'`（fid 0，`s3d_fmt_web` 对应 `GL_RGBA8`；D3D12 `B8G8R8A8_UNORM` SRV 采样自动还原 RGBA 通道序） | **存 `sqrt(albedo)`，延迟光照里 `pow2()` 还原线性 albedo**（与参考 `colorNode = covered(albedo.rgb).clamp().pow2()` 逐字对应）；`.a` 对 deferred 写 0，对 forward 写 1 |
| 4 `gGloss` | `vec2(roughness.oneMinus(), metalness>0 ? max(metalness,1/255):0)` | `UnsignedByteType`, RGFormat | `'bgra'`（RGBA8；本端无 RG8，RGBA8 多出的 `.ba` 忽略，**保持 8 bit 量化与参考逐位一致**） | **`.r` 存的是 `1 - roughness`**（延迟材质里 `roughness = 1.0 - gloss.r`）；`.g` 金属度最小值夹 `1/255` 规则照抄 |
| 5 `gNormalSq` | `vec4(dot(encodedNormal, encodedNormal).div(2))` | `UnsignedByteType`, RedFormat | `'r8'`（fid 8，`GL_R8` / `DXGI_FORMAT_R8_UNORM`） | 单采样 `samples=1` 分支不读它，但保留第 6 附件使 G-buffer 结构 1:1，未来开 2×2 SSAA 时直接可用 |
| depth | G-buffer 主深度 | `DepthTexture` 32F | `Context3DNative.DEPTH_32F`（`'depth32f'`），经 **`_native.createDepthTexture(W, H, ...)`** 创建 | 注意 `Context3DNative.createTexture` 的 `fid` 只允许 `0..8`（源码硬检查 `fid < 0 || fid > 8`），**深度纹理必须调 `createDepthTexture`** |

**不透明清屏值**：`gOut` 清 `(0,0,0,0)`、`gSurface` 清 `(0,0,0,0)`（若 clear 统一色无法逐附件不同值，则在延迟光照 FS 里以「背景深度 / `gSurface` 全零标记」判定 sky：`viewZ` 等于 far 或 `depth >= 0.999999` 且 `gSurface.a < 0.5` 时不写 lit（discard 或输出 alpha=0），`DeferredBackground` 直接铺 forward 背景。**推荐做法**：G-buffer 清色统一清 `(0,0,0,0)`，延迟光照 FS 首行判断 `if (gSurfaceRaw.a == 0.0 && isSkyDepth(d)) { fragColor = vec4(0.0); return; }`，确保天空像素 alpha=0、颜色=0，后续 `scenePass` 天空全屏/天穹覆盖上去）。

### 3.3 标准深度 vs 参考 reversed depth（统一换算，不全局改投影）

- 参考 `reversedDepthBuffer: true`：近平面映射到 `d=1`、远平面/天空到 `d=0`，`isBackgroundDepth` 以 `d == 0` 判定。
- 我们 `Context3D` / s3d 投影为标准深度：近平面 `d≈0`、远平面/天空 `d≈1`（D3D12 与 WebGL2 深度纹理采样出来的 `d` 均在 `[0,1]`，WebGL2 NDC z 是 `2d-1`，D3D12 经 SPIRV-Cross 转换后的深度缓冲值同样是 `[0,1]`）。
- **方案**：不改引擎投影/裁剪，只写统一的深度与位置还原函数并在 D3D12/WebGL2 做单测钉：
  ```glsl
  bool isBgDepth(float d) { return d >= 0.99999; }   // 单测验证远平面 clear 值与最小深度精度
  vec3 viewPosFromDepth(vec2 uv, float d, mat4 projInv) {
      vec4 p = projInv * vec4(uv * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);
      return p.xyz / p.w;
  }
  float linearDist(float d, float nearZ, float farZ) { // 返回正的视线 Z 距离（米）
      float zn = d * 2.0 - 1.0;
      return (2.0 * nearZ * farZ) / (farZ + nearZ - zn * (farZ - nearZ));
  }
  ```
- 参考所有以「reversed 编码下平面线性」为近似写的容差（例如 `deferred.js` 的 `tolerance = slope... * 1.5 + abs(depth)*0.002`，以及 SSR `thickness = 0.85`）都在**线性米制距离域**重新表达（`toleranceLin = abs(linNear - linFar)*... + linDist*0.002`，`thickness` 直接按米比较 `abs(sceneLinZ - rayLinZ) < 0.85`），避免把 0.002 直接套到非线性深度值上造成近处漏检/远处误检。批 34/36 先用 10 m / 100 m / 500 m 三个已知平面用 `ASC_GPU_DUMP` 断言还原 `viewZ` 误差 `< 0.05 m` 再铺全场景。

### 3.4 子像素抗锯齿路线与 P2 判据（不为降画质而降参数）

- **P1（默认实施）**：`samples=1` 单采样 G-buffer（`0.75` 物理分辨率）+ 共享深度 forward + `colorGrade` 后插入轻量 FXAA（或参考 FSR1 自带 EASU 边缘重建）→ FSR1。对 G-buffer 通道映射与 BRDF 的精确校准，用本地参考把 `main.js` 的 `antialias: !isFirefox` 拦截改为 `false`（原生进入 `samples=1` 分支）对拍，消除 MSAA 变量。
- **P2（只在 A/B 达标但几何边缘仍明显逊于参考 4×MSAA 时启用，用指标触发而非拍脑袋）**：把 G-buffer 改为 **`1.5` 物理分辨率的非 MSAA 2×2 超采样**（每 CSS 像素 4 个规则子像素 texel，GLSL `texelFetch` 可读 4 个样本，D3D12/WebGL2 通用，不需要 MSAA 资源或 `sampler2DMS`）。按 `deferred.js` 同样的法线方差/深度斜率/覆盖合成规则在 4 子样本上计算覆盖 `output.a`，而 `scenePass` forward 也在 `0.75` 用共享深度则需把 G-buffer 深度 `blit`/min-downsample 到 `0.75` 深度纹理再共享 —— **这会增加一张深度拷贝 pass**，所以是否做由 P1 的 A/B 边缘 ROI MAE 决定（若 P1 的 ROI MAE 已 ≤ 6 且主观难辨，则不做 P2，把预算留给真正影响观感的材质/资产）。

---

## 4. TSL / three.js → GLSL ES 3.00 公式映射总表

本地已缓存权威底本（实施前由批 33 转存到版本化离线参考目录，附 three.js MIT LICENSE）：

- `temp/refnew/three-0.188-src/addons/tsl/display/{GTAONode,SSRNode,DenoiseNode,BloomNode,FSR1Node,ReprojectedBeautyNode}.js`
- `temp/refnew/three-0.188-src/glsl/{lights_physical_pars_fragment.glsl.js, bsdfs.glsl.js, envmap_physical_pars_fragment.glsl.js}` 以及 `temp/refnew/three-0.188-src/ToneMappingFunctions.js`
- `temp/refnew/three-0.188-src/nodes/pmrem/{PMREMUtils.js, PMREMNode.js}` 与 `nodes/lighting/{LightingContextNode.js, EnvironmentNode.js}`

| 模块 / TSL 节点 | 精确参数与公式（已核对源码） | 我方 GLSL ES 3.00 落点 | 等级 |
|---|---|---|---|
| 八面体法线 `packNormalToOctahedral` / `unpack` | 标准 oct 投影：`n.xy /= (abs(n.x)+abs(n.y)+abs(n.z))`，负 z 象限折叠 `signNotZero`；存 RG16F；解码还原 z 再 `normalize` | `NycShaderLib` 公共 GLSL 函数 `packNormalOct(vec3)` / `unpackNormalOct(vec2)`，配 CPU/单测对拍 26 个方向向量误差 `< 1e-3` | A/B |
| 直接光 BRDF `BRDF_GGX` / `BRDF_GGX_Clearcoat` | `lights_physical_pars_fragment` r188 原版：`alpha = roughness^2`（点光/聚光最小 roughness 夹 0.045）、Schlick `F = F0 + (F90-F0)*(1-dotLH)^5`、Smith correlated `V_GGX`、乘 `NdotL`；clearcoat 独立 `clearcoatRoughness`、`clearcoatF0 = 0.04`（IOR 1.5） | `NycBRDF.glsl` 片段：完整翻译 `BRDF_GGX` 与 `BRDF_GGX_Clearcoat`，延迟光照材质 flag 里支持 clearcoat 双 lobe（车漆启用） | B |
| 间接镜面 `EnvironmentBRDF` + `computeMultiscattering` | **r188 不是旧 DFG 多项式，而是 `textureLod(dfgLUT, vec2(roughness, dotNV), 0.0).rg`**（`fab = (fab.x, fab.y)`，`Fenv = F0*fab.x + F90*fab.y`）+ Fdez-Agüera / Turquin 多次散射补偿（`singleScatter / multiScatter` 公式逐字在缓存文件行 460–480 与 671–705），`indirectSpecular = radiance * (singleScatter + multiScatter)`，clearcoat 用 `EnvironmentBRDF(clearcoat...)` | 批 35 先定位 three 内部 `dfgLUT` 的确切纹素来源并离线导出为无预乘浮点 LUT（`rg32f` 或 `rgba16f`，配 `textureLod(...,0.0)` 禁用 mip）；GLSL 逐行翻译 `computeMultiscattering`；写单测：对一组 `(roughness, NdotV, F0, metalness)` 与 Node 跑参考函数结果差 `< 1e-4` | B |
| PMREM 环境图 `pmremTexture(tex, dir, roughness)` | 2D 预滤波环境图（不是 samplerCube），`PMREMUtils.js` 已缓存 `roughnessToMip(roughness, maxLod)`、`sphericalGaussianBlur`、`ggxConvolution`、`ggxIntegration`；`PMREMNode.js` 决定 UV 编码与 LOD 插值 | 不扩展 CubeTexture 后端：直接按 `PMREMNode.js` 的 2D 布局与 `roughnessToMip` 生成一张普通 2D `RGBA16F` 预滤波 mip 链纹理（由离线工具或 GPU 卷积 pass 生成 mip 0..N，再 `generateMipmaps` 只用于纯 box 链；非 box 的 GGX 卷积各层用 `mipLevel` 或分层写）；`fog` 取地平线色也调同一采样函数 | B |
| GTAO `ao()` + `GTAONode.js` | `radius = 2.0`、`samples = 16`（`SAMPLES < 30` → `DIRECTIONS = 3`）、`resolutionScale = 0.375`（物理像素）；horizon-based 角积分、距离衰减、背景深度忽略；`frameId` 是否旋转见源码行 355–365 条件，按参考非时域配置固定 `_temporalDirection = 0` | 全屏 FS 在 `540×338`（1440×900×0.375）下跑 3 方向 × 每方向切片 horizon 积分，GLSL 手写 `Loop` → `for (int s=0; s<STEPS; ++s)`（固定编译期常量循环展开，WebGL2 兼容好） | B/C（噪声相位） |
| GTAO 空间降噪 `denoise(ao, {depth, normal, camera})` | 参考注释明确写 **无 TRAA**；默认 `quality='fast'`、`temporal=false`、`iterations=2`、步长 `_step = 3^i`（i=0 → 1，i=1 → 3，跨度 9 texels），深度/法线边缘权重从缓存 `DenoiseNode.js` 抄 | 2 张 `r16f` ping-pong RT 全屏 FS；权重公式逐行翻（注意 `DenoiseNode` 的 variance/depth-normal 归一化常数不凭记忆改） | B |
| SSR 上一帧 `reprojectedBeauty` | `ReprojectedBeautyNode`（8.5 KB 已缓存）按 `velocity`（屏 UV 位移）采上一帧 lit 场景，有效性判据算 alpha；参考 `rendering.js` 在 UV 像素中心 `floor(p*size)+0.5` 采样，alpha 乘 `min(4*a,1)*smoothstep(0,0.1, edgeDist)` | 双缓冲两张 `RGBA16F` 历史纹理（当前帧 scenePass 输出与上一帧交换）；上一帧深度另存一张 `R16F/R32F`（或直接用 `velocity.b`）做遮挡失效判断，按缓存源码 | B/C（首帧历史） |
| SSR `ssr(...)` | `MAX_STEPS = 64`（源码第 13 行核实），`quality = 0.25`（非 stochastic 分支步数 `max(int(quality*64),1) = 16` 粗步，近密远疏 + 抖动）、`binaryRefine = true`、`maxDistance = 42`、`thickness = 0.85`、`blurQuality = 1`（1..3，整数烘焙模糊采样数）、`stochastic = false`、`resolutionScale = 0.75`。`_noiseIndex` 每帧 `(idx+1) % 0x7fffffff` | 1 个 trace FS 输出 `(hitUV, hitDistance/alpha 编码)`（与源码 `_ssrRenderTarget` 通道定义一致）+ 模糊链写 **mip 级**（用批 34 新增的 `mipLevel` 绑定）或 5 层图集备选 B；材质侧 `textureLod(uSSRBlur, screenUV, lodByRoughness)`（参考 `blurredReflections(rough)` 写法） | B/C（噪声相位） |
| 建筑高度图反射 `building-reflections.js` | `DISTANCE=1100`、`ROUGHNESS=0.5`、`STEPS=24`、`FIRST_STEP=3` m、`STEP_GROWTH=1.2`、`REFINE=5`、`PIXEL=0.0013` 弧度、`FLOOR=3.8` m / `BAY=3` m 解析楼窗墙面；SSR 命中与未命中的过渡（`SSR_DISTANCE=360`、`SSR_ROUGHNESS=0.75`），粗糙度上限 0.5 以上转环境 | 全屏 FS 在 `0.75` 分辨率（或源码 `reflections` 自有分辨率参数，按 `createBuildingReflections` 参数表执行）对每条视线通过 `uProjInv` 重建射线，沿方向对 4 m 高度图纹理步进求交；窗外立面颜色按太阳方向着色 | B |
| `sceneReflections` 多反弹镜面遮蔽补偿 | `rendering.js` 原式（JS 链式调用严格左结合求值）：`facing = clamp(dot(normalView, viewDir), 0, 1)`；源码 `ao - (1 - pow(facing + ao, exp2(-16*r - 1)))`（因 `(facing+ao).pow(roughness.mul(-16).sub(1).exp2()).oneMinus()` 即 `1 - (facing+ao)^exp2(-16r-1)`），化简为 `specOcc = clamp(ao + pow(facing + ao, exp2(-16.0*roughness - 1.0)) - 1.0, 0.0, 1.0)`；`a = spec*2.0404 - 0.3324`、`b = spec*(-4.7951) + 0.6417`、`c = spec*2.7552 + 0.6903`，源码 `a*v+b` 再 `*v+c` 再 `*v` 左结合展开为 `mb = (a*v + b)*v*v + c*v`（即 `a*v^3 + b*v^2 + c*v`），`multiBounce = max(specOcc, mb)`（逐分量 max）；`result.rgb = hit.rgb / max(multiBounce, vec3(0.05))`，**alpha 保持 `hit.a` 不变**（源码 `hit.mul(vec4(multiBounce.max(0.05).reciprocal(), 1))`） | 在 `NycDeferred` 间接镜面合成片段中原样翻译（G-buffer 材质的 `ao` 取延迟光照上下文传入的材质 AO 与环境 AO 合成关系严格按 `rendering.js` 上下文，实施时写 5 组 `(ao, facing, r, spec)` 数值与 Node 执行原 TSL 公式结果对拍误差 `< 1e-5`，杜绝手工化简或链式求值理解错） | B |
| 太阳软阴影 `soft-shadows.js`（90 行） | 两级联（`SunLight` 2 cascades 共享 4096×2048，即 2×2048 瓦片，`TILE_MARGIN=2` texels 边距）；`SOFTNESS=0.009`（每米遮挡距离模糊 0.009 m）、`MAX_RADIUS=1.2` m、`SEARCH=8`、`FILTER=14`；`vogelDiskSample(i, n, turn)` + `interleavedGradientNoise(screenCoordinate)` 旋转；`shadow.camera.near=0.5`、`far=max(220, min(600, 200+altitude*1.5))`、`normalBias=0.05`、级联上游偏移 `ceil(550 / max(sin(5°), upY))`、级联分割 uniform 与 log 中点（近级联约到 far/4），texel-snap 稳定边缘 | 2 张独立 2048² `depth32f`（比单 4096×2048 atlas 更省掉跨瓦片渗色问题；UV 映射无需 `cascade/atlas` 偏移，直接 `0..1` 采样并夹 1px border，与参考效果等价或更干净）。深度比较用硬件投影到纹理的 world→light UV，`z` 标准深度直接用 `<=` 比较器逻辑手写在 GLSL（我们深度纹理 `COMPARE_MODE=NONE`，手动比较 `dRef <= texD + bias`） | B |
| 远景阴影与天空/街光 `city-light.js` + `street-light.js` | 高度表 `CELL=4` m（外扩 200 m）；远景阴影 `SHADE_BIAS=1.5`、`FADE_START=0.85`（与 shadow far 的 85% 处开始交接）；`street-light`：`CELL=8` m、`SIZE=128`、`LEVELS=16`、`TOP=400` m（高度非线性分层 `level = sqrt(y/400)*16`）、`SLABS=32` 帧轮询、`RAYS=48`、`STEPS=14`、`FIRST_STEP=5`、`STEP_GROWTH=1.35`、`ALBEDO=[0.36,0.32,0.28]`、`REFLECTED_SKY=0.16` | **无 compute 移植法**：`heights` 用 `uploadTextureRegion` 一次性上传 `R32F` 高度纹理；`shade` 为 2D 纹理，FS 按太阳方向 raymarch 高度图写阴影高度（增量矩形更新用 ping-pong）；`street-light` 体积展开为 **2D 图集 `2048×128`（16×8 块，每块 128×16：横轴 x cell，纵轴 y level，z 层选块）**，RGB 存 bounce、A 存 visibility，FS 每帧按图集子矩形重算 32 帧轮询中的一部分 slab（ping-pong 两张 2 MB 图集防同帧读写 feedback）；采样写 `sampleStreetVol(worldPos)` 手写 8 格三线性（块内双线性采两次再按小数层插值，注意 u/v 半 texel 偏移公式） | B（分块更新瞬态近似与参考自身 SLABS 轮询一致） |
| Times Square 屏幕光 `createScreenLight` | `SCREEN_CELL=4`、`SCREEN_REACH=110` m、`SCREEN_MARGIN=60`、`SCREEN_TOP=80` m、`SCREEN_GAIN=4`、`SCREEN_LIGHT_PARTS=4` 帧轮询、`PATCH=9` m | 同样展开为 2D 图集 `RGBA16F`（存屏幕 RGB 辐射），CPU/FS 用当前广告牌纹理缩略图（离线烘焙的广告 PNG 已作纹理，直接 `textureLod(adAtlas, patchCenterUV, highLod)` 采平均色，比 CPU 每帧读像素快得多！）作为发光源沿距离平方反比 + 法线朝向投射进体素；FS 分片更新 | B |
| 空气透视雾 `lighting.js` `createAerialFogNode` | `dist=length(toFrag)`，`dir=toFrag/max(dist,1e-3)`，`horizonDir=normalize(vec3(dir.x,max(dir.y,0.015),dir.z))`，`skyColor=pmrem(horizonDir, 0)`，`H=uFogHeight=900`，`ya=max(worldY,0)`，`yb=max(camY,0)`，`meanDensity = abs(dy)>1 ? (exp(-ya/H)-exp(-yb/H))*H/dy : exp(-ya/H)`，`tau = uFogDensity * dist * meanDensity`，`factor = 1 - exp(-tau*tau)`；Mie Henyey-Greenstein 相函数 `k=1+g²-2g*dot(dir, hazeSunDir)`，`phase = (1-g²)/(4π*k*sqrt(k))`，`inscatter = hazeSunColor * phase * (1-exp(-tau)) * (1-factor)`，最终 `mix(rgb, skyColor, factor) + inscatter` | GLSL 函数 `applyAerialFog(vec3 radiance, vec3 worldPos)` 原样翻译（注意 TSL `mix` 与最终 `+inscatter` 顺序，别写成 `mix(rgb+inscatter, skyColor, factor)`）；接入位置严格按缓存 `LightingContextNode.js` / `NodeMaterial` 雾节点混入时机核对（deferred 物体在延迟光照末尾混、forward 物体在各自 FS 末尾混） | B |
| 自动曝光 `post-processing.js` meter | `METER_ROWS=18, METER_COLUMNS=32`（576 点），采样 `lastFrame.load(ivec2(uv*size))`；`L = luminance(max(c,0))*exposure`；`weight = 1 - length(uv-0.5)*0.9`；`sum += vec2(log(clamp(L,0.002,1)), 1)*weight`；`target = clamp(pow(key/exp(sum.x/sum.y), 0.45), 0.6, 1.8)`；`adaptation` 前 3 帧 settling：第 1 帧 `0`、第 2–3 帧 `1`（源码 `settling === 3 ? 0 : settling > 0 ? 1 : 1 - exp(-dt/0.6)`），稳态 `mix(prev, target, adaptation)`，结果越界回退 1 | 两张 `1×1` `rgba32f`（或 `r16f`，建议 `rgba32f` 精确）ping-pong RT：meter FS 内循环 `for (int i=0;i<576;i++)` 做 576 次 `texelFetch`（只画 1 像素，GPU 极快）；颜色合成 FS 采样 `adaptedTex` 的 `.r`。无 compute、无 CPU readback stall | A/B（稳态像素级一致） |
| `LOOKS` 四档调色参数 | `golden: {exposure:1.04, key:0.10, contrast:1.34, saturation:1.10, balance:[1.045,1,0.955], bloom:0.24, threshold:1.20}`；`midday: {0.42, 0.10, 1.32, 1.08, [1.015,1,0.985], 0.18, 1.35}`；`twilight: {1.06, 0.06, 1.32, 1.10, [1.025,0.995,1.015], 0.28, 1.05}`；`midnight: {1.04, 0.028, 1.30, 1.08, [0.985,1,1.035], 0.30, 1.00}`；过渡 `TIME_TRANSITION` 2 s `t*t*(3-2t)`（颜色/曝光线性插值，对 `shown` 键逐一 lerp，见源码 `update`） | `LightPresets` 同步更新为这版精确 `LOOKS`（替换批 22 旧值）+ 后处理 uniform 集 | A |
| 曝光与 Bloom 输入限幅、Bloom 核 | `exposed = max(c,0) * exposure * adapted * balance`；bloom 输入 `peak=max(max(r,g),b)`，`bloomInput = exposed * (8 / max(peak, 8))`（HDR 峰值限制在 8 防爆色）；`bloom(bloomInput, strength, radius=0.40, threshold)`，`smoothWidth.value = 0.30`；`BloomNode.js` 为 **5 级**（`_nMips=5`）可分离高斯 H/V 各 5 对 RT，`bloomFactors=[1.0,0.8,0.6,0.4,0.2]`，半径 lerp `lerpBloomFactor` 按源码公式 | 用 11 张独立 `RGBA16F` 半分辨率起步纹理（bright + 5 级 H/V ping-pong，各自尺寸为上一级的 1/2 向下取整，按源码 `resx=floor(width*scale)` 规则；base scale 为 `0.35` 物理像素）——**不需要 mip 渲染即可 1:1 复刻 BloomNode 的 5 级模糊树**，合成时按源码权重加权相加 | B |
| ColorGrade 细节与 AgX | `color = exposed + bloom.rgb`；阴影 `mix((0.965,1.005,1.045), 1, smoothstep(0.02,0.60,luma))`，高光 `mix(1, (1.035,1.005,0.965), smoothstep(0.60,3.0,luma))`（相乘）；`contrast` 乘 `pow(max(luma,0.0001)/0.18, contrast-1)`；vibrance：`chroma = maxc-minc`，`vib = 0.10*(1 - chroma/max(maxc,0.0001))`，`mix(vec3(luma), color, saturation+vib)` 夹 ≥0；vignette `radius = length((uv-0.5)*vec2(aspect,1)) / length(vec2(aspect,1)*0.5)`，`1 - smoothstep(0.35,1,radius)*0.12`；AgX（矩阵/多项式见下方代码块）后 `vivid = clamp(mix(vec3(luminance(toned)), toned, 1.4), 0, 1)`；最后 `renderOutput(..., NoToneMapping, SRGBColorSpace)`（sRGB OETF：`c <= 0.0031308 ? 12.92*c : 1.055*pow(c, 1/2.4) - 0.055`） | 一个全屏 FS 完成 colorGrade + AgX + sRGB，输出到 `rgba16f`（给 FSR1 EASU/RCAS 采样 display-linear? **注意参考**：`colorGrade` 输出已含 sRGB OETF（`renderOutput`），FSR1 采的就是 sRGB 编码后的值做锐化，FSR1 最终输出直写 back buffer 且 `renderPipeline.outputColorTransform = false` —— **严禁引擎再叠一次 sRGB 或 ACES**！我们 Stage3D back buffer 为 `BGRA8`（UNORM 非 SRGB），写入值不被硬件二次编码，天然等价） | B |

AgX 参考 GLSL 实现（从 `three@0.188.0` `ToneMappingFunctions.js` 逐字转写，列主序矩阵）：

```glsl
vec3 agxDefaultContrastApprox(vec3 x) {
    vec3 x2 = x * x;
    vec3 x4 = x2 * x2;
    return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}
vec3 agxToneMapping(vec3 color, float exposure) {
    // TSL mat3(vec3,vec3,vec3) 与 GLSL mat3(vec3,vec3,vec3) 都把三个 vec3 当作三个列向量：
    // 下面三个 vec3 与 three@0.188.0 ToneMappingFunctions.js 里的写法逐字相同，直接照抄，不做任何转置。
    const mat3 AgXInsetMatrix = mat3(
        vec3(0.856627153315983, 0.137318972929847, 0.11189821299995),
        vec3(0.0951212405381588, 0.761241990602591, 0.0767994186031903),
        vec3(0.0482516061458583, 0.101439036467562, 0.811302368396859));
    const mat3 AgXOutsetMatrix = mat3(
        vec3(1.1271005818144368, -0.1413297634984383, -0.14132976349843826),
        vec3(-0.11060664309660323, 1.157823702216272, -0.11060664309660294),
        vec3(-0.016493938717834573, -0.016493938717834257, 1.2519364065950405));
    const mat3 SRGB_TO_2020 = mat3(
        vec3(0.6274, 0.0691, 0.0164), vec3(0.3293, 0.9195, 0.0880), vec3(0.0433, 0.0113, 0.8956));
    const mat3 REC2020_TO_SRGB = mat3(
        vec3(1.6605, -0.1246, -0.0182), vec3(-0.5876, 1.1329, -0.1006), vec3(-0.0728, -0.0083, 1.1187));
    vec3 c = color * exposure;
    c = SRGB_TO_2020 * c;
    c = AgXInsetMatrix * c;
    c = max(c, vec3(1e-10));
    c = log2(c);
    c = (c - (-12.47393)) / (4.026069 - (-12.47393));
    c = clamp(c, 0.0, 1.0);
    c = agxDefaultContrastApprox(c);
    c = AgXOutsetMatrix * c;
    c = pow(max(vec3(0.0), c), vec3(2.2));
    c = REC2020_TO_SRGB * c;
    return clamp(c, 0.0, 1.0);
}
```

> **矩阵核对注释（防假绿 / 防转置错）**：上面 4 个矩阵的三个 `vec3` 参数已与本地 `temp/refnew/three-0.188-src/ToneMappingFunctions.js` 逐字核对一致。为防万一后端 TSL `mat3` 构造器与 GLSL 对参数行列解释有差，批 36 用 Node 直接调用 `three@0.188.0` 的 `agxToneMapping` 函数求值一组输入色作**真值基准**（不靠我们自己重写的 JS 公式自证）：断言 `agxToneMapping(vec3(0.18), 1.0)` 三通道两两差 `< 1e-4`（纯中性灰必须出纯中性灰），再断言 8 个饱和色（出租黄 `(1,0.65,0)`、尾灯红 `(1,0.05,0.02)` 等）与 three 真值误差 `< 1e-4`。

FSR1 映射说明：已核实 `FSR1Node.js`（481 行）不是内嵌 GLSL 字符串，而是 **2 个 TSL `Fn` 表达式树**（EASU 与 RCAS，注释确认 EASU 12 采样十字方向 Lanczos2 椭圆核、RCAS 5 采样对比度自适应锐化 + 抗过冲 `min/max` 夹逼）。节点只用 `floor/fract/abs/max/min/clamp/saturate/sqrt/select/exp2/textureLoad` 等基础算子，可机械逐行翻译为两段 GLSL `vec3 fsrEasu(...)` / `vec3 fsrRcas(...)`（无黑盒、无近似替换）。LUT/采样器固定 `texelFetch`（整数像素坐标）即可与 `textureLoad` 完全一致。

---

## 5. 引擎原生通道基建核查（批 34 先行补丁清单）

以下均已在 `as3compiler/src/emit.ts`、`vendor/stage3d_d3d.cc`、`vendor/stage3d_webgl.cc` 逐行读源码或在本机 Chrome 实机探针验证，**不是猜测**：

### 5.1 已经具备、可直接用的能力

- `Context3DNative.fromContext(ctx)`、`uploadProgram(glslVS, glslFS)`（GLSL ES 3.00）、`useProgram`、`drawTriangles`、`drawTrianglesInstanced`、`setVertexDivisor`、`setSamplerStateAtStage(stage, unit, wrap, filter, mipfilter)`（stage 0 顶点 / 1 片元，支持每 stage 最多 16+ 纹理槽，`stage3d_webgl.cc` 注释已支持到 32 unit）。
- `setRenderTargets(colors: Array, depth: TextureBase)`：D3D12 与 WebGL2 均实现，最多 **8** 个颜色附件（WebGL2 端 `glDrawBuffers` 8 路、`COLORS[8]` 数组）。
- `createTexture(w, h, fmt, renderable, mipmapped)` 支持格式字符串与 fid：
  - `'bgra'` (0 → D3D `B8G8R8A8_UNORM` / Web `GL_RGBA8`)、`'rgba32f'` (1)、`'r32f'` (2)、`'rg32f'` (3)、`'rgbaHalfFloat'` (4 → RGBA16F)、`'r16f'` (5 → R16F)、`'rg16f'` (6 → RG16F)、`'r11g11b10f'` (7)、`'r8'` (8 → R8)。
- `createDepthTexture(w, h, Context3DNative.DEPTH_32F)`（`'depth32f'`，fid 9）：可采样深度（WebGL2 已设 `TEXTURE_COMPARE_MODE = NONE`，手动比较深度）；D3D12 端正确跳过 RTV 创建（源码注释专门修过这个 device removed 坑）。
- `setUniformBlock(program, name, data: ByteArray)`：**std140 UBO 上传在 D3D12（`s3d_native_block`）与 WebGL2 都已实现**（经 glslang 反射 block slot 与字节大小，带大小不匹配显式报错，绝不静默错位）。旧 §4「原生通道无数组 uniform、不能做 240 灯 / GPU 蒙皮」的理由**已被 UBO 通道消除**。
- `NativeShaderRenderer`（NSR）具备 `_uploadBlocks`、`drawNative(mesh, material)`（免场景遍历的全屏/RT pass 绘制入口，专门为多 pass GPU 渲染设计）、`NativeUniformPlan`（批 NSR 优化的 uniform 计划）。`material.samplers` 支持按名字设 wrap/filter（若默认值不符合，用 `_native.setSamplerStateAtStage` 显式设 NEAREST）。
- 本机 Chrome WebGL2 实测探针（`temp/glprobe.cjs`）：`MAX_DRAW_BUFFERS=8`、`MAX_COLOR_ATTACHMENTS=8`、`MAX_TEXTURE_SIZE=16384`、`MAX_SAMPLES=8`、`MAX_UNIFORM_BLOCK_SIZE=65536`、`MAX_FRAGMENT_UNIFORM_VECTORS=1024`、`MAX_TEXTURE_IMAGE_UNITS=16`、`EXT_color_buffer_float=true`、`EXT_color_buffer_half_float=true`、`OES_texture_float_linear=true`、`EXT_texture_filter_anisotropic=true`（`OES_texture_half_float_linear` 返回 false 是因为半浮点线性过滤在 WebGL2 属于核心内建，不需扩展）。

### 5.2 必须补的后端缺口与明确设计约束（批 34 一次做完）

> **批 34 落地状态（2027-01-01，编译器阶段 516 / v0.4.498）**：**E-G1、E-G2、E-G3、E-G5 已在后端实现并在 D3D12 与浏览器 WebGL2 双端实测通过**（见批 34 路线条目）；`D3DCOMPILE_FP_CONTRACT_OFF` 已传。工具链三项验证（6 路 MRT、`layout(std140)` 的 `vec4[8]`/`mat4[4]` 经 `setUniformBlock` 步长、顶点 `texelFetch` 采样 `rgba32f` 骨骼纹理配合 `uploadTextureRegion` 部分更新）全部通过。**E-G4（全屏三角形共享 IBO/Mesh）与 E-G6（`samples=1` 延迟主路径）**按设计属于渲染器架构层、不改后端 API，随批 36/批 47 延迟管线落地；`SkeletonMatrix` 约定 UBO 仅用 `vec4`/`mat4` 数组（GLSL ES 在 `layout(std140)` 下数组步长恒为 16B，写 `float`/`vec2` 标量数组会踩步长假象）。

| 编号 | 源码实证的问题 | 后果（不修会怎样） | 补丁设计（as3compiler 内闭环） | 验收钉 |
|---|---|---|---|---|
| **E-G1** | `stage3d_webgl.cc` `S3D_MAX_NATIVE_TARGETS` 只有 **8**，且池满时 `s3d_native_target_create` 直接拿 `nativeTargets[0]` 并 **`glDeleteFramebuffers` 删掉它的 FBO** 再复用槽位 | 我们同时存活 > 20 组不同 (colors[], depth) 组合，每帧反复回收删建 FBO，掉帧且可能删到仍在用的 FBO | 把 `S3D_MAX_NATIVE_TARGETS` 提到 **64**；满池时按「本帧未使用的 LRU」淘汰（或动态扩表），严禁盲删 slot 0 | 单测建 32 组不同颜色/深度组合交替 setRenderTargets 32 帧，FBO 创建计数不持续增长、无黑帧 |
| **E-G2** | `setRenderTargets` 只绑 mip 0（`stage3d_webgl.cc` `glFramebufferTexture2D(..., 0, ...)` 写死 level 0；D3D RTV `MipSlice` 同理为 0） | SSR 粗糙度模糊链要写 mip 级时无法只写某一 mip；写 mip 0 会覆盖全图 | 给 `setRenderTargets(colors:Array, depth:TextureBase=null, mipLevel:int=0)` 加默认参数（默认 0 完全兼容现有调用）：Web FBO 缓存 key 增加 mipLevel，`glFramebufferTexture2D` 传 mipLevel；D3D RTV 描述符按 `(texture, mip)` 缓存并设 `MipSlice=mipLevel`。**D3D12 资源状态跟踪坑**：现有 `S3DTexture` 若按整资源跟踪 `PIXEL_SHADER_RESOURCE ↔ RENDER_TARGET` 状态，写 mip k 时其他 mip 已经是 PSR 会触发 barrier 不匹配——给 `S3DTexture` 增 per-mip `state` 数组（或仅在 `setRenderTargets` 对目标 subresource 发 barrier，结束 pass 只把该 subresource 转回 PSR；其余 subresource 状态独立记录），同时保证采样 `textureLod` 时所有已生成 mip 都处于 `PIXEL_SHADER_RESOURCE` | 构造 64×64 mipmapped `rgbaHalfFloat` 纹理，写 mip 0..4 不同颜色后 `textureLod` 各层读回（dump 到 byte RT）断言颜色值正确、无 D3D12 debug layer barrier 报错（测试时开 debug layer 或日志计数） |
| **E-G3** | `Texture.uploadFromByteArray` 对 `rgbaHalfFloat` 分支会 **`as_s3d_destroy_texture(o->gpu)` 销毁并重建为非 RT 普通纹理**，且 `rgba32f` 无此分支 | 若拿它每帧上传骨骼矩阵，会每帧销毁/分配 GPU 纹理并丢掉 renderable/DSV 关联，性能崩坏；`createTexture` 造的 RT 纹理也不能用它上传静态图 | 新增 `Context3DNative.uploadTextureRegion(tex:TextureBase, x:int, y:int, w:int, h:int, data:ByteArray, offset:uint=0):void` 做**原位 subresource 更新**（`rgba32f/rgba16f/bgra`）：D3D12 走上传堆 ring buffer（每行 256 B 对齐 pitch）`CopyTextureRegion` + 子资源 barrier 回 PSR（复用 `s3d_batch` 机制避免额外阻塞 fence）；WebGL2 `glBindTexture` + `glPixelStorei(UNPACK_ALIGNMENT,1)` + `glTexSubImage2D` + `sk_gr_reset_context()` | 上传一张 4×4 `rgba32f` 再改中间 2×2 区域，用全屏 pass `texelFetch` 写进 RGBA8 RT dump，逐像素断言只有 2×2 变且 `tex->gpu` 指针未变 |
| **E-G4** | `Context3DNative.drawTriangles` 要求非空 `IndexBuffer3D`（源码 `if (indexBuffer == NULL || indexBuffer->data == NULL) throw #2004`） | 想用无 IBO 的 `gl_VertexID` 全屏三角形会抛错 | **不改后端 API**：全屏 pass 统一用一个共享的 3 顶点 `Mesh`（position `(-1,-1,0),(3,-1,0),(-1,3,0)`，索引 `[0,1,2]`）走 **`nsr.drawNative(fsTriMesh, material)`**（内部 `_drawShaderMaterial` 走 `_bindAttributes` + `drawTriangles` 标准路径，同时享用 `NativeUniformPlan` 和 `_uploadBlocks`） | 全屏 pass 封装 `FullscreenPass.draw(mat, colors, depth, clear)`，单测输出纯色和 UV 渐变图，左下/右上像素值精确断言 |
| **E-G5** | `stage3d_d3d.cc` 明确要求共享 `depth` 与 `colors[0]` 同尺寸（不同尺寸只打 stderr 警告并关闭深度！）；WebGL2 若 MRT FBO incomplete 也只打 stderr | 一旦某个 pass 忘了建同尺寸深度，深度测试被静默关掉，画面错乱难查 | 我们封装 `DeferredPipeline` 在创建 pass 时**强断言尺寸匹配与所有附件尺寸一致**；`DeferredPipeline` 每次切 pass 后检查/校验目标非空；`setRenderTargets` 后主动设置 viewport（或核实 s3d 自动设 viewport 规则——批 34 写 2 个不同尺寸 RT 交替画的单测确认 viewport 行为，不靠猜） | 单测：故意传异尺寸 depth 触发我们的 AS3 断言而非静默错画；交替渲染 64² 与 128² RT 各采样验证不串尺寸 |
| **E-G6** | D3D12 `setRenderTargetSamples` 返回 0（源码注释 `targets stay single-sampled`）；WebGL2 GLSL ES 3.00 无 `sampler2DMS`；`Context3DNative` 无 compute/3D 纹理写入/occlusion query API | 参考的 4×MSAA load、compute 写 `texture3D`、GPU occlusion query 无法照搬 API | P1 用 `samples=1` 单采样分支（参考原生支持）；3D 体用 2D 图集 FS 替 compute；遮挡查询仅在批 52 性能需要时再议（纯性能优化，不做不影响像素） | 架构评审在 §3 已固定，无临时降级开关 |

**并行会话安全提醒（硬约束）**：当前 `as3compiler` 工作区存在其他会话的未提交修改（`test/unit/display.ts`、`vendor/skia_text_glue.cc`），引擎批只改本表列明的 `src/symbols.ts`、`src/emit.ts`、`vendor/stage3d_d3d.cc`、`vendor/stage3d_webgl.cc`、`test/unit/...` 新增独立文件、`docs/zh-cn|en/native-shader.md` 与版本号；**不碰 `skia_text_glue.cc` 除非先核对那处改动已提交**。所有提交前先 `git status` 与 `git diff --stat`，只 `git add` 明确属于本批的文件路径（不用 `git add -A`）。

---

## 6. 数据、贴图、模型与第三方授权方案（批 33 / 35 落地）

### 6.1 离线解包与烘焙管线（全部确定性、像素/数值级一致）

新建 Node 离线工具 **`asaot3d/apps/nyc-m36/tools/pack-nyc-v2.mjs`**（纯 Node `.mjs` 可直接 `import`，运行时接 `--ref <path-to-slop-3c90d3d>` 或默认 `../../../temp/refnew/slop-3c90d3d`）：

1. **`.bin` 解包**：直接 `import` 固定副本的 `unpack`（从参考 `js/unpack.js` 复制到 `tools/vendor/unpack-3c90d3d.mjs` 并附 MIT 版权头），已在 Node 实测 0.2–0.6 s/文件。
   - 输出四个我们自己的紧凑小端二进制到 `apps/nyc-m36/assets/v2/`：
     - `geo-v2.bin`：全量 `GEO`（`manhattan`/`upperManhattan`/`islands`/`boroughs` 陆海轮廓、`streets`/`avenues`/`roads`/`roadGraph`/`blocks`/`parks`/`plazas`/`piers`/`bridges`/`landmarks`/`centralPark`/`points`）。每个 section 有 `[tag4][byteLen][count]` 头；点坐标量化精度按参考数据原生精度（几何多边形 0.5 m 或 0.1 m，看原数据精度，若原值 `z: 398.6` 为 0.1 m 精度则存 `Int32 × 0.1` 或 Float32——**直接存 Float32 不二次量化，保证数值与解包 JSON 完全相等**）。
     - `buildings-v2.bin`：37,353 楼 + 外区 117,731 楼合成规则按 `boroughs.js`/`buildings.js` 读取方式输出（注意：`boroughs.js` 的 117,731 栋包含哪些由 `boroughs` GEO 生成、哪些来自 `building-geodata`，离线工具先跑通参考构建链路或逐函数调用它的纯几何生成器，导出与参考一致的楼列表记录 `{height, year, styleSeed, outer, holes}`；**若某些几何在外区运行时才生成，则在离线工具里直接 import 参考纯函数生成几何/多边形后导出**，避免 AS3 端重写 3,306 行 borough 生成器时产生细微偏差）。
     - `towers-v2.bin`：613 条 `TOWERS`，离线把 delta ring 展开成绝对 `x,z` Float32 数组，把 `slabs` 与 `roofs`（含已映射的 `material`/`shape` 字符串枚举索引、`from/to/rise/overhang/direction/across/color`）扁平化写入，AS3 端无需做 JS 解构映射。
     - `park-v2.bin`：LiDAR `survey` 高程栅格（Float32 + 网格 bounds/cellSize 元数据）+ `points` 各类型要素表（按 `park-geodata.js` 与 `park-mesher.js` 解析格式离线展开）。
2. **行人资产**（Rocketbox，MIT）：
   - Node `zlib.gunzipSync` 解 `people.bin.gz`（判首两字节 `0x1f 0x8b`），按 `people-data.js` 的 `NYP1` 结构（`'NYP1'` magic `0x3150594e` LE + `uint32 headerLen` + JSON header + 对齐数组）解析，把 `levels`（position Int16 / normal Int8 / uv Uint16 / skin Uint8 / index Uint32）和 `clips`（Int16）原字节切片拼进 `people-v2.bin`，**前面的索引/偏移表直接写成定长小端二进制表**（不用运行时 `JSON.parse` 大字符串；字段描述头压成固定偏移表，skin 的关节/权重排布在批 33 从 `header` 字段打印确认后写进格式注释）。bind 尺度与 bone 列表从 header 读取。
   - `people.webp` 原文件复制到 `assets/v2/`。Skia 解码 WebP 必须拿到**非预乘（unpremultiplied）RGBA**（参考特意 `premultiplyAlpha:'none'` 并注释「alpha says what may be dyed, so the colours must not be multiplied by it」）。批 33 加一个测试钉：找 alpha=0 的 texel，断言其 RGB 仍保留衣服原色而不是变黑；若 `BitmapData` 载入会预乘丢色，则用 Skia `SkCodec` 直解到 RGBA_8888 unpremul 内存 ByteArray 上传。
   - 把参考 `js/people-LICENSE.txt` **原样复制**到 `apps/nyc-m36/assets/v2/people-LICENSE.txt`，并在 `README.md` 的授权小节列出 Microsoft (2020) 与 bassem chagra (2026) 双 MIT。
3. **canvas 程序化贴图 → 无头 Chrome 离线烘焙 PNG（像素级 100% 对齐）**：
   - 参考中 `billboard-ads.js`（589 行）、`ground-textures.js`（255 行）以及 `tsl-materials.js` 的招牌 `label atlas`、树叶图集（若在 canvas 绘制，批 33 先确认图集绘制函数）都是浏览器 canvas 2D API 绘制。
   - 与其在 AS3 里重写一遍 2D 绘图（文字抗锯齿/Skia 版本差异会导致像素偏差），不如写 `tools/bake-canvas-textures.cjs`：本地静态服务把参考模块加载进无头 Chrome，调用其导出的绘制/创建函数（或遍历创建后的 `CanvasTexture.image` canvas），`canvas.toDataURL('image/png')` 导出原始像素 PNG 存进 `assets/v2/textures/`。运行时直接加载 PNG（Skia 原生解码），贴图像素与参考**逐字节一致（Tier A）**，还大幅缩短启动时程序化绘图画布的时间。低 mips 用引擎 `generateMipmaps` 或离线 box mip（按参考 `LinearMipmapLinear` 规则）。
   - 导出的 PNG 在构建清单里的预加载/web 打包方式核对 `tools/build-web.cjs` 的资源预加载机制（当前 `island.bin` 等已有加载路径，沿用同一 `FileLoader` / 资源目录机制，避免 CORS 或相对路径踩坑——回归 harness 以仓库根为 cwd 的教训）。
4. **Barlow Semi Condensed 字体**：
   - 参考 `index.html` 第 122 行加载 Google Fonts `Barlow+Semi+Condensed:ital,wght@0,500;0,600;0,700;1,500`（SIL OFL 1.1）。4 个字重 TTF + `OFL.txt` 已下载验证于 `temp/refnew/fonts/`（Medium 500 / SemiBold 600 / Bold 700 / MediumItalic 500），批 33 移入 `assets/v2/fonts/` 并带 `OFL.txt`。
   - 运行时 `Font.registerFont` 当前 **不存在**（已查 `symbols.ts`）。两条路：
     - **首选 A**：在 Skia 文本胶水面加「从 ByteArray 内存 TTF 注册命名 typeface 供 `TextFormat.font` 使用」的小增强（native 与 web Skia 均已链接 `freetype2`，`SkTypeface::MakeFromData` 即可）。**但注意 `vendor/skia_text_glue.cc` 当前有外部会话未提交改动**，必须等那处改动入库或协调后基于最新文件改，绝不覆盖。
     - **备选 B（零引擎字体改动、确定性高）**：离线 Chrome 用 `FontFace` API 把 4 个 TTF 加载进页面，在 canvas 用 `600 24px "Barlow Semi Condensed"` 等精确字号把 HUD 所需字符集（ASCII 全字符 + `°` 符号 + 全部固定店名/地标名/路口名中出现的字符集，可枚举收集 `TELEPORT_LOCATIONS`/`NYC_LANDMARKS`/路名表，共几百个字符 × 4 字重）烘成 **BitmapFont 图集 PNG + JSON/二进制度量表（advance、xOff、yOff、w、h）**，HUD 标签用按字距排布的 TextField 替代方案（或直接走我们 `UiApp` 的位图精灵标签）绘制。像素字形与网页 canvas 同源一致，缺点仅是长动态串需拼 glyph——HUD 场景非常适合。

### 6.2 Web 包体积与加载预算

- 当前 `nyc-m36` web 包约 **17.36 MB**。新增静态资产预估：
  - 新几何/地理紧凑二进制：原始未压缩可能 15–40 MB（外区 11.7 万楼多边形占大头）。**策略**：native 目录直接放未压缩二进制（本地磁盘读取 + `ByteArray` 直接 `uploadFromByteArray` 建 GPU VB，启动零解压）；**web 目录放 zlib wrapper 压缩版**（离线 Node `zlib.deflateSync(level=9)`，运行时 `ByteArray.uncompress()` 原生 zlib 解压一次，避免 `gunzip` 头兼容问题——批 33 用一个小文件实测 `ByteArray.uncompress` 解压 `deflateSync` 字节通过再铺量；若运行时 `uncompress` 要求 `CompressionAlgorithm.ZLIB` 参数则显式传）。
  - 离线烘焙 PNG 图集（广告、地面、店招、叶片、Barlow 字库）：PNG 本身已压缩，估 3–8 MB；`people.webp` 1.65 MB；`people-v2.bin` 的 zlib 压缩版估 3–5 MB（接近原 `.gz` 3.67 MB 量级）；TTF 或字体图集 0.4–3 MB。
  - 合计 web 下载量目标控制在 **45 MB 以内**（若超，对外区静态楼多边形做外环共线点抽稀？——**不允许抽稀几何导致不 1:1**！改为更好的实例/模板共享编码：外区大量重复矩形盒楼用「宽×深×高 + 位置 + 朝向 + 材质 ID」实例记录代替重复 4 点多边形，同样的楼外轮廓 100% 一致、字节量骤降；复杂多边形楼再存轮廓索引流——这是无损编码压缩，不是简化几何）。
  - 加载界面按参考 `loading.js` 显示分阶段进度与 `Compiling scene shaders... X / N batches` 进度，首帧 GPU fence 完成后再揭 loading 幕布（避免先露黑屏/半编译状态）。

### 6.3 授权合规清单（写进 README「数据与第三方授权」小节）

| 资产/代码 | 许可证 | 义务与我们的动作 |
|---|---|---|
| `slop-newyork` 参考代码、TSL 公式与几何算法 | MIT（mrdoob） | 移植的算法模块注释注明出处与 commit `3c90d3d`；仓库保留 LICENSE 说明引用 |
| `three.js` r188 的 TSL 节点算法（GTAO/SSR/Bloom/FSR1/AgX/BRDF/PMREM） | MIT（three.js authors） | 在参考底本目录与 GLSL 片段头附 three.js MIT 许可声明（FSR1 算法本体 AMD 以 MIT 授权） |
| Rocketbox 行人模型/动画（`people.bin.gz` / `people.webp`） | **双 MIT**：Copyright (c) 2020 Microsoft；Copyright (c) 2026 bassem chagra | `people-LICENSE.txt` 随 native 包与 web 包分发，README 注明来源与修改（离线格式转换） |
| `Barlow Semi Condensed` 字体 | SIL Open Font License 1.1（Jeremy Tribby / Barlow 项目） | 附 `OFL.txt`；不单独销售字体；字体名保留 |
| 地理数据：NYC Open Data 建筑与树点、MTA 地铁口、© OpenStreetMap contributors（ODbL，经 Overture Maps `2026-12-16.0`）、USGS 3DEP 1 m LiDAR | NYC Open Data 条款 / MTA 开放数据 / ODbL / Public Domain | README 照参考声明署名：© OpenStreetMap contributors (ODbL)、NYC Open Data、MTA、USGS 3DEP (public domain)，并注明 Overture Maps 快照版本与 SHA-256（参考文件头已给 SHA-256：`building` `796136eb...`，`tower` `bdf30a76...`） |

---

## 7. 性能预算与「Web 必须全画质」攻坚路径

### 7.1 画质锁参数（红线）与等价优化白名单

**红线（任何机器、任何后端都不许偷偷改，除非用户在评审 profiling 报告后显式同意改需求）**：
- `RENDER_SCALE`（物理像素 `min(0.75, 1/ratio)`）、GTAO `0.375` 与 `samples=16, radius=2.0, DIRECTIONS=3`、GTAO Denoise 的 2 pass（step 1/3）与权重公式；
- SSR `0.75`、`quality=0.25`（16 粗步）、`binaryRefine`、粗糙度模糊链层数与核、`building-reflections` 的 `STEPS=24 / REFINE=5` 等；
- 两级联阴影 `2048²×2` 与 PCSS `SEARCH=8 / FILTER=14`；`street-light` 体积分辨率 `128×16×128` 与 `RAYS=48 / STEPS=14` 原射线公式；
- `LOOKS`、AgX、Bloom 5 级核、FSR1 EASU+RCAS；模型几何精度、LiDAR 高程网格、Rocketbox LOD0 近景模型、商店内景模型。

**允许且鼓励的等价/原生优化白名单**：
1. **数学等价 pass 合并/消除**：单采样分支 `litScene` 是恒等拷贝 → 不建 `litScene` 中间 RT，forward 背景直接采样 `lighting` 输出（省一次全屏写 + 一次全屏读，像素 bit 级相同）。G-buffer 的 `gNormalSq` 若永不读可在单采样分支把该输出写常量 0（片元器硬件 early-Z 下仍写最小带宽；或直接保留，字节才 1 B/px）。
2. **完整移植参考自带的 LOD 与 early-out 分支**（这是参考全画质设计的一部分，不是降级）：`tsl-materials` 的远景窗格聚簇 `distantWindowLight`、bump 足迹大于阈值自动淡出（行 3100 `px<0.05`）、GTAO 超出 radius 的样本早退、SSR 非金属像素跳过追踪（`metalnessNode` 门控——参考专门写了非金属不追 SSR！）、PCSS 纯影区跳过 14 次 filter、延迟光照点光按距离平方早退、材质按相机距离分支。这些分支一定要翻进 GLSL，否则「朴素全算」会把 GPU 时间放大几倍。
3. **实例化与合批**：外区/内城橱窗内景、车辆部件、消防梯、灯杆、树冠统一实例化或静态合并；同材质 G-buffer draw 连续提交减少 `useProgram` / PSO 切换；`scene-culling.js` 的桶划分照参考。
4. **NSR 提交通道 CPU 开销优化**：profile `_drawShaderMaterial` 每次 draw 的 6 次动态闭包调用（`_fnUseProgram` 等，`NativeShaderRenderer.as` 第 197–204 行）与字典查找。在保持 AGAL/无 native-shader feature 编译面隔离前提下做计划缓存/批内状态缓存（已绑 program 不重复 `useProgram`，同 uniform block 值未变不重复上传 `setUniformBlock`），减少 AS3 每帧 GC 小对象分配（UBO ByteArray、Vector 全部预分配复用）。
5. **像素读取零回读**：主画面走 Stage3D → Skia GPU 纹理合成；`ASC_GPU_DUMP` 只在测试/截图时调，正式运行每帧绝不 readback。自动曝光用 GPU 1×1 ping-pong 而非 CPU 回读。
6. **PSO 与着色器预热**：移植 `shader-warmup.js` 在 loading 阶段把用到的 program 在一个 1×1 临时 RT 上各画一次并等待 fence，避免驾驶/转向时首次触发某材质 D3D12 PSO 编译造成 50–300 ms 卡顿（批 32 修好的 D3D12 fence 等待机制保证上传缓冲安全，这里预热的是管线对象编译）。
7. **遮挡剔除（可选引擎小扩展，纯性能零像素差）**：`occlusion-culling.js` 在参考里是「G-buffer 画完后对每组画一个放大的不可见 bbox 做 GPU occlusion query，`HIDE_AFTER=3` 连续 3 次不可见才隐藏，任何一次可见立即显示，镜头跳变（位移 >15 m 或方向夹角 >0.35 rad）强制全部显示」。若批 52 实测 draw/vertex 负载超预算，再给 `Context3DNative` 补 `beginOcclusionQuery/endOcclusionQuery/pollOcclusionQuery`（D3D12 `D3D12_QUERY_TYPE_OCCLUSION`、WebGL2 `ANY_SAMPLES_PASSED` 都可异步无 stall 实现），常数 `CELL=300` m、`MARGIN=2` m、`HIDE_AFTER=3`、`CUT_DISTANCE=15`、`CUT_COS=cos(0.35)` 原样照抄。因为隐藏只发生在「盒体确实 0 像素可见」时，**像素结果完全不变**（差异仅为 1–3 帧结果延迟造成的轻微多画，不会漏画可见物——除非实现 bug，所以配「隐藏后仍可见」差分监控）。

### 7.2 每 Pass 预算与 RT 显存估算（以 1440×900 窗口、DPR=1 为例）

内部 scene 分辨率：`1080×675`（729k px）；GTAO：`540×338`（182k px）；SSR：`1080×675`；Bloom base `0.35`：`504×315`。

| 阶段 | 目标 GPU 时间（D3D12 / WebGL2，ms） | 主要优化点 |
|---|---|---|
| 阴影 2×2048 | 1.2 / 1.8 | `shadowStandIn` 代理楼盒、实例化 casters、近级联外剔除 |
| G-buffer 6 MRT（1080×675） | 3.0 / 5.0 | 立面 GLSL 距离 early-out、合批实例化、RT 带宽已优化（非全 32F） |
| GTAO + 2 pass Denoise（540×338） | 0.6 / 1.0 | 0.375 低像素量、`texelFetch` |
| SSR + 模糊链 + BuildingReflections | 1.5 / 2.6 | 非金属早退（大部分像素非金属直接跳过 SSR trace）、`quality=0.25` 只 16 粗步 |
| DeferredLighting 全屏 | 1.8 / 3.0 | 点/聚光灯 UBO 距离早退、BRDF 复用局部变量、体光一次三线性查 |
| Forward `scenePass`（树/水/透明/天穹） | 2.2 / 3.5 | 树叶实例化 + 叶图集 alphaTest（不用高 overdraw 透明排序混大量卡片） |
| Bloom 5 级 + ColorGrade/AgX + FSR1（EASU+RCAS） | 1.4 / 2.4 | Bloom base 0.35 很小；FSR1 两次全屏半精度 pass |
| HUD 2D Skia 合成 | 0.8 / 1.5 | 静态图层缓存 BitmapData、地图不整图重绘（沿用批 26 缓存位图机制） |
| **GPU 合计目标** | **≈ 12.5 / ≈ 20.8**（Web 初值超 16.7 的部分用白名单压：非金属 SSR 早退 + 立面 LOD + NSR 合批/状态缓存把 Web 压到 ≤ 16.7） | CPU 每帧提交 + 模拟预算：D3D12 ≤ 6 ms，Web ≤ 9 ms（p50） |

**显存估算**：G-buffer 六附件 + 深度 = `(8+4+8+4+4+1+4) B/px = 33 B/px × 729k ≈ 24 MB`；lighting RT + scenePass RT + bloomInput/输出等 4 张 RGBA16F ≈ 23 MB；SSR 主 + 模糊链（mip 链合计约 4/3 倍）+ SSR 历史双缓冲 ≈ 35 MB；reflections RT ≈ 6 MB；GTAO + denoise ping-pong ≈ 1.5 MB；Bloom 5 级 H/V 合计 ≈ 5 MB；阴影 2×2048²×4 B = 32 MB；街光/屏幕光图集 ping-pong 4 张 ≈ 8 MB；PMREM + LUT + 噪声/高度/水波表 ≈ 15 MB。**全套离屏 RT 合计约 150 MB**，RTX 4090 D 与桌面浏览器 WebGL2 显存都完全无压力。

**帧率验收门**：native D3D12 与 web（本机 Chrome WebGL2、1440×900、DPR=1）目标 p50 ≤ 16.7 ms（60 fps）、p95 ≤ 20 ms（native）/ ≤ 24 ms（web 攻坚期后收敛到 20 ms）。若某阶段批内 Web 未达 60，**不允许降画质参数过关**，必须把 profiler 分解（各 pass GPU timestamp 或禁用单 pass A/B 差分计时）写进批次记录；若最终证实某平台存在非我们代码可解的 WebGL2 驱动瓶颈（例如浏览器单进程 ANGLE 翻译开销硬上限），出具硬边界证据按 §1.5 交用户裁决，**绝不静默降档冒充达标**。

---

## 8. 批次路线图（批次 33–53，共 21 个大批次 / 6 个里程碑）

执行纪律（沿用并强化仓库规范）：
- 每批完成三件事：① native `build.sh aot` 编译 + 运行验证 + 本批指定机位 A/B 截图与指标落 `temp/ab/b<批次>/`；② README 追加该批实测记录（计数、p50/p95、A/B PSNR/MAE、剩余差异根因）；③ `threejs-gap.md` 对应批次状态打 ✅ 并同步实际偏差。
- 引擎改动与 demo 改动**分仓分提交**：as3compiler 引擎改动升阶段与 patch 版本号（严格 CRLF），配 `test/unit` 新单元组与必要 `examples/`，**收尾跑一次全量 `node test.ts` 并把完整输出存 `temp/node-test-full-<批>.log`**（不重复重跑过滤）；`asaot3d` 跑 `apps/nyc-m36/build.sh`、全量旧示例/相关测试与 web 验证。
- Web 验证节奏：里程碑 M1 结束后每批若改了材质/G-buffer 资源加载，都跑 `EMSDK_HOME=... node tools/build-web.cjs --only nyc-m36 --jobs 1` + `node tools/verify-web.cjs --only nyc-m36 --shots --wait 45000`（注意本机 bash PATH 缺 `ls/cat` 等，调用 emcc 用 `emcc.bat` / `EMSDK_HOME` 路径规则；web 包增大后首帧编译时间变长，验证等待时间按实测调到 90–120 s）。
- 每批产出同机位 `ref.png | ours.png` 并排对照图供用户审阅；失败或指标退步不隐瞒。

### M1 地基：基线、离线资产、A/B 台架、引擎补丁（批次 33–35）

- **批次 33（✅ 已完成，2027-01-01）：基线 pin 死 + `pack-nyc-v2` 离线数据管线 + 全量贴图烘焙/字体 + A/B 台架 + Web 按需资产通道（编译器阶段 515 / v0.4.497）**
  - 路线图与离线底本：本路线图 v2 已落到本文件（旧 `c6426ce` 档案在附录 A，旧稿备份 `temp/threejs-gap-c6426ce-backup.md`），README 已加索引；`three@0.188.0` 的 14 个 TSL/GLSL 参考底本 + 三个 LICENSE 已转存版本化目录 `tools/vendor/three-0.188-ref/`（`BloomNode`/`GTAONode`/`SSRNode`/`FSR1Node`/`ReprojectedBeautyNode`/`DenoiseNode`、BRDF/lights/envmap/PMREM GLSL 等），防 `temp/` 清理丢底本。参考 checkout 只读 pin 在 `3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2`，pin 记录 `apps/nyc-m36/ref-pin.json`。
  - 离线打包器实际路径 `tools/nyc-v2/pack-nyc-v2.mjs` + `tools/nyc-v2/bdf.cjs`：采用自描述大端 **BDF1** 容器（magic `BDF1` + tag 0–10：null/bool/int32/f64/UTF/Array/Object/Vector.int/f32 精确 Vector.Number/f64 Vector.Number）+ zlib `.binz`；Node `decodeBDF` 全量回读 6 个 BDF 容器零尾随字节；AS3 读取器 `src/city/BdfReader.as` 原生端到端冒烟 `SMOKE_BDF_PASS`（本批同时用 `byteOrder` 与只读方式核验）。产物含 `geo-v2.binz`、`towers-v2.binz`、`buildings-v2.binz`（37,353）、`trees-v2.binz`（70,680 棵 `[x,z]` 扁平坐标共 141,360 数）、`park-v2`（LiDAR 46,690 顶点/92,608 三角形等）、`config-v2.binz`、`people-nyp1.binz`（NYP1 小端容器 8,083,716 B，32 模型 × 3 LOD，男女各 9 clips，Rocketbox + rocketbox-threejs MIT）、Barlow 4 TTF + `OFL.txt` + `people-LICENSE`。`manifest-v2.json` **75 个文件** sha256 与 `apps/nyc-m36/assets/nyc/v2/`（gitignored staging）**75/75 完全一致**。
  - 贴图全集烘焙实际路径 `tools/nyc-v2/bake-all-textures.cjs`：关键修正——**不能只看材质浅属性**（TSL `Fn` 闭包内的 `texture()` 贴图会漏掉），必须枚举 `renderer._textures._tracked` 的 `WeakRef.deref()` 并与全材质遍历取并集；跳过运行时 RT/depth/已单独无损导出的 2 张高度阴影 R16F 图与 1 个 3D 光体后得到 **31 张**（`tex/catalog.json`）：14 张 Canvas PNG（除 `t13` 码头牌 4 行文字抗锯齿 `maxDiff=1` 外全部 `maxDiff=0`）、DataTexture `.bytes.z`（含 `DFG_LUT` 16×16 RG16F `fmt=1030/type=1016`、水波 IFFT 256² RGBA16F 带 9 级自定义 mip、地面 asphalt/concrete/crack 斜率色调图、树图集/法线、landUse/zone、公园 cover 双图）与橱窗 `DataArrayTexture` **512×256×40** sRGB。导出分块用 **1 MB 原始字节/块** CDP 拉取（3 MB 块会触发 CDP 返回超时）。`t23` 水波贴图 `image.data` 与 `mipmap[0]` 重复，GPU mip0 必须从 `mipChain[0].byteOffset = 524288` 读取。
  - 语义别名表 `tools/nyc-v2/build-tex-aliases.cjs` → `tex/aliases.json`（28 个稳定语义名，并登记进 manifest）：用内容 **FNV-1a** 对拍精确区分同尺寸纹理（`asphalt=t16`、`concrete=t18`、`crack=t29`、公园 cover 层 0 `t25`（road/path/dirt/rock）/ 层 1 `t26`（plaza/meadow/wood/court）），公园 UV 给出数值线性式（`u=0.8211287753+0.0009647853*x`、`v=1.3384952996+0.0002434867*z`）并注明其通道为 **SDF 有符号距离编码**（`d=(texel-0.5)*6` m、阈值 0.5、非简单覆盖率）；橱窗 40 层布局（walls 0..15、window 16..31、floor 32..39 每层上下半各装一对 trade）与 `STOREFRONTS`（`tex/module-data.json`）已写明；早期 13 张预览清单 `tex/identity.json`、`data-arrays.json` 在 manifest 标 `deprecatedSupersededBy` 防误读。
  - **Web 大资源按需加载（编译器阶段 515 / `as3compiler` v0.4.497）**：`app:/assets/...` 保持 MEMFS 不变；显式 `"./assets/..."` 在 `__EMSCRIPTEN__` 下走浏览器 `fetch()`（`URLLoader` C 分支守卫，`native` 生成 C 条件逐字不变）；`air-app.ts` 支持描述符旁 `preload-excludes.txt` 展开宿主+虚拟 `/**` 排除进 `preload-excludes`；`tools/build-web.cjs` 同步 staging 复制与构建后镜像到 `index.html` 旁目录。顺带根修 Web `as_app_dir()` 返回 `"."` 导致 `new File("app:/...")` 抛 `#2004`（Web 现返回 `"/"`）。浏览器真实冒烟（`as3compiler/temp/b33-web-smoke/run-web-smoke.cjs`）：2,000,123 B 资源排除后 `.data` 仅 51 B，`app:/assets/keep/keep.bin` 正常，`./assets/big/payload.bin` HTTP fetch 长度与校验和精确一致（`WEB_ASSET_SMOKE_PASS`）。nyc-m36 已加 `preload-excludes.txt` 排除 `assets/nyc/v2`。
  - A/B 台架与基线：`tools/nyc-v2/ab-server.cjs`（磁盘零修改，内存 hook 注入 `window.__ab` 并指向本地 `three-cdn-cache`；`applyShot` 支持固定 `pos/lookPos/fov/near/look/entity`、`setDynamic(false)` 隐藏移动车人但保留信号灯/街具/灯光组）+ `ab-shot.cjs`（`--side ref` 与新增 `--side ours`，逐机位日志与最多 3 次非纯色重试）+ `ab-metrics.cjs`（纯 Node PNG/BMP、MAE/RMSE/PSNR（MAE=0 时编码 99 避免 Infinity）/8×8 luma SSIM/四象限 ROI/非纯色检查、并排图）。参考 24 张基准图已生成并核验：`temp/nyc-v2/ref-baselines/` 下 **16 张 `?msaa=0`（参考原生 `samples=0` 分支）+ 8 张默认 4×MSAA（`samples=4`）**，全部 1440×900、DPR=1、`nonFlatOk=true`；机位固化于 `tools/nyc-v2/ab-baselines.json`（A01–A16 + `msaa4Ids` 8 个）。
  - 我方 native A/B 入口：`NycM36.as` 启动读 `<exe目录>/NycM36Ab.json`（存在时启用）→ 钉死 `pos/lookPos/fov/near`、`LightPresets` 同名预设，隐藏 HUD、不建右侧 `NycPanelView`，隐藏移动车人并冻结更新，app 内 `stage.nativeWindow.width/height=974/637` 精确产生物理 1440×900 客户区（960×600 逻辑 @1.5× DPI），第 `ASC_GPU_DUMP_AT` 帧回读。**Web 端我方 `LoaderInfo.parameters.ab` 入口尚未接**（M2/M3 首跑 Web A/B 前在批 36/47 补上，不静默记成已完成）。
  - 起点评分报告已入库 [`docs/ab-starting-score.md`](ab-starting-score.md)：16 机位当前旧前向渲染器对参考 `msaa=0` 基线，起点均值 **MAE 56.727、PSNR 11.429 dB、SSIM 0.3210**（旧材质/旧光照/无延迟管线下的预期起点，午夜机位因旧 `applyLightState` 不刷新天空穹顶贴图等差异显著）。批 33 总自验 `node tools/nyc-v2/selftest.cjs --require-ours` **472 项断言全过**。编译器全量回归（`as3compiler`）示例 366 绿 / 2 环境红（`video-headless` 为并行测试 `.exe` 被锁 `permission denied`、`move-to-trash` 宿主状态）、单元 432 绿 / 3 红（`Yuv420HostManifest`/`StringAccumulator` 既有环境红 + 并行会话未提交 `test/examples.ts` 改动引起的 `AudioPlayer` 钉红；`test/unit/build.ts` `build/` 组唯一红为已知 `Yuv420HostManifest`，`WebAssetDelivery` 通过）。
- **批次 34（✅ 已完成，2027-01-01）：引擎原生通道补丁 E-G1/E-G2/E-G3 + MRT 大数组与 texelFetch 工具链验证（编译器阶段 516 / v0.4.498）**
  - 完成 §5.2 的 `mipLevel`、`S3D_MAX_NATIVE_TARGETS` 64 与 LRU 淘汰、`uploadTextureRegion` 原位更新，以及三个后端小改的单测（含 D3D12 mip barrier 与 WebGL2 FBO complete 验证）。
  - 写一个最小 native 探针示例（`examples/native/` 或复用现有 native-shader 示例目录风格）：验证 ① 6 个 `layout(location=0..5) out vec4` MRT 经 GLSL ES 3.00 → SPIRV-Cross → HLSL 在 D3D12 编译链接并能被 `setRenderTargets` 绑齐；② `uniform` 块内大数组（如 `mat4 m[64]` 或 `vec4 v[256]`）经 `setUniformBlock` 上传后索引正确（std140 步长验证！mat4 每行 16 B 连续、vec4 数组步长 16 B，但 `float`/`vec2` 数组步长也是 16 B 的坑要在注释写明并测试）；③ 顶点着色器内 `texelFetch`（采样 `rgba32f` 纹理不依赖 filter）在 D3D12 与 WebGL2 都能跑通（骨骼纹理路线可行性的最终实证）；④ `D3DCOMPILE_FP_CONTRACT_OFF` 是否传给了 `d3dcompiler`（查 `stage3d_d3d.cc` `s3d_compile_stage`，若未传，评估是否作为 native shader 语义保真旗标补上——与 C 侧 `-ffp-contract=off` 一致）。
  - 全量 `node test.ts` 一次存日志，升 patch 版本与文档（`docs/zh-cn|en/native-shader.md` 同步 `setRenderTargets` mip 参数与新方法）。
  - **实际完成与实测证据**：
    - `as3compiler`（阶段 516 / v0.4.498）：`Context3DNative.setRenderTargets(colors, depth = null, mipLevel = 0)`（旧 1/2 参生成 C 传字面量 `0`）与 `Context3DNative.uploadTextureRegion(tex, x, y, w, h, data, offset = 0)`；`unit: native-shader/mip-region` 新增钉、`stage3d/mrt-attachments` 旧钉同步；`native-shader`/`stage3d` 局部单测 **114/114 pass**，全量 `node test.ts`（带 `temp/toolshim` + LLVM PATH）examples **368 pass / 0 fail / 5 skip**，unit 434 pass / 2 既有并行红（`Yuv420HostManifest`、`StringAccumulator`），日志 `as3compiler/temp/b34-full-test.log`。
    - 运行时 GPU 探针 `asaot3d/probes/native-mip-region/`（`run.mjs` D3D12 + `run-web.mjs` emcc + 真实 Chrome WebGL2，自带 WebGL2 `createFramebuffer`/`deleteFramebuffer` 注入钩子）：
      - **D3D12**：39 项全 PASS（mip 0..4 写入与 `textureLod` 读取互不覆盖、2 参默认写 mip 0、`uploadTextureRegion` 带 `offset=16` 精确只改 4×4 中心 2×2、重写 mip 3 不影响 mip 0、`rgbaHalfFloat` 原位上传后仍可渲染、64/128 目标切换全幅 viewport、5 类 `#2004` 拒绝路径、32 组 color+depth 交替 32 帧颜色各自正确、**6 路 MRT** `location=0..5` SPIRV-Cross HLSL 编译与读取全对、`std140` `vec4[8]` 与 **`mat4[4]` 64B 矩阵/16B 列步长（带错位干扰位）** 精确、骨骼纹理骨架槽经 `uploadTextureRegion` 局部 2×2 更新后 VS `texelFetch` 行列排布精确且未改骨骼不变、`D3DCOMPILE_FP_CONTRACT_OFF` 源码钉）。
      - **WebGL2 浏览器实测**：15 项全 PASS，无未捕获异常；E-G1 **32 组目标集交替 32 帧 `dCreate=0, dDel=0` 精确零增长**，随后 **80 组（>64 池）连续绑定触发 LRU 淘汰**（`create` 40→154、`delete` 0→89）而 80 张纹理回读颜色全部精确；E-G2/G3/G5 与 `mat4[4]` std140 步长同样全过。
    - 排坑记录：`drawToBitmapData` 回读的始终是 backbuffer（回读离屏 RT 要先采样画回 backbuffer 再 `setBackBuffer()`，本批探针已按此核验）；uniform block 声明必须显式写 `layout(std140)`（GLSL ES 默认 `shared` 布局不保证 64B 矩阵数组步长）。

- **批次 35（✅ 已完成，2027-01-01）：公共 GLSL 函数库 + 高度表 / 噪声表 / 水波 IFFT 贴图 / PMREM 环境链**
  - `src/city/NycShaderLib.as`（LF/CRLF 按目录规范定好，保持一致）：包含 `mulberry32`/`prand`（含 `Math.sin(x*12.9898 + ...)*43758.5453` 精度行为说明——GLSL `sin` 对大数参数与 JS 双精度差很大！参考 `tsl-materials.js` 行 100 专门用「wrap 到 `[0,1024)` + Dave Hoskins hash 无 sin」规避 GPU `sin` 精度差，**务必移植它自己的 `hash` 函数而不是拿 AS3 的 `Math.sin` 近似**）、256×256 四通道随机晶格噪声表（用参考同一 PRNG 种子离线生成并导出 RGBA8/RGBA16F PNG/二进制，采样规则按行 108–160 的 texture table 插值写法）、`tableNoiseFine` / `bumpNormal` / GGX 微斜率方差扩粗糙度（行 193 公式）、`packNormalOct/unpackNormalOct`、深度还原与线性化（§3.3，单测钉 3 个平面距离误差）。
  - 城市高度图：按 `city-light.js` `createHeightMap` 规则（`CELL=4` m，过滤 `maxY>4 && !open && minY<=1` 的 colliders，bounds 外扩 200 m，多边形 ring 点包含扫描栅格化取最高 y——离线 Node 或运行时 CPU 一次性算好，用批 34 `uploadTextureRegion` 上传到 `R32F` 纹理；把栅格化后的 Float32 数组与 Node 参考 `createHeightMap` 输出抽样比对相等）。
  - 水波 IFFT 贴图（`tsl-materials.js` 行 3107–3190，`fft2DInverse`）：在离线 Node 里直接复用参考同段 JS 跑 `fft2DInverse` 生成 RGBA 半浮点高度/斜率/斜率方差贴图，导出二进制或 float16 raw 文件，上传 RGBA16F 并用 GPU/离线 float box filter 生成完整 mip 链（均值斜率与均方斜率都要正确，LEAN 映射防远景水面闪烁）。
  - PMREM 环境图管线：按 `PMREMUtils.js`（`roughnessToMip`、`ggxIntegration` 等）与 `PMREMNode.js` 生成 2D 预滤波环境图（`RGBA16F` + mip 链，`mipmapped=true`），输入为批 37 大气天空全屏 pass 渲染的天穹环境图（本批先用固定 `TIME_PRESETS` 天顶/地平线渐变占位测试 PMREM 采样 LOD 正确性，批 37 换正式大气天空，标注中间状态不算降级交付）。
  - **里程碑 M1 硬门**：离线资产包在 native 和 web 都能加载解析（打印各 section 记录数与 manifest 完全一致）；E-G1..G3 单元测试全过；Web 包重编 `verify-web.cjs` PASS。

  - **批次 35 完成记录与实测证据**（对照源码实际为 `tsl-materials.js` 的 wrap 后 `sin` hash `hash2D`，非规划注中猜测的 Dave Hoskins 无 sin hash；`hashWrapped`/`hash2D` 均按源码逐字进 GLSL）：
    - **离线烘焙 `tools/nyc-v2/bake-lib-tables.cjs`**：产物在 `assets/nyc/v2/tables/`（`build-web` 打包时镜像进 app `assets/`，`.gitignore` 的 `apps/*/assets` 不入库），同时双写到 app 镜像用于 native `file:///` 直读。全部经参考运行时逐值交叉核验并写入 `tables-manifest.json.crossChecks`：
      - `heightmap.f32.z`：直接从参考运行时 `h.heightMap.data` 拉取的精确 `Float32` 高度表（`1248×3501`，`minX=-2242, minZ=-7316, cell=4`，row 0 = minZ），非几何近似重算；与批 33 `light/heightmap.r16f.z` **4,369,248 / 4,369,248 格 100% 全等**（非零格 980,017）。
      - `noise-table.rgba16f.mips.z`：256→1 共 9 级自定义 mip。存 **RGBA16F 的 0..255 整数**（GLSL 乘 `1/255`），彻底避开 `bgra` 在 D3D `BGRA8` 与 Web `RGBA8` 的通道序差异；mip 0 的 262,144 字节与参考 PRNG 及 `t24` level 0 **100% 字节全等**。水波 `water-wave.rgba16f.mips.z` 逐字移植 `fft2DInverse` 与频谱/LEAN 公式并用 three 原版截断式 `toHalfFloat` 生成 9 级 mip，与 `t23` 全链 **349,524 / 349,524 半浮点字 100% 全等（ULP=0）**，LEAN B 通道方差实测均值 0.9996（≈1）。
      - `dfg-lut.rg16f.z`：16×16 RG16F（1024 B），与 three r188 `DATA` 常量及批 33 `t20` **1024 / 1024 字节全等**；`sampleDfgLut` 坐标 `(roughness, dotNV)`。
      - PMREM：4 套真实预设 IBL（`env/ibl-{golden,midday,twilight,midnight}.rgba16f.z`，批 33 已烘）+ 本批合成解析图集 `pmrem-synth.rgba16f.z`，均为 **1024×512 RGBA16F、4×4 片（每片 256×128，片 `k` = `roughness k/15`，row 0 = 天顶 `t=0`）**。`pmremTruth` 记录参考 `pmremTexture` 240 个 GPU 真值点（120 个精确 `k/15` 片粗糙度 + 120 个跨片粗糙度 × 20 个方向）。采样接口 `samplePmremAtlas` 用手动经纬度双线性（经度片内 wrap、纬度片内 clamp 绝不跨片渗色）+ 相邻粗糙度片线性混合，不依赖硬件 cubemap/PMREM mip 差异，并提供 PMREMUtils 原公式 `roughnessToMip(r,maxLod)=maxLod*r*(2-r)` 供 mip 链用户；修复了正天顶 `d.xz=(0,0)` 处 GLSL `atan(0,0)` 未定义产生 NaN 的极值点（水平投影退化保护）。
    - **运行时 `src/city/NycTables.as`**：并发 `URLLoader` 拉取 manifest 与 6 张 `.z` 表（Web 端 `./assets/...` 走浏览器 `fetch`，native 走文件），`ByteArray.uncompress()`（LE）后统一用批 34 `uploadTextureRegion` 写 level 0；自定义多级 mip 1..8 通过「暂存纹理 level 0 区域上传 → `setRenderTargets([dst], null, lv)` + `texelFetch` 原样拷贝 pass」逐级写入目标子资源（行序/方向已实测两后端一致），结束后还原 backbuffer 且不长期持有解压缓冲（`keepRaw=false` 默认释放）。
    - **公共库 `src/city/NycShaderLib.as`**（CRLF）：`COMMON`（常量、`nycSmoothDown` 规避 GLSL ES `smoothstep(e0,e1)` 在 `e0>=e1` 未定义、`hashWrapped`/`hash2D`、`tableCell`/`tableNoise`/`tableNoiseFine`/`tableNoiseFiltered`、Mikkelsen `bumpNormal`、`groundTile`（`SLOPE_RANGE=1.5`）/`slopedNormal`/`widenedRoughness`、`crackCover`/`lineAA`/`gridLine`/`filteredPulse`/`boxCoverage`、three r188 `packNormalOct`/`unpackNormalOct`、`isBgDepth`/`viewPosFromDepth{WebGL,D3D}`/`linearDist{WebGL,D3D}`/`lookupHeightMap`），`ENV_BRDF`（`sampleDfgLut`/`environmentBRDF`/r188 `computeMultiscattering`），`PMREM_ATLAS`，组合入口 `commonWithEnv()`/`all()`。
    - **采样契约实测钉**（探针中复验）：上传数据第 0 行对应纹理 `v=0`；`textureLod` 显式读非 0 mip 的采样器必须配 `MIPNEAREST`/`MIPLINEAR`（`MIPNONE` 在 D3D 把 `MaxLOD` 夹到 0），`texelFetch` 不受滤色影响但要求纹理在 GL 下 complete（本批后端已修）。
    - **双端真机探针 `probes/nyc-tables/`**（同一份 `TablesProbe.as`：D3D12 经 `file:///` `URLLoader`，WebGL2 经 `./assets/` HTTP fetch + `ByteArray.uncompress` + emcc Chrome CDP；浮点精度断言统一编码 `min(err/tol,1)*200` 进 backbuffer R 通道并以 `R<200` 判定，杜绝 8 位回读截断假绿）：
      - **D3D12 与 WebGL2 均 18 / 18 PASS（fail=0）且实测数值两后端逐位一致**：八面体法线 26 方向（含 -Z 极点与近极点）往返误差 `< 1e-3`（编码值 0）；`tableCell` 8 格（含负索引与 wrap）PRNG 字节精确；`tableNoiseFine` 5 点 `< 1e-3`、`tableNoise` 硬件 LINEAR 双线性 5 点 `< 0.003`；噪声/水波多级 mip（1/3/4/5/8 共 7 组 `texelFetch`）与 CPU 半浮点解码误差 `< 0.002`（编码 0）；`textureLod` 显式 mip 2 + `MIPNEAREST` 未被夹到 mip 0（编码 0）；`lookupHeightMap` 8 个世界坐标（含界外 0）误差 `< 5 mm`；DFG 双线性 `< 0.01`；`computeMultiscattering` 5 组介质/金属/掠射与参考公式误差 **`< 1e-4`**（编码 0）；10/100/500 m 平面深度还原与线性距离在 D3D `(1,0)` 与 WebGL `(2,-1)` 两种 NDC 约定下均 `< 0.05 m`（实测编码 26，即约 6.5 mm，含 CPU float32 矩阵逆精度）；合成 PMREM 图集 40 个方向/粗糙度点（含接缝 wrap、极点、非整片粗糙度）误差 `< 0.004`（worst enc=1）；**真实 `golden` IBL 对参考 `pmremTexture` 240 真值点**：精确片（120 点）Reinhard 空间 meanErr **0.00156** / maxChErr **0.02137**，跨片粗糙度（120 点）meanErr **0.00154** / maxChErr **0.01874**（远低于预设阈值 0.002/0.03 与 0.03）。
    - **顺带根修两个 WebGL2 原生后端缺陷**（`as3compiler` v0.4.499，非 demo 绕行）：① 非数组 uniform 收到 4 词填充载荷时 `s3d_apply_native_uniforms` 误以 `staged/comps` 为 `glUniform*fv` 元素个数，触发 WebGL `INVALID_OPERATION` 静默不改 uniform（D3D12 按槽位 memcpy 所以被掩盖）——改非数组恒 1、数组按 `nativeSize` 夹紧；② WebGL `s3d_set_tex_params` 把 `MIPNEAREST` 恒设为 `NEAREST_MIPMAP_NEAREST` 且不处理单 mip 纹理完整性，导致只有 level 0 的纹理配 `MIPNEAREST` 在 WebGL2 下 texture incomplete 采样全黑（`texelFetch` 同黑）——新增 `s3d_set_native_tex_params` 按 `rtTex` mip 数回落非 mipmap 滤色并显式管 `MAX_LOD`。新增单测 `native-shader/uniform-width`、`native-shader/web-sampler-mip`（`native-shader/` 局部 10/10 绿）；批 34 探针复跑无回退（D3D12 39/39、WebGL2 15/15 + 5 驱动 OK）。
    - **里程碑 M1 硬门复核**：E-G1..G3 单元测试与双端探针全过；`node tools/build-web.cjs --only nyc-m36` 重编 **17.38 MB** ok，`node tools/verify-web.cjs --only nyc-m36` **1/1 PASS**（日志 `temp/b35-build-web-nyc.log`、`temp/b35-verify-web-nyc.log`）；`node tools/nyc-v2/selftest.cjs --require-ours` **472/472 PASS**。编译器全量 `node test.ts`（带 `toolshim`+LLVM PATH）examples **368 pass / 0 fail / 5 skip**，unit **436 pass / 2 既有并行红**（`Yuv420HostManifest`、`StringAccumulator`，日志 `as3compiler/temp/b35-full-test.log`）。

### M2 延迟渲染与光影管线（批次 36–40）

- **批次 36（✅ 已完成，2027-01-01；引擎 `NycDeferred` + 编译器 v0.4.500 后端根修）：G-buffer 6 MRT + 延迟光照（参考 `samples<=1` 分支等价）+ 共享深度 Forward**
  - 建通用层 `seam/asaot/three/DeferredPipeline.as`（RT 池、`FullscreenPass`、`UboWriter`（预分配 ByteArray 复用、`position` 复位、按 std140 偏移写 `writeFloat`/`writeBytes`，带 endian 处理 `endian = Endian.LITTLE_ENDIAN`））+ 业务层 `src/city/NycDeferred.as`。
  - 写 3 个标准 G-buffer 测试材质（墙面 PBR、幕墙 PBR、自发光）验证 MRT 输出布局、oct 法线、`sqrt(albedo)`、`gloss.r = 1-roughness` 与 `1/255` 金属度下限、`velocity.a = AO`；把建筑主体（`CityBuilder` 楼壳与屋顶）切换为 G-buffer 材质，车/树/地面/玻璃暂留 forward 叠层（用现有材质改线性 HDR 输出，临时状态在批 41–47 逐域替换，批内 README 明确哪些已进 G-buffer 哪些还在 forward）。
  - `DeferredLighting` 全屏 FS：按 §3.2 还原 `color/roughness/metalness/normal/ao/emissive/viewPos/viewDir/worldPos`，实现 GGX `BRDF_GGX` + `EnvironmentBRDF`（`dfgLUT` + `computeMultiscattering`）+ `HemisphereLight` + 天光/太阳（本批太阳阴影先接现有 2048 阴影或 PCF 2×2 过渡，批 38 换两级联 PCSS——属管线内替换步骤，不算永久遗留）+ 空气透视雾公式（§4）。天空像素 `alpha=0` 输出 0，背景 pass 全屏拷贝到 `scenePass` 颜色 RT（不 clear depth、共享 `depthTex` 做 depthTest），画 forward 物体。
  - 最终后期本批先用**简化直通显示（仅 tonemap 预览）**确认 deferred 光路通，批 37 立刻换正式 PostProcessing + FSR1（正式交付在每批末以可运行截图为准，不让简化预览跨两批留存）。
  - **验收**：6 个 G-buffer 附件各 dump 一张伪彩图人工核对；对参考 `samples=1` 在 S2 `fifthAve` 机位对拍 BRDF/材质基础数值（灰卡材质测试场景）；检查无 feedback loop 警告与 D3D12 debug error。
  - **批次 36 完成记录与实测证据**（实际落地结构与原规划的一处显式调整：只新增一个消费方时不做投机抽象，RT/全屏 pass/材质/G-buffer/光照/Forward 全部收敛在 `src/city/NycDeferred.as` 内聚实现，未单独拆 `seam/.../DeferredPipeline.as`；引擎侧公共增量只有 `NativeShaderRenderer.setDrawCamera(camera)`，供离屏 `drawNative` 的 auto uniform `modelViewMatrix` 等使用调用方相机而非主相机）：
    - **G-buffer 6 MRT 与参考 `createGBufferMRT` 逐字段一致**（`NycDeferred.GBUFFER_FS` + `FS_GB_CLEAR`）：0 `gOut`=`(emissive, 1)`（`rgbaHalfFloat`），1 `gNormal`=`oct(normalView)`（`rg16f`），2 `gVelocity`=`(0, 0, -vViewPos.z, AO=1)`（`rgbaHalfFloat`，`.z` 存正的米制视深），3 `gSurface`=`(sqrt(albedo), 0)`（`bgra`，清屏全附件 `a=1` 且首附件清 0，故覆盖 `coverage = 1 - surface.a`，与参考 `forMaterial` 的「alpha=1 处无需打光」注释完全对应），4 `gGloss`=`(1-rough, metal>0?max(metal,1/255):0)`（`bgra` 保持 RGBA8 8bit 量化），5 `gNormalSq`=`dot(oct,oct)*0.5`（`r8`）。光照端从共享 `depth32f` 经 `viewPosFromDepthZ(vUV, d, uProjInv, uNdcZ)` 还原米制视深与 `viewDir`，实现 r188 GGX + `sampleDfgLut`/`computeMultiscattering` 多次散射 + `NycShaderLib.PMREM_ATLAS` IBL + 半球光 + 太阳直射与高度气雾/HG `g=0.7` + 现有阴影 PCF；`gNormal`/`gGloss`/`gSurface` 用 `NEAREST` 采样防跨物插值。
    - **两后端统一像素方向与光栅口径**：① 实测 `Context3DNative` 离屏 RT 被 `textureLod` 采样时 **D3D12 与 WebGL2 都是 `v=0` 对应首行**，而全屏大三角 `vUV` 是自底向上 NDC 坐标，因此 G-buffer 光照 / Forward 拷贝 / present 统一 `suv = (vUV.x, 1-vUV.y)`（`uUVFlip` 恒 1），而深度重建 `viewPosFromDepthZ` 的 NDC `y` 仍需与纹理 UV 区分（探针重雾像素在 D3D12 与 WebGL2 都得到同一 hex `0x531c11`，证明双端位置/距离一致）；② 本引擎 Stage3D 光栅正面为 CW 而 three.js 几何为 CCW，G-buffer/Forward 的 cull 一律调用引擎权威 `AGALRenderer.cullingFor(side)`（FrontSide→`"front"`、BackSide→`"back"`、DoubleSide→`"none"`），清屏与全屏 pass 恒 `setCulling("none")` + `setDepthTest(false,"always")` 且**不写深度**（修前 `gbClearMat` 写深度把共享深度清成 z=0 导致全城被挡）。
    - **分类与开关**：镜像 `ShaderMaterial` 且具 `uRoughness`/`uHasMap`/`uColor`、不透明且 `depthWrite` 者进 G-buffer；地面/沥青/树/水/岛层等按材质或网格名及无这些 uniform、透明、`userData.shadowProxy/occlusionQuery` 者进 Forward（Forward 按 `renderOrder`+视距排序，用源材质或 unlit 回退材质叠加在已拷 `lightingColor` 的 `sceneColor` 上、共享 `depthTex` 只测不写/按源 `depthWrite`）。开关：`F8` 键边沿切换 `deferredEnabled`；A/B 配置 `NycM36Ab.json` 支持 `"deferred":false`（`NycTables` 未加载完成前自动回退旧前向，`onCityData` 内初始化与每帧 `render` 均有 try/catch 保护，不会静默中断城市后续加载）。
    - **顺带根修两个 D3D12 原生后端缺陷**（`as3compiler` v0.4.500，非 demo 绕行）：① `s3d_write_srv` 对深度纹理直接拿 DSV 格式（`D32_FLOAT` 等）建 SRV 报 `E_INVALIDARG` 致深度 SRV 为空，现对 `isDepth` 资源覆写为兼容的 `R32_FLOAT`/`R16_UNORM`/`R24_UNORM_X8_TYPELESS`；② native `setRenderTargets`（MRT）下 `clear()` 只清第 0 路附件（其余 5 路在天空像素残留 `surface.a` 不清为 1），现对全部 `nativeColors[0..nativeNColor-1]` 在 `drawMip` 逐一 `ClearRenderTargetView`。单测 `native-shader/depth-srv-mrt-clear` 新增，`native-shader` 组 11/11 全绿；全量 `node test.ts` 无 `native-shader` 失败（仅既有 `StringAccumulator` 等并行红项，日志 `as3compiler/temp/b36-full-test.log`）。
    - **双端 GPU 探针与回归证据**（新探针 `probes/nyc-deferred/`，native `--air-app` D3D12 与 emcc wasm Chrome WebGL2 双端）**22/22 全过**（6 个 MRT 附件全部显式回读断言：sqrt(albedo) 还原 albedo、`oct` 法线解码、`roughness`/`gloss`、`-viewZ=10.98` vs 期望 11、AO=1、`gNormalSq≈0`、天空清屏 alpha=1 且光照=0；CPU r188 公式对照线性光照误差 <0.05；共享 `depth32f` 对被挡 Forward 绿面正确遮挡、未覆盖区青色 Forward 正常叠加；PMREM IBL 开关改变结果；重雾颜色与线性 `present` 非平坦回读）。既有探针回归：`native-mip-region` native 39/39 与 Web 全过、`nyc-tables` native 18/18 与 Web 18/18 全过。
    - **Web 端到端实测**：`build-web.cjs --only nyc-m36` 构建 17.60 MB（`site/nyc-m36/assets/nyc/v2/tables` 与 `env` 均随包落盘），`verify-web.cjs --only nyc-m36` **PASS**（0 页面错误，日志 `[NycDeferred] NycTables ready`、`[NycDeferred] ACTIVE: 6-MRT G-buffer ...`、`first frame stats: size=944x527` = `round(1258x702*0.75)`、`driver=WebGL2 (Stage3D)`，截图 `temp/web-shots/nyc-m36.png` 延迟街景 + Forward 车辆/行人/路障 + HUD/小地图正常合成）。
    - **Native 全城 A/B 与帧间隔实测**：8 机位 `ASC_GPU_DUMP_AT=150`、`msaa=0` 预热、隐藏移动车人（输出 `temp/nyc-v2/b36-deferred-final/`）。相对批 33 前向起点评分：

| 机位 | 前向起点 MAE / SSIM / PSNR | 批 36 延迟 MAE / SSIM / PSNR | 变化说明 |
|---|---|---|---|
| A01 | 45.612 / 0.3207 / 13.11 | 59.618 / 0.3060 / 10.76 | 过渡色彩空间与旧楼壳材质未换，MAE 暂升 |
| A03 | 63.444 / 0.2061 / 10.28 | 53.525 / 0.2392 / 10.69 | MAE -9.92、SSIM +0.033 |
| A05 | 68.867 / 0.1408 / 9.91 | 83.909 / 0.1663 / 8.13 | SSIM +0.025，夜间亮窗/立面待批 41–42 |
| A06 | 59.595 / 0.3877 / 11.35 | 75.921 / 0.3938 / 9.64 | SSIM 微升 |
| A07 | 70.139 / 0.2212 / 9.83 | 65.756 / 0.2509 / 9.96 | MAE -4.38、SSIM +0.030 |
| A08 | 60.318 / 0.4992 / 11.56 | 41.200 / 0.5735 / 13.92 | MAE -19.12、SSIM +0.074、PSNR +2.37 |
| A10 | 46.360 / 0.3064 / 13.16 | 72.044 / 0.2944 / 9.97 | 过渡色彩/旧地面材质，待批 37/43 |
| A16 | 66.242 / 0.2483 / 10.44 | 55.597 / 0.2923 / 11.70 | MAE -10.65、SSIM +0.044 |

      - 稳定性与耗时：8 机位中 7 个第 1 次尝试即成功（每次约 6.9–9.8 s 到第 150 帧），A16 有 1 次 `BMP dump timeout`（>120 s）后重试 7.2 s 通过（约 1/9 的低频窗口首跑停顿，重试即过；登记到批 52 性能/启动项跟踪）。稳态帧间隔实测（`pos=[0,6.5,-20]` golden、frame 12→120 共 108 帧）：延迟开启 **16.7 ms/帧（约 60 fps，vsync 锁帧）** vs 同 exe 关延迟前向 **17.6 ms/帧（约 57 fps）**（注：每帧旧阴影/平面反射/探针与 G-buffer 并行在跑，未做 G-buffer 合并，批 38/40/52 收口）。截图中的部分白壳/黑板在旧前向基线 `temp/nyc-v2/starting-baseline/` 同样存在，属旧立面资产问题（批 41–44），非批 36 深度错位（探针已证位置与深度遮挡一致）。
    - **批 36 显式登记的过渡项与未做项（不静默降级，各有归属批次）**：
      1. **过渡色彩空间（批 37 已收口关闭）**：批 37 已把延迟光照与 Forward 统一为 linear HDR 并接入正式 `NycPost`（测光/Bloom/LOOKS/AgX/sRGB）+ FSR1，下方 `linearDebug`/`opts.linear` 仅保留作探针直通出口。原批 36 过渡态描述：当时为验证光路，`CityNative` Forward 与延迟光照都直接输出 tone-mapped sRGB 再在线性缓冲合成（present 线性放大）；`linearDebug=true` 或 `opts.linear=true` 已支持输出未 tonemap 的 raw linear。批 37 统一改为 linear HDR `sceneColor` + 大气 SkyMesh/背景 + PMREM 按当前预设 + 自动曝光/LOOKS/Bloom/AgX/sRGB + FSR1，本过渡态不跨批 37 留存。
      2. **`gVelocity.xy` 恒 0 与材质 AO 恒 1（批 39 / 批 40 收口）**：本批 `velocity.xy` 未写相机运动矢量（上一帧 VP 未传入），`velocity.a` 与材质 AO 暂写 1；GTAO（批 39）、SSR `ReprojectedBeauty`（批 40）接入时补齐运动矢量与 AO，延迟光照 shader 已预留 `emissionOcclusion.a`/`ao` 通道读取（`velocity.xy` 与 `velocityViewZ` 已于批 40 写入真实值，见批 40 完成记录）。
      3. **阴影仍是单张 `CityShadow` 2048² PCF（批 38 收口）**：两级联 PCSS、`shade` 城市高度图远景阴影、`shadowStandIn` 代理 caster 与颜色空间中的阴影 tint 均归批 38；本批透射率只接现有 `_shadow.map/matrix`。天空像素延迟光照输出 `(0,0,0)` 由 Forward 背景/旧天穹覆盖，大气物理天空与预设 PMREM 链归批 37；`street-light` 街谷反弹/天光体与时代广场屏幕光体归批 39；SSR 归批 40。
      4. **立面法线贴图与材质 LOD 未进 G-buffer（批 41–43 收口）**：`gNormal` 当前是几何视空间法线（法线贴图 `normalTexture` 扰动留批 42 立面材质统一处理）；约半数旧 `ShaderMaterial` 立面/地面仍在 Forward 且继续用旧 `CityNative` 材质（白壳/亮窗 tile 观感未变），批 41 公共立面材质底座 + 编译缓存、批 42 五种立面材质、批 43 地面 PBR/积水/橱窗/广告牌逐域切进 G-buffer 并关闭旧 §4 项。

- **批次 37（✅ 已完成，2027-01-01；`NycSky` + `NycPost` + 预设 PMREM 交叉淡化 + 双端探针 21/21）：大气天空 + PMREM 接入 + 完整 PostProcessing（自动曝光/LOOKS/Bloom/AgX/sRGB）+ FSR1 + Shader 预热**
  - 移植 `lighting.js` 大气天空着色与 `TIME_PRESETS`（以 `3c90d3d` 源码重新逐值核对替换批 22 旧 `LightPresets`）：天穹作为 forward 最后背景或 `DeferredBackground` 采样 `skyRadiance(dir)` 函数（世界方向由相机逆旋转矩阵与 NDC 计算，含太阳盘/光晕、日月切换与 `skyExposure`）；每次时段或相机大幅变化时更新 PMREM 预滤波环境图（参考 PMREM 更新频率按 `lighting.js` 源码照抄，不自行改低频率）。
  - 完成 §4 的自动曝光 1×1 ping-pong、`LOOKS` 四档与 2 s `t²(3-2t)` 过渡、5 级 Bloom（base scale `0.35` 物理像素，半径 `0.40`、`smoothWidth=0.30`、5 级 `bloomFactors` 精确核——核权重从 `BloomNode.js` `_separableBlurMaterials` 构造代码逐行提取）、ColorGrade 全链 + AgX + sRGB + FSR1 EASU/RCAS，输出 `setBackBuffer()`。
  - 实现 `shader-warmup.js` 等价预热与 `loading.js` 界面：加载页显示阶段文案与 `Compiling scene shaders... done / total batches`（先按我们的 program 列表计数，后续可对应参考批次口径），预热画完等 fence 再 `finish()`；`P` 键与时段按钮映射到新 `interface.js` 规则（面板暂时还能切时段，批 49 换正式菜单）。
  - **验收**：四时段同机位截图并排（`golden/midday/twilight/midnight`），固定机位第 90 帧我方 `adapted` 值与参考值差 `< 3%`；AgX 中性灰单测与饱和色单测 PASS；FSR1 输出边缘无过冲黑边/白边（`RCAS` 限幅断言测试）。
  - **批次 37 完成记录与实测证据**：
    - **大气物理天空 `src/city/NycSky.as`**：按 three `0.188.0` `SkyMesh.js`（34,278 B 已缓存 `temp/refnew/three-0.188-src/`）与参考 `lighting.js` wrapper 逐行用 GLSL ES 3.00 重写。Preetham（`RAYLEIGH=3`、`MIE_DIRECTIONAL_G=0.7`、r188 `mieColor=(0.451084,0.681483,1.0)`、`absorptionColor=(0.3125,1,0.04375)`、`mieDirectionalGSpread=0`、powder `mix(1-exp(-optDepth*1.3)*0.36, 1, max(0,cosTheta))`、`pixelAngle = 2/(proj5*renderH)`）；CPU 确定性生成 512² 周期 32 的 10 级 mip R8 云噪声（quintic fade hash、无 sin、每级 `*1.6`），RTT 烘 mip 后以 `repeat/linear/miplinear` 采样，`OCTAVE_LEVEL=1.0566`、`cloudScale=0.00018`、`cloudSpeed=0.000015`、`cloudElevation=0.52`；云噪声平铺周期、512² 噪声纹理构建、白天/midnight 天空亮度、夜光 `mix(glowZenith, glowHorizon, down^4)` 混合与 `sunDir.y` `SKY_SUN_MIN_Y` 夹紧全部双端探针断言通过。天空作为 Forward 背景全屏 pass 绘制在延迟光照拷贝之后：只采样共享 `depthTex` 且在背景深度处写色，不挂 DSV（无深度读写 feedback）；A/B 冻结时 `uTime` 传 0，正式运行用 `_elapsed`。
    - **预设 PMREM 四图集与交叉淡化**：`NycTables.loadPresetEnvs` 为非破坏扩展（不改 `loadFromBase` 契约与旧探针计数），后台 fetch `ibl-{midday,twilight,midnight}.rgba16f.z` 校验 `1024*512*8` 字节后上传 1024×512 `rgbaHalfFloat`，配合原 golden 图集由 `presetAtlas(idx)` 提供；`NycM36` 在时段切换时按 2 s smoothstep 计算 `envAtlasA/envAtlasB/envBlend` 传给 `NycDeferred` 延迟光照 IBL（`nycPmremBlend`）与 Forward 气雾天空色采样。气雾 `nycAerialFog` 与参考 `lighting.js` 330–340 行同式（地平线 PMREM  mip 0 方向色、H=900 高度密度、`factor=1-exp(-tau^2)`、HG `g=0.7` inscatter），太阳色核对参考第 384 行确认为 `lightColor * (lightIntensity * 0.5)`（我方取值精确一致）。探针验证 `envBlend=0` 忽略 B 图集、golden 与 midday 辐亮度显著不同。
    - **正式线性 HDR 后期 `src/city/NycPost.as`**：`lightingColor` 与 `sceneColor` 全部保持 linear HDR；`LOOKS` 四档逐值对照参考 `post-processing.js` 38–43 行（golden 1.04/0.10/1.34/1.10/balance [1.045,1,0.955]/bloom 0.24/threshold 1.20 等），2 s `t^2(3-2t)` 过渡；自动曝光严格复现参考公式（32 列 × 18 行共 576 点、中心权重 `1-0.9*length(at-0.5)`、`log(clamp(lum*exposure,0.002,1))`、`target=clamp((key/exp(mean))^0.45,0.6,1.8)`、NaN 守卫 `0.3<next<3.6`、settling 前三帧 `0,1,1` 之后 `1-exp(-dt/0.6)`），用两个 1×1 `rgbaHalfFloat` ping-pong 像素 shader 代替 WebGPU StorageBuffer compute（零 CPU 回读；另抽出公开 `stepMeter(fsMesh, sceneColor, dt)` 单 draw 接口供探针测试）。Bloom 为参考 `BloomNode` 5 级 progressive separable Gaussian（半径 `[6,10,14,18,22]`、成对合并权重、base scale `0.35` 逐级减半），输入 `exposed*8/max(peak,8)` 限幅、smoothstep 阈值宽 `0.30`、5 级 `mix(w,1.2-w,radius)` 权重合成（`strength=lookBloom`）叠加回 `exposed`。ColorGrade 顺序为 split-tone → 绕 0.18 contrast → saturation+0.10 vibrance → vignette 0.12 → AgX（`AgxMinEv=-12.47393`、`AgxMaxEv=4.026069`）→ richness `1.4` clamp [0,1] → 精确 sRGB OETF（`agxToneMapping(c,1)` 后 `renderOutput(NoToneMapping, SRGBColorSpace)` 等价）。FSR1 按 `rendering.js` `fsr1(graded)` 默认参数移植完整 12-tap EASU（含 OOB=0 的 `loadT`）到全分辨率 RT 再做 RCAS（`sharpness=0.2`、`RCAS_LIMIT=0.25-1/16=0.1875`、默认 `denoise=false` 分支与参考一致）直写 `setBackBuffer()`。
    - **NycDeferred / NycM36 集成与线性 Forward 变体**：默认走完整新链（G-buffer → Lighting → Forward（Sky + Forward） → Post → FSR1），`linearDebug=true` 或 `opts.linear=true` 保留 raw linear lighting 直通供旧探针；绘制 Forward 的 `ShaderMaterial` 时缓存包装出 `L37_*` 变体（独立 `ShaderMaterial`/uniforms/samplers 表，满足 NSR 不可原地增删 uniform KEY SET 契约；不兼容 GLSL ES 的 `noperspective` 已改用透视校正 `vNycViewPos`），`CityNative` 去掉旧 toneMap/uFogOn 输出与 sRGB 混合、在出口处接入 `nycAerialFog`；其它材质按 `uN37SrgbIn` 统一转线性并叠气雾（加法混合材质不叠气雾）。首帧 warmup 临时纳入原 `frustumCulled=true` 且在收集列表内的 mesh 参与 draw 编译后恢复；旧 `SkyRig` 位图天穹在 deferred 渲染期间隐藏并在 try/catch 后恢复，避免双天空叠加。NSR 的 unused-uniform 提示（`uN37ProjInv`/部分材质的 `uN37CamW` 被 GLSL 优化掉）为正常非错误日志。
    - **双端专属探针与回归证据**：新探针 `probes/nyc-post/`（native `--air-app` D3D12 与 emcc wasm Chrome WebGL2）**21/21 全过**：
      - 4 张预设 PMREM 图集加载与实例区分、云噪声 32 周期平铺、`NycSky` 噪声纹理与材质、白天与 midnight 天空像素、`nycPmremBlend` blend=0/1 行为、LOOKS 2 s 过渡中点 `exposure=0.7300`、midnight 常量、settling 序列 `0,1,1,0.154`、亮/暗场收敛（`0.598/1.804`）、Bloom 阈值选择性（`0/255`）、grade 单调不截断、Post+FSR1 输出（`gradedTexW=160`→`easuTexW=320`）、`NycDeferred` 端到端（`gbMeshes=1`、mean 137.70 / std 16.07，双端几乎一致）。
      - **第 90 帧 adapted 精度**：参考 `adapted` 是 `post-processing.js` 模块私有 `StorageBufferAttribute`（`__ab` 未导出句柄），因此用同式 CPU 参考模型（完全按 576 点权重求和 + 90 帧 `settling`/`1-exp(-dt/0.6)` 递推）对拍 GPU 第 90 帧：我方 native 与 WebGL2 GPU 均为 **1.1275**，参考模型 **1.1279**（差 **0.0004，相对误差 0.035% ≪ 3% 门限**）。
      - **AgX 与 FSR1 断言**：中性灰 0.18 输出 sRGB 字节 **(126,128,130)**（参考注释 18% 灰卡中间灰 `~130`，无色偏截断）；饱和红 (4.0,0.02,0.02) 输出 **(255,155,122)**（AgX 高光自然去饱和但保留鲜明红相、无 NaN）；RCAS 对 `[0.05,0.95]` 高反差图案放大输出内部采样全部落在 `[0,1]` 且非空（`lit` 约半数像素，无全黑假绿）。
      - 旧回归复跑：`nyc-deferred` native **22/22**、WebGL2 **22/22**；`nyc-tables` native **18/18**；`native-mip-region` native **39/39**（后两者批 37 未改其加载契约）。
      - **排障注记（探针自身问题，非引擎/管线缺陷）**：初版探针在单个 Stage3D 帧内连续调 72+90 次完整 `renderPost`（每次约 25 个 draw，累计 >2,000 draw），超出引擎 D3D12 单帧 2048 常量上传区预算（触发 `constant regions exhausted` 覆写区域 0 常量并引发 GPU TDR/设备移除），曾表现为间歇性 native 崩溃与数值异常；改用单 draw `stepMeter` 后双端稳定全过、无任何常量区告警。实际应用每帧只调 1 次 `renderPost`（约 25 draw），远在预算内。
    - **Web 全画质端到端**：`build-web.cjs --only nyc-m36` 产出 **17.78 MB**（`site/nyc-m36/assets/nyc/v2/env/ibl-{midday,twilight,midnight}.rgba16f.z` 自动随包落盘），`verify-web.cjs --only nyc-m36 --shots --wait 60000 --cdp-timeout 60000` **PASS**（`errors=[]`、`fails=[]`、`gbMeshes=192 fwdMeshes=50`、截图 650,321 B 且目视天空/辉光/曝光正常，无任何 `L37_*` 着色器编译失败）。Web 内部渲染比例固定 0.75、DPR=1，未降低任何 GTAO/SSR/Bloom/FSR 参数。
    - **Native 性能**：冻结 A01 机位 `ASC_FRAME_STATS=1` 实测各 512 帧窗口 `p50=17.00 ms`（60 Hz vsync 锁定），稳态窗口 `p95=17–18 ms`、`gcshare=0.0–0.2%`；长间隔 GC 尖峰（`gcmax` 偶发 80–170 ms，与批 32 起累积的旧场景分配/GC 习性相关，非每帧回读）归批 52 性能收口继续压降。
    - **A/B 机位对照**（1440×900、DPR=1、`msaa=0` 参考预热 90 帧、我方第 150 帧 dump、隐藏移动车/行人；输出 `temp/nyc-v2/b37-city/` 与 `temp/b37-ab.log`）：

| 机位 | 前向起点 MAE / SSIM / PSNR | 批 36 延迟 MAE / SSIM / PSNR | 批 37 正式 Post MAE / SSIM / PSNR | 变化说明 |
|---|---|---|---|---|
| A01 | 45.612 / 0.3207 / 13.11 | 59.618 / 0.3060 / 10.76 | 49.509 / 0.2962 / 12.37 | 天蓝/曝光匹配改善（MAE 59.62→49.51）；右侧白盒与路面贴图留批 41–43 |
| A03 | 63.444 / 0.2061 / 10.28 | 53.525 / 0.2392 / 10.69 | 52.344 / 0.2484 / 10.42 | 夜景自发光 Bloom 与 AgX 开启后 MAE -1.18 |
| A05 | 68.867 / 0.1408 / 9.91 | 83.909 / 0.1663 / 8.13 | 68.270 / 0.1534 / 9.68 | 仍受旧立面/地面材质支配（批 41–43） |
| A06 | 59.595 / 0.3877 / 11.35 | 75.921 / 0.3938 / 9.64 | 24.016 / 0.4517 / 17.02 | midday 天空+PMREM+AgX 后 MAE 75.92→24.02、PSNR +7.38、SSIM +0.058 |
| A07 | 70.139 / 0.2212 / 9.83 | 65.756 / 0.2509 / 9.96 | 51.383 / 0.2693 / 11.78 | MAE -14.37、PSNR +1.82 |
| A08 | 60.318 / 0.4992 / 11.56 | 41.200 / 0.5735 / 13.92 | 25.160 / 0.5913 / 16.99 | MAE 25.16、SSIM 0.591（与参考 0.64 级反差接近） |
| A10 | 46.360 / 0.3064 / 13.16 | 72.044 / 0.2944 / 9.97 | 28.582 / 0.3348 / 16.21 | midday 鸟瞰 MAE 72.04→28.58、PSNR +6.24 |
| A16 | 66.242 / 0.2483 / 10.44 | 55.597 / 0.2923 / 11.70 | 40.482 / 0.3145 / 13.38 | MAE 55.60→40.48、PSNR +1.68 |

      - 同机位 A01 四时段并排图（`temp/nyc-v2/b37-4presets/sbs-{golden,midday,twilight,midnight}.png`）与指标：golden / midday / twilight 的天空色相与亮度、midnight 的深蓝黑夜空和亮窗辉光均已对上参考；主要残余差距集中在右侧未做立面贴图的白壳（Forward 旧材质）、地面/积水材质、GTAO/SSR/PCSS 软阴影与外岛盒体楼群——分别归批 38（PCSS/高度图阴影）、39（GTAO）、40（SSR/反射）与 41–44（立面/地面/TOWERS/boroughs）收口。
| 同机位 A01 预设 | 参考 vs 我方 MAE | PSNR | SSIM |
|---|---|---|---|
| golden | 49.458 | 12.37 | 0.2963 |
| midday | 40.701 | 13.816 | 0.322 |
| twilight | 40.339 | 13.394 | 0.3147 |
| midnight | 33.438 | 13.731 | 0.2984 |

    - **批 37 显式登记的未做项与近似项（不静默降级，各有归属）**：
      1. **任意时刻实时 PMREM 烘焙未做**：本批按四预设预烘参考离线 `ibl-*.rgba16f.z` 图集并在过渡时交叉淡化（四预设端点 IBL 与参考一致；参考过渡中按 15 Hz 重新烘焙中间天空 PMREM，我们淡入淡出端点图集，2 s 过渡中段的细微反射差存在）；用户拖动时间滑块到非预设小时时 PMREM 仍取当前时段图集（旧 `CityReflection`/天空色反映时段，精细 IBL 实时烘焙归批 50 时钟联动或后续 PMREM bake 专项）。
      2. **Forward `L37_*` 包装的 `uN37SrgbIn` 启发式与材质细节**：非 `CityNative` 的 ShaderMaterial 以源码是否含 `srgbToLinear` 及 `signal*` 名称启发判定原输出是否已线性，混合材质可能偏亮/偏暗；Forward 材质未写 G-buffer 法线/粗糙度（法线贴图 GTAO/SSR 受益需进 G-buffer 或延迟合成），统一归批 41–43 材质重做时改为逐材质精确契约。
      3. **Shader 预热与 `loading.js` 界面口径**：本批完成首帧 G-buffer/Lighting/Forward 实际 draw 触发的 program 编译预热（`shader warmup frame: N culled meshes included`），尚未做参考 `shader-warmup.js` 的分批 fence 等待 + `Compiling scene shaders... done/total` 进度条及 `loading.js` 文案与 `P` 键规则（归批 49 HUD/界面统一接入）；kit HTML 右栏旧 `ACES` 文案与 A/B 画面右上小图标也归批 49 替换/隐藏。

- **批次 38（✅ 已完成，2027-01-01；`NycSunShadow` 两级联 PCSS + `shade` 高度图远景阴影 + `shadowStandIn` 代理 + 编译器 uniform 128 扩容与跨通道 RT 互斥修复）：两级联 PCSS 软阴影 + 远景高度图阴影 `shade` + shadowStandIn 代理**
  - 按 §4 参数实现 2×2048² `depth32f` 两级联：级联矩阵每帧按 `lighting.js` `SunLight` 分割规则（log/uniform 中点）与相机 near/far 计算、texel-snap 防游动、`extra` 光轴上游偏移防高楼顶部切出、法线偏移 `normalBias=0.05`；`soft-shadows.js` 的 8 样本 blocker search + 14 样本 Vogel filter + IGN 旋转 + `SOFTNESS=0.009` / `MAX_RADIUS=1.2` 完整移植。
  - 实现 `city-light.js` `shade`（高度图沿 sunDir 步进求「在该高度以下被楼影遮住」的高度阈值，`SHADE_BIAS=1.5`，用 ping-pong FS 分帧 sweep），在延迟光照和 forward 太阳项里按 `FADE_START=0.85` 把级联 far 外阴影无缝切到 `shade`（`CitySunLightNode` 与 `city-light.js` 的相关片段先读全再翻）。
  - 阴影 caster 按 `scene-culling.js` 的 `shadowStandIn` 代理体规则：大楼/塔用简化盒体代理进远级联，车辆/行人/路灯等近处小件进近级联，替代批 32 粗暴按名字隐藏小件的做法（批 32 那条平面镜 `_skipInReflection` 已随批 40 平面镜退役而永久关闭）。
  - **验收**：黄昏低太阳角（golden 6° / henge 机位）下高楼长影方向、清晰度与近处灯杆脚下锐利接触影对比参考；测阴影 pass GPU 耗时。
  - **批次 38 完成记录与实测证据**：
    - **两级联 PCSS 核心 `src/city/NycSunShadow.as`**：两张独立 2048² `r32f` 颜色纹理级联图（非 atlas，因此不烘焙 viewport inset，与参考 inset 等价），FS 直接写 `vNdcZ`（`DEPTH_FS`），`uCsmMat = biasBottom * proj * viewInv`（`e[5]=0.5`、`e[10]` 保持 1），GLSL 采样 `suv=(uv.x, 1-uv.y)`。级联拟合按 `SunLightShadow.updateMatrices`（three r188）：practical split `(u+log)/2`、包围球 + `radius/(1-1/res)` 半径外扩与 texel 网格吸附、`globalMaxZ += cameraFar`、`shadowNear=0.5`、`far = globalMaxZ - minZ + 2*shadowNear`，再叠加 `lighting.js` 覆写的上游 `extra = ceil(550/max(SHADOW_MIN_SUN_Y, camM[9]))` 平移与 `far += extra`（camY 为相机高度时级联远界 `max(220, min(600, 200+alt*1.5))`）。PCSS 过滤按 `soft-shadows.js` 逐行移植：Vogel disk（`goldenAngle=2.399963229728653`、`r=sqrt((i+0.5)/n)`）、IGN 旋转、8 样本 blocker search、`SOFTNESS=0.009`/`MAX_RADIUS=1.2`、坡度 `slope` 与斜率自适应 bias、近距离 `<2.5 texel` 用 5 样本否则 14 样本、深遮挡分支 `blockers==8 && radius>=0.48` 返回 0 与参考一致、从后往前级联交叉淡化（`cascadeFade=0.1`）并乘 `shadowIntensity`。`normalBias=0.05` 与参考 `lighting.js` 一致。
    - **`shade` 高度图远景阴影**：`city-light.js` `distantSunlight` 等价移植（`at = wp.xz + N.xz*5`、`lit = smoothstep(height-1.5, height+1.5, wp.y+3)`、远景 `smoothstep(reach*0.85, reach, viewDepth)` 淡入）；复用 `NycTables` 高度图（**必须传 `keepRaw=true`**：`NycM36` 调用 `loadFromBase(..., true)`，否则 `rawHeight` 为 null 无法建 shade 纹理），增量分帧 sweep（预算 `SWEEP_MS=2` ms/帧）+ `uploadTextureRegion` 原位上传，仅乘在延迟光照与 Forward 的**太阳光项**（`dotNL*uLightColor*sh`）上，hemi/环境光不乘阴影（与 `CitySunLightNode` 一致）。A01 首次 sweep 约 **115–122 ms**（后台分帧，非首帧阻塞全部算完）。
    - **`shadowStandIn` 代理与 direct caster 规则**：源条件对齐 `scene-culling.js`：非透明非 alphaTest 且（`userData["shadowStandIn"]==true` 或 `castShadow && triCount>=8000 && wrad>350`）→ 三角面按世界坐标质心分入 **500 m XZ cell × 材质 side** 静态合并代理，源网格自身 `castShadow=false`（与参考一致）；其余不透明 `castShadow` 网格（含 `iXform` 实例化批次）作为 direct caster 绘制。代理网格不加入主场景（主相机与 G-buffer 完全看不到它们，等价于参考 `SHADOW_PROXY_LAYER` 对主相机隔离），按材质 side 设背面/正面/双面剔除并做 CPU `cullSphere`。本场景中窗实测：`proxies=26 sources=10 directCasters=58`，首次级联绘制合计 **115 draw calls/帧**（两档各画一遍；旧单图 `CityShadow` 在新路径下不再重复渲染）。L37 Forward `CityNative` 变体直接复用同一实例的 `nycCitySunVis`（并清掉旧 `uShadow*` uniform/sampler 键避免双阴影）。
    - **AS3 `NycM36Ab.json` 诊断开关**：除 `shadows`（总开关，`_shadowsOn` 现默认 `true`）外支持可选布尔键 `csm`/`shade`/`proxyCasters`/`directCasters`（缺省不写入配置即全默认开）。
    - **编译器侧配套（`as3compiler` v0.4.501 / v0.4.502）**：
      - **松散 uniform 槽表 64→128（v0.4.501）**：延迟光照叠加 PMREM/DFG/高度图 + PCSS + shade 后达到 **66 个 `$Globals` 变量 / 84 个 layout 槽**，旧 64 表在 D3D12 `s3d_native_layout` 静默截断（只打一次 warning）导致尾部阴影 uniform 全丢。D3D12 `S3D_MAX_NVAR`/`S3D_MAX_NRV` 64→128 且 `varIdx` 改 `short`，WebGL2 `S3D_MAX_NATIVE_UNIFORM` 64→128；同时把 CSM uniform 打包为 **9 键**（3 sampler `uCsmMap0/1`/`uShadeTex` + `uCsmMat0/1` + `uCsmData0/1`（`.w` 分别放 `shadeOn`、`shadeReach`）+ `uCsmMisc` + `uShadeMapRect`），用缓存数组避免每帧分配。Metal 表保持 64（受预编 `pack_msl_loose_uniforms` 绑定，本批不改）。构建零 `tracks ...`/`declares ...` 截断告警。
      - **三后端 Stage3D 与 `Context3DNative` 渲染目标通道互斥修复（v0.4.502）**：审计发现三后端原生绘制/clear 优先绑定 `nativeColors`/`nativeTarget`/`nativeColor`（及 `nativeDepth`），而 Stage3D `setRenderToTexture`/`setRenderToBackBuffer` 只改 Stage3D 槽位——「最后一次显式 RT 切换」未必生效。现 `s3d_set_render_target`/`_at` 先剥离 native 目标集并令 `nativeNColor` 反映 Stage3D `rtCount`；D3D12 `s3d_native_set_targets_mip` 改为先调底层 RT 切换再写 native 字段。**排障注记（如实记录）**：本批一度把城市阴影异常误判为级联图未写入/被 RT 串扰清空，后经城市内 12×12 数值回读证实级联图早已正常写入（`map0` 12×12 网格 min=0.835、110/144 格 <0.99），城市全阴的真正主因是 **64 uniform 表截断 + 未打包 uniform 键超限 + `keepRaw` 未开**；RT 通道互斥是审计发现并一并根治的真实状态隐患，由跨通道实测断言钉死。
    - **双端专属探针与回归证据**：
      - 新探针 `probes/nyc-shadow/`（`ShadowProbe-app.xml`、`run.mjs`、`run-web.mjs`、`src/ShadowProbe.as`）：D3D12 **30/30 PASS**、浏览器 WebGL2 **30/30 PASS**。覆盖：高度图解码精确性（15 组半浮点/位级样本含次正规与 NaN 边界）；R32F 级联图 `vNdcZ` 域与 `uCsmMat` 对齐（box 顶部采样 `diff` 在 0.02 内）；遮挡地面点变暗 / 未遮挡地面点保持受光；**受光竖直墙面不自阴影**（`coord.z=0.96707` vs `mapD=0.96863`、PCSS factor=1.0）；**跨通道 RT 互斥回归**（先 `Context3DNative.setRenderTargets` 画无关 RT，再跑 Stage3D 级联 pass，map0 与 map1 均正确写入预期深度）；`shadowStandIn` 代理替代源投射正确阴影；`distantSunlight` 高度图阈值与远景淡化行为。
      - 旧回归探针：`nyc-deferred` native **22/22**、WebGL2 **22/22**；`nyc-post` native **21/21**、WebGL2 **21/21**（RT 通道剥离改动对延迟 MRT 与后处理零破坏）。
      - 编译器单测：`native-shader` 12/12（含更新后的 `uniform-limits` 与新增 `stage3d-target-detach`）、`stage3d` 35/35（含同步 `varIdx` `short` 钉的 `perf-hot-paths`）全绿。全量 unit 当时另有 11 项失败经逐条核实均来自并行会话在改的 YUV/NativeDrag/StringAccumulator 及本机缺 POSIX `cc` 路径（非本批文件，未夹带也未覆盖）。
      - **本地验证链接说明**：本批 native 探针与全量 app 验证时，并行会话在 `skia_glue.cc` `extern "C"` 内定义 `g_diag_yuv_strided_calls` 而在 `d3d_glue.cc` 以 C++ 链接声明（in-flight 未修），导致本地链接报该符号 undefined；本地验证用 `temp/` 下仅链接期追加 shim `.obj` 的 manifest overlay 绕过，**未修改、未提交**那两个并行文件，后端源码本身干净。
    - **Web 全画质端到端**：清理诊断代码后的最终源码 `build-web.cjs --only nyc-m36` **status 0**（81.1 s，包体约 17.89 MB），`verify-web.cjs --only nyc-m36 --shots --wait 60000 --cdp-timeout 60000` **1/1 PASS**（6.3 s 就绪、1258×702、截图 664 KB），右栏 `Sun shadows` 勾选生效且地面有明确楼影。Web 内部比例仍固定 `0.75`、DPR=1，未降采样参数。目视 Web 截图发现左楼背光立面有密集规则点状噪点（native A01 立面 1:1 裁剪完全干净），登记见下第 3 条。
    - **Native 性能（A01 冻结 golden，内部分辨率 720×450）**：稳态连续多个 512 帧窗口 `p50=17.00 ms`、`p95=17.00 ms`、`p99=17–18 ms`（60 Hz vsync 锁定，`over17ms` 仅 0–3/512），无 128 表截断与常量区耗尽告警；含首个 512 帧窗口 `max` 约 7.4 s（首帧资产/编译 + shade 首扫）及偶发 GC `max` 尖峰。观察：运行约 3000 帧后出现一次 `0x887a0006 DEVICE_HUNG`（GPU 移除后自动重建恢复继续出帧；批 37 已观察到同类间歇事件，非本批新引入，归批 52 性能/稳定性专项跟踪）。测量期间并行会话亦在同机跑 GPU 负载，不作无竞争假设。
    - **16 机位 A/B 对照**（1440×900、DPR=1、参考 `msaa=0` 预热 90 帧、我方第 150 帧 dump、隐藏移动车/行人；输出 `temp/nyc-v2/b38c-city/`）：对参考均值 **MAE 44.053（批 37 `b37-city`）→ 41.878（批 38）**，平均 **SSIM 0.3341 → 0.3366**，平均 **PSNR 13.500 dB**。主要提升来自街谷与立面楼影落地：A05 MAE **68.27→56.30**（SSIM 0.1534→0.1635）、A07 **51.38→44.76**、A11 **53.64→49.95**、A14 **29.76→28.07**、A01 **49.51→44.99**；twilight 机位 A04/A16 因预设 `lightIntensity=0.0`（无太阳直射项）几乎不变（A04 58.51、A16 40.48，符合物理预期）。A02/A03 微幅波动（MAE 55.39→56.55 / 52.34→52.70），受旧立面材质/亮窗与阴影分布差异支配，待批 41–43 立面材质收口。Native A01 立面 1:1 裁剪（`temp/nyc-v2/b38-clean-a01-crop.png`）砖石与窗框干净、边缘软阴影渐变自然、无 acne。
    - **批 38 显式登记的未做项与近似项（不静默降级，各有归属）**：
      1. **代理分桶与参考细项差**：参考 `sideOf(mat)` 按 `(mat.side, mat.shadowSide)` 两字段分桶，我们仅按 `mat.side`（`shadowSide` 覆盖未建模）；参考 `userData.shadowStandIn` 还可传自定义 `BufferGeometry` 代替源几何（如 `building-footprints` 简化体），我们仅用源网格自身顶点分格（本批场景`userData` 暂无自定义 geometry 型 standIn 数据源，已设 `userData` 为 kit `Dictionary` 类型）。参考对源网格的实例化源（`isInstancedBufferGeometry` 直接跳过）我们保持一致跳过进代理，但实例化 direct caster 用 `_solidInst`（`iXform`/`iSize` 局部盒变换）而非通用实例几何形变，非标准盒/柱体约定实例的影形按该约定近似。
      2. **外岛建筑与树木阴影未开**：普查发现 `island-buildings*`（124 个 chunk）、`trunks`/`leaves*`、`CityBridges`、`CityPark` 等当前 `castShadow=false`（参考外区楼按 `shadowMats.has(material)` 部分投影、树叶 `mesh.castShadow=true`）；本批只接通管线与窗口主楼 `buildings0..4` + 地标/街具代理，外岛楼群/树木 `castShadow` 开启及街具精细投影（参考 `castOnly` 专用简化形状通道）归批 44–45（几何/树批）与批 52 性能预算一起收口，避免无预算放开 draw 数引发设备压力。
      3. **Web 左立面背光侧点状噪点**：`verify-web` 截图（默认 15:30 非冻结追车视角）左侧背光立面出现规则网格点状噪点，native A01 同材质立面无此现象；留待批 39 GTAO/降噪联调与批 41–42 立面法线贴图/材质契约切换时优先定位（候选方向：Web `r32f` 采样过滤/uv 翻转精度、L37 Forward 与 G-buffer 法线差、低角度 `dotNL` 小值的 PCSS 自遮挡或法线量化噪声，批 39 探针专项对照，不用后处理糊掉掩盖）。
      4. **间歇性 `DEVICE_HUNG (0x887a0006)`**：数千帧稳态运行中偶发 GPU 超时移除（重建可恢复），批 37 已见同类现象。**已由批 40 根修**（真实根因并非此处推测的快照环，而是共享 direct queue 上 Skia 与 Stage3D 命令列表重叠执行触发 Ada TDR；`as3compiler` `f818260` 队列节奏修复后默认全画质长跑零 TDR，见 §8 批 40 完成记录）。

- **批次 39（✅ 已完成，2027-01-01；`NycAo` GTAO+空间 Denoise + `NycStreetLight` 街谷体光 + `NycScreenLight` 屏幕光体 + 编译器 v0.4.503 WebGL2 >2 GiB 上传根修）：GTAO + 空间降噪 + 街谷天光/反弹光体 `street-light` + Times Sq 屏幕光体**
  - 移植 GTAO（`radius=2.0`、`samples=16`、`DIRECTIONS=3`、`0.375` 物理分辨率）与空间 `DenoiseNode`（fast 非时域 2 pass，step 1/3，边缘权重公式逐行按缓存 `DenoiseNode.js`）。
  - 实现 §4 的 `street-light` 体积图集（`2048×128` RGBA16F ping-pong 两张，`level = sqrt(y/400)*16` 非线性分层、48 射线预生成单位方向表常量数组写进 GLSL/UBO、14 步高度图步进求天空可见度与周围墙/地反弹光，`ALBEDO=[0.36,0.32,0.28]`、`REFLECTED_SKY=0.16`），按 `SLABS=32` 帧轮询更新（相机移动卷绕 toroidal 重映射——参考 wrap-around volume 逻辑按源码实现，保证绕卷边界 texel 重算正确）。延迟光照按 `rendering.js` 原式组合：`AO = contactGTAO * streetLight.visibility`，`IndirectDiffuse` 叠加 `streetLight.bounce * contactGTAO`（同时确认 `lighting.js` 的 `hemiLight` 与 streetLight 是相加还是替代关系——读 `city-light.js` `CitySunLightNode` / `Lighting` 源码核对，不凭感觉叠加双倍环境光导致过曝！写进批次注意项）。
  - 实现 `createScreenLight` 图集（屏幕彩光，`SCREEN_GAIN=4`、`PATCH=9` m、`SCREEN_REACH=110` m、`SCREEN_LIGHT_PARTS=4` 轮询），广告牌屏幕用批 33 烘焙的图集 LOD 采样算各 patch 平均发光色并投射到周边体素，加入间接漫反射。
  - **验收**：Times Square 夜景机位（S3 + midnight/twilight）地面与建筑下部染上屏幕彩色光；Bryant Park / 5th Ave 街谷墙面下部与街角的 contact AO 与参考对拍；街谷楼脚不发灰死黑也不泛白。
  - **批次 39 完成记录与实测证据**：
    - **`NycAo`（`src/city/NycAo.as`）**：按 `GTAONode.js`（three 0.188）与 `rendering.js` 参数逐行移植——`radius=2.0`、`thickness=1.0`、`scale=1.0`、`samples=16` → `DIRECTIONS=3`、`STEPS=ceil(16/3)=6`（3 slice × 6 步 × 2 horizon = 36 horizon 样本）、`temporal=false`（`_temporalDirection=0`、`_temporalOffset=1`）、`resolutionScale=0.375`（DPR=1 固定不降），四目标 `aoRaw`/`dnPing`/`dnTmp`/`aoOut`（`r8`/`rgbaHalfFloat`）。5×5 magic-square 噪声用精确 25 项 Siamese 方阵解析计算（25/25 位级对齐 three `generateMagicSquareNoise`，与离线 `t28` 一致）。降噪为 `DenoiseNode.js` fast 非时域链：prepare 用二阶差分估亮度方差（同 surface id 且 `|dz| < 0.05*|z|+1e-6`）存 `(ao, luminanceDeviation)` 到 `dnPing`，再跑 stride **1** 与 **3** 两趟 à-trous（flat kernel、`normalPhi=64`、`luminancePhi=3`、`planePhi=0.2`），输出到 `aoOut.r`。法线与 viewPos 直接 `texelFetch` 共享 G-buffer 深度和 oct 法线，不额外开 guide MRT。
      - **排障根因（GTAO 偶发 0.71 暗斑）**：初版把 `viewPosition` 放在 4 邻域最近深度 texel `bestT` 的中心 `sampleTuv` 反投影，而 `GTAONode.js:461` 是在片元自身 **`tuvCenter`** 处反投影（`bestT` 只用于取最近深度与法线）；改为 `gtaoViewPos(tuvCenter, depth)` 后离群暗斑消失。另用 CPU 参考镜像（精确 three GTAO+Denoise 公式 + 解析射线 AABB G-buffer，`temp/p39/cpu-gtao-check.mjs`）证明无遮挡斜视角平面三 slice 解析 AO 本就是 **~0.98** 而非 1.0，探针阈值据此校准而非凑 1.0。最终 native `open=0.980 / mid=0.957 / corner=0.878`，WebGL2 `open=0.973 / mid=0.953 / corner=0.863`。
    - **`NycStreetLight`（`src/city/NycStreetLight.as`）**：`street-light.js` 移植——`CELL=8` m、`SIZE=128`、`LEVELS=16`、`TOP=400` m、`SLABS=32`（每 slab 4 层 `k`）、`RAYS=48`、`STEPS=14`、`FIRST_STEP=5`、`STEP_GROWTH=1.35`、`ALBEDO=[0.36,0.32,0.28]`、`REFLECTED_SKY=0.16`，高度查表用 `city-light.js` `createLookUp` 4 m 格整数 fetch（越界 0）。参考用 compute `textureStore` 写 `128×32×128` 3D 纹理；本引擎无 compute/3D 上传，**数学等价存储为一张 2048×256 `rgbaHalfFloat` 2D 图集**（16×8 块，每块 128×32）：体素 `(i, jFull, k)` 位于 `X=(k%16)*128+i`、`Y=floor(k/16)*32+jFull`，`jFull∈[0,16)` 存天光 moments、`[16,32)` 存反弹 moments；每个 slab `s` 对应图集一块连续 **512×32** 矩形，片元由纹理 UV 反推精确 `(i, k, localY)`，因此画该矩形只覆盖目标 texel、无需 scissor、不碰其它 slab。XZ `i` 与高度 `k` 均 mod 128 环绕寻址；中心跳变（>16 m）/初始化/太阳方向变化/`shadeVersion` 变化触发全部 32 slab 重描，常态摊销 **1 slab/帧**（32 帧一轮）。
      - **开关三层语义（避免回退压暗街谷的坑）**：`uStreetMid.z` = 功能总开关 `_masterEnabled`，`uStreetMid.w` = 体积实际就绪（含相机中心已建立 `_hasCenter`）。`z<0.5`（用户关闭）→ `nycStreetVisibility` 返回中性 **1.0**、`nycStreetBounce` 返回 **0**；`z>=0.5 && w<0.5`（开着但未就绪）→ 参考的 `canyonSkyAO` 回退（探针实测 0.3608）。因此 `NycDeferred` 必须把原始 `slOnB` 传给 `streetLight.update(..., slOnB)`，而 `update` 在 `volTex==null` 提前 return 之前先写 `_masterEnabled`。
    - **`NycScreenLight`（`src/city/NycScreenLight.as`）**：`city-light.js` `createScreenLight`/`ScreenLightNode` 与 `main.js` 轮询移植——`SCREEN_CELL=4` m、体尺寸 `64×20×124`（`256×80×496` m）、`12` 通道、`SCREEN_GAIN=4`、`SCREEN_LIGHT_PARTS=4`（每帧更新 1 part = 31 切片 = 620 行，4 帧一轮）。离线资产复用参考真实 WebGPU billboard 图集 mip 9 预烘焙：
      - `light/screen-cast.rgba16f.z`（`768×2480` RGBA16F，texel `(x+c*64, z*20+y)` = 通道 `c` 的 `(dirX, dirY, dirZ, mean)` moments）在运行时装进 `castTex`；
      - 新烘焙 `light/channel-light.r32f.z`（900 行 × 12 通道 × RGB 线性浮点，行 `k` 对应 `t=(k+1)*0.5` s 的 `channelLight(i)` 450 s 广告周期；烘焙脚本 `tools/nyc-v2/bake-channel-light.cjs`，JSON 元数据 `channel-light.json`）在运行时按广告时钟采样 12 通道 RGB 辐亮度，与 `castTex` moments 相乘累加为 3 组 RGB 体光，写入 `192×2480` `rgbaHalfFloat` `volTex`（第 `c` 组占 `X∈[64c,64c+64)`，行 `z*20+y`），每 part 只画对应 `[p*620,(p+1)*620)` 行区间。
      - **URL 修复（首轮城市 A/B 抓到）**：native 传 `./assets/nyc/v2`（无尾斜杠）时初版拼成 `.../v2baked-manifest.json` 导致 native 屏幕光从未加载；现 `loadFromBase` 内部规范化补 `/` 且 `NycM36.as` 的 `slBase` 末尾也补 `"/"`，Web/native 两端一致。未就绪或关闭时 `uScreenParams.x=0`、屏幕光项为 0。
    - **延迟光照合成（`NycDeferred.as`）与 16/16 sampler 上限**：`contactAO = nycSampleContactAO(suv)`（GTAO，`uAoMisc.x=0` 时返回 1）、`streetVis = nycStreetVisibility(...)`、`aoTotal = ao * contactAO * streetVis`；屏幕光辐照加进漫反射：`screenIrr = (uScreenParams.x > 0.5) ? nycScreenIrradiance(positionW, normalW) : vec3(0.0)`、`directDiffuse += screenIrr * uScreenParams.y * (diffuseContribution / NYC_PI)`；`diffuseIrradiance = irradiance * nycMultiBounce(aoTotal, diffuseContribution) + streetBnc * contactAO`；`soNode` 与镜面多反弹改用 `aoTotal`。三效果默认开，`NycM36Ab.json` 布尔键 `ao`/`streetLight`/`screenLight` 可分别控制。**警告：`lightMat` 当前恰好 16 个 sampler（GLSL 与 D3D12 每阶段上限 16），后续批 40 SSR / 建筑反射接入前必须先合并/复用已有槽位，不能直接加第 17 个。**
    - **编译器侧根修（`as3compiler` v0.4.503）——WebGL2 堆超 2 GiB 后 `uploadTextureRegion` 全报 `0x502`**：
      - **症状与定位**：批 39 Web 全画质 `tools/verify-web.cjs --only nyc-m36` 首轮失败：`NycTables load FAILED ... glTexSubImage2D failed (GL error 0x502)`，随后 `NycSunShadow/updateShade` 与 Skia `1095×754` 上传也报 `0x502`；而先完成上传的 `NycScreenLight.castTex`（`rgbaHalfFloat`）正常。用 CDP `addScriptToEvaluateOnNewDocument` hook WebGL2 `texImage2D`/`texSubImage2D` 记录实参，抓到失败调用 **`srcOff = -1067126940`**（负数！），而 `HEAPU16.length = 1,130,692,608`（wasm 线性内存已长到 **~2.26 GB**）。
      - **根因**：`src/build.ts` 的 web 链接为了 island 场景不 OOM 开启 `MAXIMUM_MEMORY=4GB`（允许线性内存越过 wasm32 默认 2 GB 墙）；但 Emscripten 3.1.44 `library_webgl.js` / `library_webgl2.js` 的 WebGL2 C 包装在把 `pixels` 指针换算成 9 参数 `texImage2D`/`texSubImage2D`/`readPixels`/`texImage3D`/`texSubImage3D` 的 `srcOffset` 时写的是 `pixels >> heapAccessShiftForWebGLHeap(heap)`——JS **有符号 32 位移位**在字节指针 ≥ `2^31`（`0x80000000`）时符号扩展成负数 `srcOffset`，WebGL2 规范一律以 `INVALID_OPERATION (0x502)` 拒绝。这就是批 37 开到 4 GB 时埋下的跨 2 GiB 桥接边界 bug，批 39 在 Web 全画质验证中踩实并根修。
      - **修法**：新增 `as3compiler/vendor/webgl_heap_offsets.js`，用纯 JS（不依赖预处理宏）覆写上述 5 个入口，WebGL2 分支的 `srcOffset` 改用 **`Math.floor(pixels / heap.BYTES_PER_ELEMENT)`**（对 0–4 GiB 字节指针精确、绝不符号扩展），PBO（`currentPixelUnpackBufferBinding`/`currentPixelPackBufferBinding`）分支与 WebGL1 回退保持 Emscripten 原逻辑；`buildWebCompileSteps` 固定追加 `--js-library <vendor/webgl_heap_offsets.js>`（与 `MAX_WEBGL_VERSION=2` 相邻，天然仅 web 生效）。本机 emcc 实测用户 `mergeInto(LibraryManager.library, ...)` 干净覆盖内置实现且无重复符号；未改第三方 emsdk 安装目录、未在 demo 侧绕过。
      - **编译器验证**：新增/扩展 `unit: build/WasmMemoryCeiling` 至 **10 项断言全 PASS**（含 `--js-library` 参数、vendor 文件存在、剥注释后无 `pixels >>` 与 5 函数覆写检查）；`unit: build/` 29/30（唯一失败 `Yuv420HostManifest` 为并行会话在 `darwin/x64` 无预编 vendor 树的跨宿主测试问题，与本批无关，未改动）；版本号 `0.4.502 → 0.4.503`，同步 `README.md`/`README-CN.md` 与 `docs/zh-cn/html5-web.md`/`docs/en/html5-web.md`。
    - **双端专属探针与回归证据（全部为最终代码状态实测）**：
      - 新探针 `probes/nyc-ao/`（`AoProbe-app.xml`、`run.mjs`、`run-web.mjs`、`src/AoProbe.as`）：D3D12 **33/33 PASS**、浏览器 WebGL2 **33/33 PASS**。覆盖 GTAO 开阔地/墙中/墙脚单调且 `aoOpen>0.95`、`aoCorner < aoOpen-0.06` 且 `<0.92`、UV 方向自检（底部地板 vs 顶部天空深度差）、Denoise 空间平滑、GTAO 关闭回退 1.0；street-light 采样/回退 `canyonSkyAO`/`uStreetMid.z=0` 中性旁路（visibility=1.000、bounce=0）与图集寻址；screen-light 辐照方向/强度/开关。
      - 既有回归 `nyc-shadow`（**30/30**）、`nyc-deferred`（**22/22**）、`nyc-post`（**21/21**）在 master-switch 改动后于 D3D12 与 WebGL2 复跑全绿。
      - `nyc-tables` WebGL2 探针 **18/18 PASS**（R32F 高度图、自定义 mip 1/3/4/5/8、RG16F DFG、PMREM RGBA16F 读回全对，直接证明 v0.4.503 上传根修有效）；`node tools/build-web.cjs --only nyc-m36` + `node tools/verify-web.cjs --only nyc-m36 --shots` **1/1 PASS**。
      - **GitHub Pages 已发布并线上实测**：基于 `origin/gh-pages`（`fb96c8f`）做只含 `nyc-m36/` 的增量提交 `f33c3e1` 推送（顺带补齐 gh-pages 上此前缺失的 85 个 v2 资产文件）。线上直链 `https://raygyoe.github.io/as3compiler-asaot3d/nyc-m36/index.html` 在全新 headless Chrome 实测：`[NycScreenLight] ready after loadScreenLight`、`NycTables ready: PMREM + DFG + heightmap loaded`、preset PMREM 全部 ready、`[NycDeferred] ACTIVE`、`first frame stats ... driver=WebGL2 (Stage3D)`、`__ascErrors=[]`、`badCount=0`（证据 `temp/nyc-v2/b39-live-web.png`）。
    - **城市 16 机位 A/B 与开关分解（1440×900，DPR=1，vs `ref-baselines`）**：
      - **总体**：16 机位平均 MAE **41.878 → 40.276**（−1.602），平均 SSIM **0.3366 → 0.3376**。改善集中在街谷与夜景：A05 `56.30 → 50.87`、A07（Bryant Park）`44.76 → 40.13`、A16 `40.48 → 37.24`、A03（Times Sq 夜）`53.082 → 50.747` 且 SSIM `0.2391 → 0.2515`。A03 与 A05 与参考机位朝向的视角差为 `b38c` 既有现象（非本批引入，`allOff` 已证明）。
      - **中性旁路与三效果分解**（脚本直写 `NycM36Ab.json` 的 `ao`/`streetLight`/`screenLight`，输出在 `temp/nyc-v2/b39-toggle/`；跑完已恢复删除该临时文件）：
        - `allOff` 与 `b38c-city` 在同 4 机位（A01/A03/A05/A16）的像素 MAE 为 **0.000–0.095**（批 38 光照等价回退成立）。
        - 屏幕光开关差值（`allOn` vs `screenOff` 像素 MAE）在 A03 达 **11.585**（地面彩色屏幕光斑肉眼可见，并排图 `b39-city/A03-sbs.png`）。
        - 街光体积开关差值（`allOn` vs `streetOff` 像素 MAE）在 A01 **8.80**、A05 **13.74**（街谷立面与地面的街光反弹明显）。
        - GTAO 开关差值（`allOn` vs `aoOff` 全画面像素 MAE）仅 **0.06–0.74**：符合 `radius=2 m` 接触 AO 只作用于楼脚、车底与近墙局部区域的物理半径，不是全屏压暗。
    - **性能（native D3D12，A01 机位连续 512 帧窗口）**：`allOn` 稳态窗口 **p50=17.00 ms、p95=17.00–18.00 ms**（维持批 38 的 17.0 ms 节拍），`allOff` `p50=17.00`、`p95=17.00`。`allOn` 每 512 帧 `over17ms` 为 6–12（`allOff` 为 1–5），增量很轻。长跑数千帧的 perf 进程（`allOn` 与 `allOff` 都出现）各记到一次 `DEVICE_HUNG 0x887a0006`，D3D glue 250 ms 自动重建后恢复 17 ms 稳态；150 帧的城市 16 机位 A/B 进程 0 次 device lost——与批 37/38 登记的间歇性 `DEVICE_HUNG` 同源，继续归批 52 稳定性专项定位，不在本批掩盖。
    - **本地验证说明与已知未做项（不静默降级）**：
      - 本地 native 验证通过临时 `yuv_shim.obj` + `--manifest` overlay 绕过并行会话未提交的 `skia_glue.cc`/`d3d_glue.cc` `g_diag_yuv_strided_calls` linkage 不一致；该 shim 只在 `as3compiler/temp/p39/`，**未入库也未改 vendor 文件**。
      - `channel-light` 的 12 通道亮度是 0.5 s 步长、450 s 周期的离线表（WebGPU 参考广告牌图集 mip 9 预计算），非每帧实时读取广告牌屏幕像素——周期与屏幕内容静态布局一致，但运行时若实时改动广告牌画面不会自动反映到屏幕光表。
      - street-light 体光存 2D 图集、按 1 slab/帧摊销更新（跳变/初始化 32 slab 全刷），与参考 compute 每帧部分 slab 更新的时序节奏不同；GTAO 为空间非时域 Denoise（与参考 `temporal=false` 一致）。

- **批次 40（✅ 已完成，2027-01-01；`NycReflections` SSR/ReprojectedBeauty/粗糙度模糊链/高度图建筑反射 + 湿路 SSR 与平面镜默认退役 + 编译器 D3D12 TDR 与纹理 UAF 双根修）：SSR + 高度图建筑反射 + 多反弹修正**
  - 实现 `ReprojectedBeauty`（双缓冲上一帧 scenePass 颜色与 velocity 重投影，按源码 `edge` 0.1 衰减与中心像素取整采样）→ `SSR`（16 粗步、`binaryRefine`、`maxDistance=42`、`thickness=0.85`（在线性米制域比对）、`quality=0.25`、`resolutionScale=0.75`）与粗糙度模糊链（用批 34 `mipLevel` 写 mip；模糊采样核与 `lod` 映射按 `SSRNode.js` `blurQuality=1` 源码逐行）。若批 34 的 D3D12 mip subresource 状态在联调仍出问题，启用备选「5 张独立模糊纹理 + 手工粗糙度分层插值函数」（采样层数、每层模糊核不变，属数学等价存储形式，不是降画质，并在注释记录）。
  - 实现 `building-reflections.js` 全屏 pass：SSR 有效半径内用 SSR，其余在 `DISTANCE=1100` 内沿 24 步几何级数（首步 3 m、增长 1.2）步进 4 m 城市高度图、5 次 refine，计算 `FLOOR=3.8` / `BAY=3` m 假窗墙与太阳照亮面；与 PMREM 环境按粗糙度/距离混合，写入 `reflections` RGBA16F（rgb 反射辐射，a 覆盖权重）。
  - 在延迟光照和 forward PBR（地面、车漆、玻璃、水面）接入 `sceneReflections` 多反弹补偿公式，按参考修正「GTAO 压暗环境镜面导致水洼只剩 1/4 反射」的问题。
  - **里程碑 M2 硬门 + 同时退役平面镜 `CityReflection`**：路面湿反射与玻璃反射完全走新反射体系，删除平面镜相机 `render` 遍历，省掉每帧一次整场景镜像绘制；A/B 对拍 5th Ave、Times Square（昼/夜）、Manhattanhenge 反射画面。此时虽然立面还没换新版材质，但整体光照、曝光、Bloom、色调、反射、软阴影、水洼反射已与旧版拉开代差，给用户做一次中期大图汇报。
  - **批次 40 完成记录与实测证据**（2027-01-01，最终代码 + 干净 `origin/main` 编译器快照 `6c50e95` 隔离验证）：
    - **`NycReflections`（`src/city/NycReflections.as`，7 组全屏 pass，内部 0.75 分辨率，DPR=1）**：按 three r188 `ReprojectedBeautyNode.js`、`SSRNode.js`、`traceLinear.js`、`boxBlur.js` 与参考 `deferred.js`/`building-reflections.js`/`rendering.js` 逐行核对参数重写为 GLSL ES 3.00。各 pass 顺序在 `NycDeferred.render` 中位于 G-buffer 之后、延迟光照之前：
      1. **viewZ/深度历史 ping-pong**（`_depthDist0`/`_depthDist1` `r32f`）：当前帧 view-space Z 写入当前张，上一帧张供 ReprojectedBeauty 做前后遮挡一致性判据。
      2. **ReprojectedBeauty → `_historyRT`**：按 `gVelocity.xy`（屏 UV 位移）重投影上一帧 `sceneColor`（在本帧 `renderForward` 覆写 `sceneColor` 之前读取，因此单张 `sceneColor` 即天然保留上一帧最终 beauty，无需双缓冲场景色），按参考做像素中心取整、`min(4a,1)` 与边缘 `edge 0.1` smoothstep 衰减；首帧/历史无效回退当前 beauty。
      3. **ReflectedScene 采样包装 → `_reflectedRT`**：参考 `reflectedScene` 的 pixel-center snap 与 screen edge fade。
      4. **SSR traceLinear → `_ssrRawRT`**：`maxDistance=42`、`thickness=0.85`（线性 view 米制域比对）、`quality=0.25`、`binaryRefine=true`、`blurQuality=1`、`maxLuminance=10`、`intensity=1`；`resolutionScale = 0.75/dpr`（Web DPR=1 固定内部 0.75）。**实测源码核实修正草稿口径**：r188 `traceLinear` 非随机步数不是固定 16 步，而是屏幕像素跨度公式 `totalStep = max(int(trunc(max(pixels.x,pixels.y)*quality)), 1)`（外部循环上限 1024 仅为防死循环守卫），`prevInFront`/`hitPrevInFront` 门控 + **8 次二分精修** + `thickness` 容差/步长容差判定；`NycReflections.as` 与该 GLSL 逐行一致（复核时曾专门验证 `projectionDepth` 非 log 恒等、非反向深度 `isDepthInFront` 为 `<`）。
      5. **粗糙度模糊链写 `_ssrBlurRT` 原生 mip 0..5**：用批 34 `setRenderTargets([rt], null, mip)` 逐 mip 绘制；mip 0 拷贝 `_ssrRawRT`，mip 1..5 用 3×3 boxBlur、separation = mip 索引（对应 `blurQuality=1`）；所有模糊采样都只读 `_ssrRawRT`、绝不读正在写的目标（无 feedback loop），且**每次分配后的每个已存在 mip 都写满**，避免 WebGL2 `clamp/linear/miplinear` 在 mip 不完整时采样失败；材质端 `lod = clamp(roughness*roughness*5, 0, 5)`。
      6. **建筑高度图反射合成 → `_reflRT`（`reflectionTex`，RGBA16F，预乘覆盖）**：`DISTANCE=1100`、`ROUGHNESS=0.5`、`STEPS=24`、`FIRST_STEP=3` m、`STEP_GROWTH=1.2`、`REFINE=5`、`PIXEL=0.0013` 弧度、`FLOOR=3.8` m、`BAY=3` m 解析窗墙（`fract(top*7.31)>0.6` 玻璃/砖墙区分、窗宽 0.44/0.24、窗高 0.4/0.3、室内暖/冷灯 `uInteriorGlow` 发光），4 m 高度图（`NycTables.heightMap`，`hmCell` 默认 4）步进 + 格边精确解析交点 refine，命中面受太阳光 + 高度扫掠 `shade` 纹理 + 天空 PMREM 照亮，未命中回退 PMREM 天空/环境；SSR 命中按距离 `smoothstep(360,180,dist)` 与粗糙度 `smoothstep(0.75,0.55,rough)` 衰减后与建筑反射按 `1-found.a` 权重合成。GLSL 规范中 `smoothstep(edge0,edge1,x)` 在 `edge0 >= edge1` 时为未定义行为，参考反向边界写法统一走自定义 `nycReflSstep` 公式实现。
    - **延迟/前向湿路与 16 sampler 槽位接线（`NycDeferred.as`）**：
      - **G-buffer 运动矢量与 forward 地表追踪通道**：补齐真实相机+模型上一帧矩阵（`uPrevProj`/`uPrevView`/`uPrevModel`）计算 `vVel = (curNDC - prevNDC, mv.z - prevViewZ)` 写入 `o2 = vec4(vVel, 1.0)`（即 `velocity.xy` 与参考 `ReprojectedBeautyNode`/`velocity.b` 布局一致的 `velocityViewZ` 于 `.z`，批 39 之前桩值 `-viewPos.z` 退役）；forward 不透明地面/湿沥青（`isForwardTraceSurface`：非透明、`depthWrite`、具 `uRoughness/uColor/uMetalness/... uMap` 全套地表 uniform）在 G-buffer 阶段以 `uForwardSurface=1` 写 `surface/emission` 为 0（光照阶段跳过、不双算直接光），同时把 normal/velocity/gloss/depth 留给 SSR trace；`uGbReflect` 给非金属湿路 `metalness` 设 `1/255` 下限（严格对齐参考 `deferred.js` `metalness > 0 ? max(metalness, 1/255) : 0` 与 wet 地表接 SSR 机制）。
      - **延迟光照反射合成**：`uReflTex`/`uReflOn` 经 `NycReflections.addUniformSlots/addSamplerSlots` 成对注册；`lightMat` 复用批 38 后已被两级联 PCSS（`NycSunShadow`）取代而退役的旧 3×3 `uShadowMap` sampler 槽位（同步删除死代码 `nycShadeShadow` 及 `uShadowMatrix` 等 uniform，非 CSM 时 `sh` 恒 1.0），**保持 `lightMat` 恰好 16/16 sampler 上限**（线上实测日志 `batch40 lightMat sampler slots=16`）。当 `uReflOn>0.5 && metalness>0` 且 `reflHit.a>0` 时：`specRadiance = specRadiance*(1-reflHit.a) + reflHit.rgb/max(rmb, 0.05)`（`rmb = max(nycMultiBounce(soNode, specularColorBlended), soNode)` 多重散射能量补偿，修正「GTAO 把环境镜面压暗导致水洼只剩 1/4 反射」的问题），随后照常乘 `totalScattering` 与 `nycMultiBounce`。
      - **forward 湿路 PBR 合成**：`wantRoadRefl`（含 `uHasReflection` 与 `wetReflection(` 的 `CityNative` 路面 FS）额外注入 `uReflTex/uReflOn` 与 `vNycClip = gl_Position`；在 `uReflOn>0.5` 时按屏幕裁剪空间 UV 采 `reflectionTex`，以 Schlick Fresnel（F0=0.04）、双频湿度噪声 `wetNoise(0.16/0.85)`、`uReflectStrength` 与 `min(alpha*2,1)` 调制权重（上限 0.85）与预乘辐射 `nycRf.rgb/nycRf.a` 混合，位于探针反射分支之前、`uReflOn<=0.5` 时完全走原分支。
    - **平面镜默认退役（`NycM36.as`）**：`roadSsr = deferredEnabled && _tablesReady && reflections.ready && reflectionsEnabled && ssrEnabled && !planarMirrorForce` 为真时，调用 `_reflection.render(..., false, ...)` **完全跳过 `CityReflection` 的镜像相机整场景遍历绘制**；同时延迟/前向湿路走新 SSR/建筑反射。A/B 参数保留 `reflections`、`ssr` 布尔键与 `planarMirror` 三态键（`true` 强制旧平面镜对照、`false` 强制关平面镜、缺省 SSR 就绪自动替代），未强制开启的 `CityReflection.as` 源文件保留作为探针对照与 SSR 未就绪兜底路径，不做不可回退删除。
    - **编译器侧根修两项（均已推 `as3compiler origin/main`，根因修复非 demo 规避）**：
      - **D3D12 同队列 Skia/Stage3D 命令列表重叠触发 NVIDIA Ada TDR（`DEVICE_HUNG 0x887a0006`，批 38 遗留第 4 项与批 37–39 长跑掉设备真根因）**：提交 `f81826004c16` + 结构钉 `2085a9a069fe`。根因不是批 38 猜想的 `d3d_glue` 快照环，而是共享 direct queue 上 Skia 与 Stage3D 命令列表按 D3D12 允许跨列表重叠执行，在 Ada 上触发管线挂死 TDR（实测在飞批数=2 即 TDR，=1 则 1000+ 对切换零 TDR）。修法在 `vendor/stage3d_d3d.cc` 的 `s3d_batch_end` 内对 `ExecuteCommandLists` 前调 `s3d_pace_before_submit(c)`（专用 fence/event 有界 2000 ms 等上一批 GPU 完成，防掉设备死锁）、提交后调 `s3d_pace_after_submit(c)`（signal 本批），保持「在飞 Stage3D 提交=1」同时保留 CPU 录制与 GPU 执行重叠。
      - **D3D12 纹理 `dispose()` 未解绑 native 槽导致 UAF（`nvwgf2um/D3D12Core` 内 `0xC0000005`）**：提交 `6c50e95e7e41`（父 `2085a9a`）。现象为 `nyc-reflections` native 探针在 `ensureTargets(96,48)` 重分配（dispose 旧 RT 纹理再新建渲染）时**确定性进程崩溃退出码 `3221225477 (0xC0000005)`**，而 WebGL2 同流程正常。用自建 Win32 微调试器 + lld `/MAP` 栈回溯实锤崩溃位于 `ID3D12Device::CreateShaderResourceView`（vtable slot 18，`0x48`）：`s3d_write_srv` 读取 `t->format` 时 `S3DTexture*` 已 `free`。`s3d_unbind_texture_everywhere` 只清了 AGAL `c->textures[]`、`computeTex`、前 4 个 `rtSlots`/`boundRTs` 等，漏清 native 通道的 `nativeTex[2][S3D_MAX_TEX]`、`nativeColors[8]`/`nativeDepth`、`rtDepths[4]`、`boundRT` 以及 `boundRTs[4..7]`。修复：补全全部槽位解绑，并把 `s3d_unbind_texture_everywhere(t)` 收口进唯一释放点 `s3d_free_texture(t)`（任何释放路径都不留悬垂引用）；`test/unit/stage3d.ts` 增加对应源级钉。另 `NycReflections.disposeTargets` 自身也保留防御层（dispose 前 `setRenderTargets(null,null,0)` + 4×4 `drawToBitmapData` 触发队列 fence 同步排空 + 清空材质采样器引用）。修复后同一 native 重分配路径连跑 **5/5 次 `code=0`、14/14 PASS**，零崩溃。
      - **探针侧两条非引擎 bug 的教训（避免后续批次踩坑）**：① 本编译器 `ByteArray` 对齐 AIR 默认**大端**，而 `uploadTextureRegion` 要求小端原始 texel 字节——造数必须 `endian = Endian.LITTLE_ENDIAN`（未设时 float 读成非正规近零，曾使 SSR 金属门全关）；② `BitmapData.getPixel()` 只返回 24 位 RGB（alpha 恒 0），且 native 通道绘制后 `renderOverride` 仍在反射 RT 上，读回前必须 `c3n.setRenderTargets(null,null,0)` 切回后备缓冲，alpha 用 `uChan` 模式映射进 RGB 再 `getPixel`（同 `AoProbe` 范式）。
    - **双端专属探针与全量回归矩阵**（所有结论性运行均由 `git archive origin/main` 生成的自包含干净编译器快照 `6c50e95` 编译，临时包装 runner 强制替换 `const COMPILER` 并断言生效，跑完即删，不碰并发工作树文件）：
      - **新探针 `probes/nyc-reflections/`**（`ReflectionsProbe-app.xml`、`run.mjs`、`run-web.mjs`、`src/ReflectionsProbe.as`）：native D3D12 **14/14 PASS**、浏览器 WebGL2 **14/14 PASS**。用几何严格自洽的双平面场景（平面 A `octA=[0.63827365,0]` 过 `P0=[0,0,-10]`，其中 `x=16..23` 为 `gloss=(0.85,1)` 金属带、其余 `x<24` 列 `gloss.y=0`；平面 B `octB=[-0.8,0]` 过 `PB=[3,0,-10]`；CPU 按真实平面方程求交反算 `r32f` 深度并与法线一致性自检 `planeErr=0.0000`），14 项断言覆盖：程序编译/目标分配/纹理非空/首帧前 ready=false/平面深度自检/连续两帧渲染 ready=true/renderedFrames=2；金属带 SSR 命中覆盖率（alpha=0.847>0.15）且反射色相继承 `prevBeauty=(1,0.5,0.25)`（双端实测 `reflectionTex` 同为 `(0.8471, 0.4235, 0.2118, 0.8471)`，r/g=2.00、g/b=2.00，`historyTex` 重投影读回同为 `(1.000,0.498,0.251,1)`）；非金属像素零反射（`0,0`）；全背景深度（`d=1.0`）零反射；`ssrEnabled=false` 关闭 SSR 贡献（alpha=0）；`ensureTargets` 重分配 96×48 后继续正常渲染；`enabled=false` 返回 false 且 ready=false；uniform/sampler 成对槽位检查。
      - **既有回归探针 5 探针 × 双端（native D3D12 + 浏览器 WebGL2）全部 status=0**：`nyc-reflections` 14/14/14/14、`nyc-shadow` 30/30/30/30、`nyc-deferred` 22/22/22/22、`nyc-post` 21/21/21/21、`nyc-ao` 33/33/33/33。其中 `DeferredProbe` 原桩断言「`velocity.z = -viewZ = 11.0`」按参考 `deferred.js`/`ReprojectedBeautyNode` 的真实布局同步修正为静相机静网格下 `velocity.z = velocityViewZ ≈ 0`（`0.00` 实测通过，22/22）。
    - **城市 16 机位 A/B、开关分解与性能**（1440×900、DPR=1、`ab-shot` 只写白名单键；证据在 `temp/nyc-v2/b40-city/` 与 `as3compiler/temp/p40/ab-perf-run2.log`）：
      - **16 机位均值 vs 参考基线**：批 39 `MAE=40.276, SSIM=0.3376` → 批 40 **`MAE=39.156, SSIM=0.3458`**（MAE −1.120、SSIM +0.0082），批 40 `PSNR=13.807`，批 40 与批 39 自身全图像素差 MAE **4.960**（效果差异显著）。典型机位：A01（5th Ave 湿路街谷）vsRef MAE **40.789 / SSIM 0.3162**；A07（Bryant Park 水面）MAE **38.176 / SSIM 0.2547**；A09 MAE **28.361 / SSIM 0.5892**。并排图（A01 湿路霓虹反射条带、A07 水面反射已肉眼生效；剩余立面窗框/室内色块差归批 41–42）已人工复核。
      - **开关分解**（A01/A03/A05/A16，全部 `errs=0`，开关切换本身干净）：A01 默认 SSR 全开后 vsRef MAE=40.79；`ssr=false` 后与默认画面像素 MAE=**4.043**、vsRef MAE=42.82/SSIM=0.2938；`planarMirror=true`（强制旧平面镜）与 `reflections=false` 的 vsRef 均为 **MAE=42.75 / SSIM=0.2944**（两者彼此像素差≈0，精确复现批 39 平面镜基线，证明 SSR 在湿路上的贡献相对平面镜使 A01 对参考 MAE 改善约 **1.96**）。A03 `ssr=false` 差值 MAE=2.527；A16 `ssr=false` 差值 MAE=4.625（A05 白天干爽位 ssrOff 差值仅 0.017，符合 SSR 主要作用于湿路/低粗糙表面的物理特征）。批 40 跑全程 **0 次 DEVICE_HUNG / TDR**。
      - **性能（native D3D12，A01 连续 512 帧窗口）**：默认全开 `allOn` 9 个窗口稳态 **p50=17.00 ms**、干净窗口 `p95=17–18 ms`（部分窗口有 GC 尖峰 `p95=23–35 max=46–191`、单窗 `gcmax≈155–175 ms`）；对照 `reflOffPlanar`（关 SSR/反射强制平面镜）同样 `p50=17.00 ms`、干净窗口 `p95=18.00 ms`——退役平面镜整场景遍历省下的绘制开销抵消了 SSR 7 pass 的 GPU 增量，维持 17 ms 帧预算节拍。
    - **Web 全画质构建、`verify-web` 与 GitHub Pages 线上实测**（Web 内部比例 DPR=1 固定 `0.75`，SSR 采样数与 mip 层数与 native 完全一致，无任何 Web 专属降画质开关）：
      - 干净快照编译器跑 `tools/build-web.cjs --only nyc-m36` + `tools/verify-web.cjs --only nyc-m36 --shots` **status=0 全 PASS**（日志关键行：`  PASS  nyc-m36           49 lines  1258x702  8.2 s  shot   656 KB`、`1/1 pages PASS  (report: temp/web-verify.json)`）。
      - **GitHub Pages 已增量发布**：仅复制本地已验证的 `site/nyc-m36/` 到基于 `origin/gh-pages` 的独立 worktree（其他 app/目录零触碰），提交并推送为 gh-pages `4e544d7`（`4e544d77a84866d13fd5b7c24f2b8c1ad28888f2`）。
      - **线上实测（全新 headless Chrome，`index.wasm` 逐字节 sha256 轮询收敛确认与本地 `2de181cacc05…` 完全一致后导航）**：stdout 中出现批 40 标识日志 `[NycDeferred] batch40 lightMat sampler slots=16`（证明非旧缓存包）、`[NycScreenLight] ready`、`[NycTables]` 与 `[NycDeferred] first frame stats` 正常，`badCount=0`（无 FAILED/upload failed/GL error/shader compile failed），`__ascErrors` **0 条**。线上截图存证于 `asaot3d/temp/nyc-v2/b40-live-web.png` 并已人工目视确认街谷/建筑/天空/车辆与蒸汽特效正常渲染、HUD 60 fps、无黑屏或报错（湿路反射条带效果另见 native A/B 的 A01/A07/A16 对比图）。
    - **剩余未做项（如实记录，不在本批扩大范围）**：SSR 的 `ReprojectedBeauty` 当前使用单张 `sceneColor` 在覆写前读取上一帧 beauty（数学上等价双缓冲历史，省一张全分辨率 RGBA16F 分配）；批 42 立面材质接入时立面金属度/粗糙度才会从当前位图 `uRoughness` 近似切换到逐像素材质参数（届时低粗糙玻璃幕墙 SSR 覆盖会进一步接近参考）；长跑 GC 尖峰（偶发 150 ms 单帧 GC）与 Web 大规模场景 CPU 提交开销归批 52 专项。

### M3 材质、地面、橱窗与城市建筑几何（批次 41–44）

- **批次 41：立面公共材质底座与按材质 G-buffer 编译缓存 + 水塔/屋顶细节底座** ✅ **已完成**
  - 把 §4 `NycShaderLib` 扩展为完整的 `tsl-materials` 工具层（行 1–330：hash42 Dave Hoskins、晶格表 noise 与足迹过滤、bumpNormal、GGX slope variance、楼层/开间几何测量 `fract` 区间覆盖函数 `intervalCoverage`（行 250 `Share of [x-s,x+s] covered by [a,b]`——解析盒滤波抗锯齿函数！这是立面在远景不闪烁的核心工具，务必原样移植，它的公式就是平滑阶跃积分，约 6 行 GLSL！）、`litRooms` 冷暖色分配与 `distantWindowLight` 邻域尺度 cross-fade 聚簇亮窗（行 269–318））。
  - 打通 `Material` 到 G-buffer 输出的通用材质入口：在 `NativeShaderRenderer` 既有 program 缓存基础上，保证每个立面变体（5 样式 × 若干 seed 特征 —— 参考用 per-vertex 楼 seed 属性，不在片元为每栋楼编一个 program！**这点极其关键**：参考 `tsl-materials` 行 1053 注释「Four hashes that tell one building from the next, worked out per vertex」，楼的随机色/亮度/年代细节由**每顶点属性或 instance 属性传入**，材质 program 每样式只需 1 个，总共十几个 program 而不是上千个！）设计统一的 G-buffer 楼体顶点属性布局（position, normal, uv/wallCoords, `aBldInfo0..3`（楼 hash4 / 开间数 / 楼层高 / 样式 id）—— 可打包进 2–3 个 vec4 attribute，per-vertex 不随实例变）。写单测钉 program 总数上限（如静态立面 program ≤ 24 个），杜绝 program 爆炸触发 D3D12 池上限。


  - **批 41 完成记录（native/Web 双端探针、10 组回归、16 机位 A/B、65s soak、GitHub Pages 与线上实测全部通过）**：
    - **公共材质工具层（`NycShaderLib.as` 新增 `HASH_PURE`、`LOOK_HASH`、`MATERIAL_TOOLS`、`FACADE_CELL`）**：按 `tsl-materials.js` 原样移植 `intervalCoverage`（解析盒滤波覆盖积分，抗远景锯齿核心）、`roomCell`/`hash42`、`litRooms` 冷暖灯色分配（sRGB→线性精确常量，`nycLampHomeWarm/Cool`、`nycLampOfficeWarm/Cool`、`nycHomeLampTone`/`nycOfficeLampTone`）、`distantWindowLight` 与 `nycDwlCluster` 邻域尺度 cross-fade 聚簇亮窗（受 `uInteriorGlow` 驱动）、`canyonSkyAO`（中央公园精确边界 `minX=-845.1, maxX=-13.6, minZ=-5491.2, maxZ=-1397.5`）、纯 ALU `buildingLookHash`（VS/FS 共用，带 `NYC_SHADER_LOOK_HASH` 防重定义宏）、`flatRoof`（7 涂层线性色 + 卷缝/积水圈/沥青补丁，补丁块为参考原特征）与 `weatheredStone`（`stone.cornice.v1` 用 0xbfb39d 线性色 `0.5209956,0.4507858,0.3371636`），以及 `facadeCell`/`entrancePlace`/`WALL_KINDS` 逐行对齐版（`NycFacadeCell` 结构体 + `nycFacadeCell`）。GLSL 红线：反向边界 smoothstep 一律走 `nycSmoothDown`；保留字 `patch` 改为 `patchRect`；VS 不可包含 `COMMON`（其内含 `bumpNormal` 的 `dFdx`/`fwidth`），故 `buildingLookHash` 拆入纯 ALU `LOOK_HASH`；AS 静态常量必须先声明后引用（`HASH_PURE` 曾排在 `COMMON` 后导致初值为 null 拼进 GLSL，已前置修正）。
    - **按材质 G-buffer 编译缓存与 ≤24 静态 program 预算（`NycFacadeMaterials.as` + `NycDeferred.as` 通用入口）**：`NycFacadeMaterials` 以 key 缓存唯一共享 `ShaderMaterial` 模板（`name = "GbCustom_" + key` —— 本 kit `Material` 无 `userData` 字段，统一用前缀标识），`MAX_PROGRAMS = 24`，重复调用返回同一实例，超预算立即显式抛 `Error("static G-buffer program budget exceeded")` 而缓存命中照常返回。`NycDeferred.isDeferredMesh` 识别 `GbCustom_` 前缀直接进入 `_gbList`，`renderGBuffer` 直接用该共享模板绘制（不复制进 `_gbMats[kind]`、不经 `copyGbUniforms`，每材质 1 个 program），逐帧 uniform 由 `fillCustomGbUniforms` 填充（`uPrevProj/uPrevView/uPrevModel` 运动矢量、`uCamPos`、`uInteriorGlow`、`uRoadWetness`、`uNoise`）。6 输出槽严格对齐 6-MRT 契约（`o0` emissive、`o1` oct 视法线、`o2=(vel.xy, velViewZ, materialAO)`、`o3=sqrt(albedo)`、`o4=(1-rough, metal>0?max(metal,1/255):0, 0, 1)`、`o5` oct checker）。首帧统计新增 `gbCustom=` 与批 41 标识日志 `[NycDeferred] batch41 custom G-buffer program cache active, templates=6/24`。
    - **楼体顶点属性契约（批 41 `facade.base.v1` 与批 42 立面直接复用）**：`aBox = vec4(wallWidth (或 box.x), height, depth (footprintLocal 时为 exposedHeight), seed + tone)`（`tone=(fract(aBox.w)-0.1)/0.8`，故 `fract(aBox.w)` 取 0.1..0.9）与 `aWall = vec4(along01 (footprintLocal wall.x), metresBelowTop (wall.y), wallKind (wall.z), 0)`；`modeFlags` bit0=`boxLocal`、bit1=`footprintLocal`。`NativeShaderRenderer` 按反射属性名自动绑定 geometry 同名 `BufferAttribute`（`divisor=0` 逐顶点 / `divisor=1` 逐实例），无需引擎改动、不占 GLSL `location` 槽。`facadeBaseMaterial`（`boxAttrs=true`）在 **VS** 用 `aBox.w` 计算 `vLook = buildingLookHash(aBox.w)` 并以 varying 传入 FS（遵守「不在片元为每栋楼编 program」铁律）。
    - **内岛屋顶与水塔/屋顶细节底座（`CityBuilder.as` + `NycRoofDetails.as`）**：内岛 `roofGeo` 换用 `NycFacadeMaterials.roofFlatMaterial()`（`roof.flat.v1`），`_city.roofs` 字段保留原 `MeshStandardMaterial` 供 `CityIsland` 外岛屋顶继续使用。旧批 21 六棱柱 `maybeWaterTower` 整段退役，替换为 `NycRoofDetails`：严格按参考 `addBuildingDetails` 的种子 `round(cx*31+cz*17)` mulberry32 首抽 tone、128 m 空间哈希 reserve 网格、`roofSpot` 最长边局部 `(cs,sn)` 系 8 次候选 + `containsBox(+0.6m)` + 邻居 `blocked(roof=true)` + `occupied(+0.3m)` 检查与施工棚/遮阳篷随机抽数消费顺序。水塔为 3 件式 12 边几何：腿架（4 根 `0.24×2.75` 倾斜立柱、1.88 平台环、4 根交叉撑、8 边立管）、桶身（`rBot=1.75/rTop=1.65/h=3.6`，圆周连续 UV 映射 28 板条 + 5 道铁箍 filteredPulse）、锥顶（`r=1.9, h=1.5`），外加 `weatheredStone` 石材檐口（0.55×0.65）与顶双风扇井/侧百叶 HVAC（`hh = masonry?2.4:3.4`）。全岛实测 **13643 檐口、535 座水塔、1042 HVAC、138 施工棚**，仅用 **6 个 G-buffer 实例化 draw**（含屋顶共 7 个自定义 G-buffer 模板但场景内 6 个 mesh），CPU 构建 `buildMs≈76–80 ms`（总 mesh 数约 5 个实例网格 + 施工棚）。网格命名保持 `cornices-*`/`hvac-units-*`/`scaffold-sheds-*` 前缀以兼容 `CityReflection` 前缀排除表。
    - **双端专属探针（`probes/nyc-facade-base/`，`run.mjs` / `run-web.mjs`，支持 `PROBE_COMPILER` 覆盖）**：native D3D12 与浏览器 WebGL2 **均 25/25 PASS**。覆盖：7 模板缓存同实例、`GbCustom_` 命名与 uniform/sampler 成对 ≤16 契约、`MAX_PROGRAMS=24` 满额后第 25 个新 key 抛错且旧缓存仍命中；多边形/带洞 `containsBox`/`polygonBoxOverlaps` 四种边界；桶/锥/架几何精确包围盒；合成 80 栋 1920 年方楼放置两次结果逐字节一致（320 檐口/19 水塔/32 HVAC/5 棚），19 座水塔全部落在楼内且两两不重叠；G-buffer 6-MRT 回读实证 `aBox.w` 4 个 seed 在**同一 program** 下改变石材 albedo（D3D12 range=0.0293、WebGL2 range=0.0305）、窗格 `(0.5,0.70)` 写 `rough=0.14/metal=0.72`（实测 0.141/0.722）、`canyonSkyAO` 写入 `velocity.a`（实测 0.475）、oct 视法线 +Z、`roofFlat` `rough=0.88` 与实例化木桶（`iXform/iSize/iColor` divisor=1）进 G-buffer。
    - **回归、A/B 与性能证据**（全部由 `git archive as3compiler@6c50e95` 干净 `src+vendor` 快照编译器构建/运行）：既有 5 探针 native + Web 共 **10/10 全绿**（reflections 14/14、shadow 30/30、deferred 22/22、post 21/21、ao 33/33）。16 机位 vs 参考：批 40 `MAE=39.156, SSIM=0.3458` → 批 41 `MAE=39.232, SSIM=0.3472`（批 41 只换屋顶与屋顶构件，主体立面贴图按路线图留批 42）；街景机位与批 40 像素 MAE 多数 <0.1，天际线屋顶占比大的 A06/A10/A15 差 3.64/6.01/2.69（屋顶细节正常替换所致）。屋顶特写 `R01-roofs`/`R03-wide-roofs` 已目视确认 3 件式杉木水塔落在屋面上、黑铁支架/锥顶/石材檐口/HVAC 正常，截图在 `asaot3d/temp/nyc-v2/b41-roofs/`。65s native soak：6 个 512 帧窗口全部 `p50=17.00 ms`（满 60fps），`deviceHung=0`、`missingUniform=0`、着色器编译失败=0（ harness 到时 `taskkill` 终止，进程未提前退出）。
    - **Web 全画质构建与线上实测**：`build-web --only nyc-m36`（82.9s）+ `verify-web --only nyc-m36 --shots --wait 60000` PASS 1/1；增量发布 `gh-pages` 提交 `da3db4a8a0951995b9d1c8dee930c214eaa6397d`（仅 `nyc-m36/index.js` 与 `index.wasm` 两文件）。全新 headless Chrome 轮询线上 `index.wasm` sha256（69s 收敛与本地 `4e540957c833…` 一致）后实测：stdout 出现 `batch41 custom G-buffer program cache active`、`b41 roof details` 统计与 `first frame stats ... gbCustom=6 driver=WebGL2`，`[NycScreenLight] ready`，`badCount=0`、`__ascErrors=0`；截图 `temp/nyc-v2/b41-live-web.png` 已目视确认正常渲染、HUD 60 fps。
    - **剩余未做项（按路线图移交后续批次，不在本批扩大范围）**：五种主体立面（5 样式 preWar/curtainWall/地标 box）与楼壳进 G-buffer 的材质替换、墙面 bump/法线贴图、窗框/窗台/石垛与室内视差全部归 **批 42**（`NycShaderLib.FACADE_CELL` 与 `facadeBaseMaterial` 已为其备好底座，楼壳旧 Forward 立面届时整体切到 `GbCustom_` 模板）；参考 `MAX_WATER_TOWERS=1400`/`MAX_HVAC=1600` 是 **560 m 流式池上限**而非全岛总数（批 41 全岛静态池实测仅 535 座水塔，远低于安全上限 8000），按相机距离流式增删与 LOD 归 **批 52**；水塔辅助小件与消防梯 reserve 交叉耦合归 **批 44** 消防梯重做；长跑偶发单帧 GC 尖峰（本批 soak 一次 234ms GC，GC share 均值 <0.7%）归 **批 52**。
- **批次 42：五种立面逐像素 GLSL 材质重写（视差公寓室内、砖石幕墙、窗框窗台、转角石垛、canyon AO、门洞）** ✅ **已完成**（场景侧地标合并 DynMesh 拆逐盒 boxLocal 几何移交批 44，见完成记录）
  - 按 `tsl-materials.js` 立面段（行 318–1666 以新版实际分函数边界为准）逐函数翻译五个样式与地标 box 立面变体（行 1667 `Axis-aligned landmark boxes`）：玻璃内视差射线在墙面局部空间计算室内盒子（后墙/侧墙/天花/地板的 ray-box 交点）+ 家具/隔板/窗帘轮廓 + 房间灯色温 `warm/cool` 与 `interiorGlow` 时段点亮逻辑 + 窗框/玻璃反光层（Fresnel 混合室内透射与 PMREM/SSR 反射）+ 石材窗台/过梁/腰线凹凸 bump 与自阴影 AO + 转角 1.2 m 石垛与 0.32 m 女儿墙压顶 + 底层入口门洞。
  - 立面写入 G-buffer 六通道（albedo `sqrt`、normal bump 后法线、roughness/metalness、gOut emissive 夜间亮窗、material AO `velocity.a`），接收两级联 PCSS、GTAO、延迟 SSR/建筑反射与多灯照明（窗后房间的灯作为自发光，不直接当外部点光）。
  - **验收**：关闭本批对应旧 §4 项（canyon AO、视差室内、远景聚簇亮窗、转角石垛/压顶、地标专属立面材质差异）；对拍 Times Square、5th Ave 仰视（Low-Angle 机位）白天与夜晚，检查立面窗户纵深感与砖缝近景清晰度；若全分辨率复杂视差室内在近景很耗时，按参考源码里自带的距离简化分支（有就逐行移植）优化。


  - **批 42 完成记录（native D3D12 / WebGL2 双端专探针各 20/20、6 探针 12/12 回归、16 机位 A/B、65s soak、GitHub Pages 与线上 WebGL2 实测全部通过）**：
    - **五种调查楼立面逐像素 G-buffer 材质（`NycShaderLib.as` 新增 `FACADE_LIB_COMMON`/`FACADE_LIB_PREWAR`/`FACADE_LIB_CURTAIN` 共 750+ 行 GLSL；`NycFacadeMaterials.as` 新增 `facadeStyleMaterial(style)`/`facadeBoxMaterial(style)`）**：按 `tsl-materials.js` `createPreWarBuildingMaterial`（1267–1666）、`createCurtainWallMaterial`（1116–1266）、`createBuildingEntrance`（1000 起）逐函数移植为 GLSL ES 3.00，全部 hex 色经 sRGB→linear 烘为常量。preWar（样式 0/1）：`nycMasonry` 跑马砖/砌石与背面砖色、`nycGhostLetters` 褪色广告字、窗洞/窗框/中梃横梃/窗台/过梁、`bumpNormal` 凹凸法线（在 uniform control flow 顶层求值再乘距离 fade）、石腰带/檐口齿饰 frieze/压顶、空调箱与下方投影/soot streak、`nycPreWarShade` 屋顶分支（`flatRoof` rough=0.88）；幕墙（样式 2/3/4）：竖梃/玻璃面板/设备层百叶（`mod(floorIdx+uSeed,16)`）/玻璃色调与 bump 热弯曲法线、`metal=0.72`、SSR 玻璃反射。室内视差 `nycHomeInterior`（2/3 跨房间，灯/沙发/书柜/门/挂画/窗帘/卷帘 + `distantWindowLight` 远窗 cross-fade）与 `nycOfficeInterior`（3/5 跨开放办公，顶灯面板/工位/显示器/百叶）经 `nycRoomBehind` ray-box 交点实现真纵深。`nycBuildingEntrance` 门套/门扇/玻璃/拉手按 `entrancePlace` 定位在 front/rear 底层绘制。所有 hex 常量线性化；反向边界一律 `nycSmoothDown`；`canyonSkyAO` 经延迟光照 `FS_LIGHT` 的 `streetVis`（`NycStreetLight.nycStreetVisibility` 内调 `nycCanyonSkyAO`）乘到所有 G-buffer 材质，参考 `mat.aoNode` 仅用于树叶，故立面材质 `ao=1.0` 不重复叠 AO。
    - **楼壳进 G-buffer 与共享模板预算**：`CityGeo` 增加可选 `_box`/`_wall` 缓冲、`enableBoxWall()`、`addFacadeWall(...)`（与 `addWall` 完全同顶点位置/外法线 `(dz,-dx)/len`/绕序，`aWall=(along01, metresBelowTop, kind, 0)`，`aBox=(width, topY-0.22, exposedH, seedVal)`，`seedVal = (seedInt % 1000) + 0.1 + 0.8*tone` 与参考 `box.a` 公式一致，`vCoord = aBox.y+0.22-aWall.y` 恒等于世界 y）。`CityBuilder` 五个样式 `CityGeo` 合批进 `buildings-gb0..4`（`facadeStyleMaterial(j)`，`modeFlags=3` 即 `boxLocal|footprintLocal`，cornePier=1.2m/0m 按参考），外墙 `kind` 区分店面(0)/正面(1)/内院(2)/贴邻山墙(3)，`partyWallHeightLocal` 按参考 `t=0.15/0.5/0.85` 三采样点 + 128m 空间网格查外偏移 1m 的邻楼屋顶高度（仅 style<2 且 height≤60 参与贴邻判定）。`modeFlags=1` 的 `facadeBoxMaterial(style)` 模板与样式 5（TOWERS stone 参数）模板亦就绪并经探针验证。每样式仅 1 个共享 `ShaderMaterial`（`GbCustom_` 前缀），全场景首帧 `templates=11/24`，`uInteriorGlow` 直接由 `NycDeferred.fillCustomGbUniforms` 从 `lightState.interiorGlow`（0.24..1.55）填入驱动夜窗。
    - **外岛 `CityIsland` 同步切换共享模板**：`_makeMaterials` 改为 `NycFacadeMaterials.facadeStyleMaterial(j)`（缓存单例，**新增 0 个材质实例与 0 个 program**，避免批 41 注释提到的多份 `MeshStandardMaterial` 镜像触发 D3D12 设备挂死风险）；外岛墙面同样写 `aBox`/`aWall`（外岛不做贴邻山墙采样），`NycDeferred.walkCollect` 每帧检查 `o.visible` 故外岛原有 3.2km 距离与视锥裁剪完全保留。旧底层位图 `storeGeo` 条带在批 42 暂停提交 GPU（保留 `storeShell` 生成 `awningGeo` 遮阳篷），由批 43 `storefrontMaterial`/`shop-interiors` 3D 橱窗内景整体替换；`hasStorefront` 按 `buildings.js:392` 的 `height>=6 && mulberry(seed^0x53544f52)()<0.55`（地标已由 `isReserved` 排除；`inPark` 排除项待批 43 橱窗落地时一并核准）。
    - **专属探针 `probes/nyc-facade-styles/`（native D3D12 20/20 PASS，浏览器 WebGL2 20/20 PASS）**：探针用 12×12 UV 聚合回读着色器写入 `gSurface`/`gGloss`/`gOut`，带覆盖率条件防「背景 0 假绿」，纹理 V 方向先自锁（实测 `flipV=false`）。实测值：preWar front 玻璃占比 0.200(D3D12)/0.243(Web) vs `lotLine` 0.000（cov=1.00）；1.2m `cornerPier` 端部玻璃 0.000 vs 中部 0.251(D3D12)/0.196(Web)；入口门洞 linR=0.0588 vs 后墙同位 0.1804（cov=1.00）；`interiorGlow` 0→1.55 亮窗像素占比 0.000→0.047(native)/0.035(Web)、放大均值 0→0.106/0.067；`homeInterior` 视差随视角变化 `dAlb=0.2196`(native)/0.0745(Web)，`officeInterior` `dAlb=0.0588/0.0627`；屋顶 `rough=0.88` 占比 1.000；幕墙样式 2/3/4 玻璃占比 0.749/0.624/0.694、`metal` 命中占比 1.000、夜亮窗占比 0.376/0.243/0.153；box twin `preWar` 角部 1.2m 石垛内玻璃 0.000 vs 中部 0.137；`MAX_PROGRAMS=24` 饱和预算测试通过且已缓存模板仍可正常返回。
    - **回归、A/B、soak 与线上证据**（全部由 `as3compiler origin/main@6c50e95` 干净快照编译器构建，跑前核对 `snap-root-commit.txt`）：既有 6 探针（reflections 14、shadow 30、deferred 22、post 21、ao 33、facade-base 25）native + Web 共 **12/12 全绿**。16 机位对参考 A/B：**批 41 `MAE=39.232, SSIM=0.3472` → 批 42 `MAE=36.566, SSIM=0.3809`（PSNR=14.135）**，16 机位中 15 个 MAE 下降（A05 50.73→40.04、A11 45.42→37.86、A03 51.08→47.39）。昼/暮/夜立面特写（`temp/nyc-v2/b42-facades/F01..F05.png`）目视确认砖缝/砂浆、石材窗台过梁、空调箱、视差室内纵深、夜窗暖光与幕墙亮办公窗阵列正常。65s native soak 全绿：6 个满帧窗口 `p50=17.00ms, p95=17–18ms`，`deviceHung=0`、`missingUniform=0`、着色器编译失败 0（soak 中一次 228ms 主 GC 尖峰归批 52）。`build-web --only nyc-m36`（85.8s）+ `verify-web --shots` PASS 1/1；增量发布 `gh-pages` 提交 `06f6e1bef415fc5b875732b3b9875539bb976940`（仅 `nyc-m36/index.js` 与 `index.wasm`）。全新 headless Chrome 线上轮询 54s 收敛到本地 `index.wasm` sha256 `840e53582ae538f8e5d0719fddfbf4424ac536cd8df346a3d2620c99b159a37a` 后实测：stdout 含批 42 tag 与 `templates=11/24`，`first frame stats ... gbCustom=39 driver=WebGL2 (Stage3D)`，`badCount=0`、`__ascErrors=0`；截图 `temp/nyc-v2/b42-live-web.png` 已目视确认正常渲染（HUD 60 fps）。
    - **诚实移交项（不在批 42 虚报完成）**：① 参考 `landmarks.js:641-665` 的 `createFacadeBoxes` 场景侧转换未直接套到 `CityLandmarks`——本地手工地标由世界坐标烘焙的合并 `DynMesh.box` 网格构成（无逐盒单位 `BoxGeometry` 局部坐标，`boxLocal` 需要 `localPos∈[-0.5,0.5]` 与盒尺寸 `aBox`），把地标合并几何拆出未旋转盒并挂 `facadeBoxMaterial`（以及 Chrysler 王冠/钟面专属材质、TOWERS style 5 退台楼壳接入）移交 **批 44**；② 底层 3D 橱窗内景 `storefrontMaterial`/`shop-interiors`、店外构件与 `storefronts` 的 `inPark` 判定、地面 PBR/积水/铺装与广告牌材质移交 **批 43**；③ 600m/560m 流式池 LOD、首帧后单次 228ms 级 GC 尖峰与幕墙远处细梃微摩尔纹归 **批 52**。
- **批次 43：地面 PBR / 积水 / 铺装草地 + 橱窗内景 `shop-interiors` + 店面构件 + 广告牌与图集材质**
  - 地面接入离线烘焙 `ground-textures` PNG（albedo/normal/roughness）+ `tsl-materials.js` 行 2119–3577 的铺装六角/方砖缝 mask、人行道板缝与磨损、**积水场（puddle 噪声场、`roadWetness` 整体湿润度、积水处 metalness=水镜面金属度（参考行 3096 `waterMirror().mul(wetFilm())...mul(0.6)` 与 Fresnel F0=0.02 原式）与 roughness≈0、干沥青 GGX roughness、微 bump 法线、`0.05` 像素足迹淡出）**、车道标线磨损纹理（`road-paint.js` 287 行对照重核）；路面 PBR 按参考归属（若参考 `createAsphaltMaterial` 是 MeshPhysical 放 forward 并在 context 里取 `reflections`，就照搬 forward 采样 `reflections` RT + PMREM + GTAO 的公式，与延迟光照结果保持一致）。
  - 草地按参考 `grass` 材质（双向草叶晶格 canopy + clover/枯黄补丁 + grazing 弱 Fresnel 防草坪偏青公式）。
  - `shop-interiors.js`（779 行）店堂几何与材质移植：先统计源码里的店型清单与构件 primitive 数，离线或启动生成共享构件几何库（货架、冰柜、桌椅、柜台、吊灯带、橱窗框、门），按 `building-footprints.js` 切出的店面四边形与 `shop` 种子匹配店型，用实例化 `iXform`/`iSize` 或模板合批生成店内 3D 物件（店面地板/天花/背墙 + 内部陈设，深度 4–10 m 按源码）。橱窗玻璃（Fresnel 反射 + 透明透射）放 forward 叠层在店内物件之前（从外往里正确排序：店内物件先画深度测试，玻璃最后按深度测试叠在上面——标准透明画法，玻璃不写深度）。店外 `storefront-details.js`（雨棚、招牌灯箱、门框、台阶、门把手、店外桌椅/报箱等源码项）一并实例化落地。
  - `billboards.js` + 离线烘焙 `billboard-ads` PNG 图集：时代广场与街头大屏边框、灯泡矩阵（夜里自发光 > 1 触发 Bloom，百老汇竖牌灯泡描边如参考夜景图），屏幕 UV 与发光亮度按源码；为批 39 屏幕光体提供与最终屏幕画面对应的光源（`billboards.update` 换画逻辑同步接入）。
  - **验收**：百老汇 / Times Square 夜景与白天对拍（参考 `ref-live-times-sq.png` 与 `ref-live-night.png` 对应机位）：橱窗内能清晰看到货架/冷柜/店内灯光与玻璃反光的层次，水洼倒映霓虹，草坪颜色不发青。关闭批 19/31 对应旧商店/广告近似遗留项。

  - **批 43 完成记录（native D3D12 / WebGL2 双端专探针各 26/26、既有探针双端回归全绿、16 机位 A/B、65s soak、GitHub Pages 与线上 WebGL2 实测全部通过）**：
    - **离线贴图包与运行时上传（`NycGroundTex.as`、`tools/nyc-v2/bake-b43-ground-storefront.mjs`）**：烘焙参考 ground / label / shop / blade / ad 贴图与中央公园底图为 `assets/nyc/v2/tex/b43-ground-storefront.binz`（压缩 14,228,053 B / 解压约 96.0 MB，格式 `B43TEX1\0`，9 项贴图含完整 mip 链）。native D3D12 为 B8G8R8A8，在解压后的同一 `ByteArray` **原地**交换 R↔B（不另建 96 MB 副本）；WebGL2 直接传 RGBA。level 0 经 `uploadTextureRegion` 上传，mip 1..N 用 `staging` 纹理 + `texelFetch` 全屏拷贝进 `renderable=true` 目标 mip（每张贴图完成后 `staging.dispose()`），字节偏移为全包像素区统一 `globalRel`。加载完调用 `ba.clear(); System.gc();` 立即释放 96 MB 原始负载并做一次 stop-the-world 回收（把 `NycTables` 同期解压字节一并回收）。10 个消费材质槽位在贴图就绪前绑定 4×4 灰 fallback，上传完成后 `bindSlots` 一次替换。
    - **地面 PBR / 湿路积水 / 铺装与草地进 6-MRT G-buffer**：`groundRoadMaterial`（`GbCustom_ground.road.v1`）、`groundSidewalkMaterial`、`groundCurbMaterial`（DoubleSide）、`groundLawnMaterial`（与 `groundMeadowMaterial` 以 `uMeadow` 区分两个缓存模板）、`groundParkPathMaterial`、`groundParkMaterial` 全部经 `NycFacadeMaterials` 共享缓存，`CityBuilder` 地面/人行道/路缘、`CityIsland` 外岛道路/人行道/草地、`CityPark` 园路改挂对应共享模板。积水按 `uRoadWetness`（由 `NycDeferred.fillCustomGbUniforms` 从 `lightState.roadWetness` 填入）计算湿膜 roughness/metalness 与湿掩码，反射由 SSR（低粗糙湿膜）+ PMREM 环境承担；探针实测干路 `rough=0.671 / metal=0.004`，`uRoadWetness=0.95` 时 `rough=0.180 / metal=0.137`。
    - **橱窗内景、店招、雨篷、侧招与时代广场 LED**：参考新版橱窗内景采用 40 店型 canvas atlas（`shopAtlas` 4096×1280，8×5 切片）+ 逐像素视差房间的着色路线，因此本批移植为 `GbCustom_storefront` 逐像素 G-buffer 材质（不生成额外 3D 家具 draw call）：`CityGeo.addShopQuad` 写 `aShopWall=(localX, shopWidth, wallTop, 0)` 与 `aShop=(seed, namePick, lit, hasAw)`，`CityBuilder` 生成 **19,760** 个店面 quad（底层 kind=0 墙底从 `storeyFloorHeight(style)` 抬升，避免与旧立面玻璃重叠）；FS 做 ray-box 店堂视差（后墙/侧墙/天花/地板/陈设切片采样 `uShopAtlas`）、门/橱窗框/卷帘门、`shopLabel`（32 行）店名条带与 `uInteriorGlow` 夜间自发光——native/Web 探针均验证视差随视角改变（`diff=0.051`）且夜间点亮内景 emissive 显著高于未点亮店（`0.345 vs 0.000`）。雨篷/侧招挂在 `NycRoofDetails` 同一 `nextRand()` 序列上精确消费随机数，`NycBuilder` 实例化 **2,446** 雨篷与 **1,209** 侧招：受 `S3D_MAX_STREAMS=8` 限制，把逐顶点 `part`（坡面/垂边/侧翼）放进 `iColor.x`（location 5 固定 16 顶点逐顶点属性），`aAwnCol/aAwnStyle` 与 `aBladeCol/aBladeInfo` 钉在 location 6/7，总 stream ≤8（D3D12 PSO `E_INVALIDARG` 已消除）。雨篷/侧招 `castShadow=false` 避免 6-MRT 深度阴影 pass 干扰。时代广场 7 块 LED 屏为 `NycBillboardLed_led.billboard.forward.v1` 前向不透明 unlit HDR 材质（**不带** `GbCustom_` 前缀，`DoubleSide`），贴在临街道外墙外侧 `face - side*0.35`（修复埋进墙内不可见的问题），FS 合成 `uAdSheet` 广告纹理 + 10 个 spot 高光 + `uNycTime`（9 s 轮换 `spotIdx`，正常游玩走时间、A/B 冻结 0），7 块屏合批 **1 个前向 draw**。全场景共享模板数量保持在 `MAX_PROGRAMS=24` 以内。
    - **本批根修的四处关键缺陷（证据与验证）**：
      1. **延迟 GGX 掠射角黑屏真根因（批 36 遗留的 `NycDeferred.nycFresnel` 负号错误）**：原实现 `(f - f90*x5)/(1 - x5)` 在 `x5>0.04` 时返回负 Fresnel，`dotVH→0` 时趋于 `~-9599`，使 `nycBrdfGGX` 的 `directSpecular` 变成巨额负向量、`(1-Fdir)` 权重异常；各分量 `length` 仍非零（掩盖符号），但 `outgoing` 相加为负被截成 0，导致 A13 等黄昏低角度机位整条路心呈纯黑 `(0,0,0)` 并带蓝色环。修为标准 Schlick `mix(f, vec3(f90), x5)`，并把临时 SSR 外乘 `ssrRoughW` 简化为参考 three.js `applyIndirectCoverage` 覆盖混合 `specRadiance*(1-a) + reflHit.rgb/max(rmb,0.05)`（粗糙度/距离淡出已由 `NycReflections` 内 `found`/`amount` 权重承担）。修复后 A13 对参考 MAE 从 **56.42 → 20.14**（优于批 42 的 35.69），黄昏路面呈暖金反射光泽与左侧积水倒影；专探针新增「掠射阳光路面亮度非黑」回归钉（实测 backbuffer 均值 **0.0775 native / 0.0783 Web**）。
      2. **`makeTemplate` 自定义 uniform 盒子契约**：`makeTemplate` 的 `for (k in uniforms) u[k] = uniforms[k]` 要求传入 `{ value: ... }` 盒子；批 43 初版给 `uMeadow`、`uPathBase`、`uSkyHorizon/uSkyTop` 传了裸数值/数组导致 uniform 无效（草甸与 lawn 不区分）。已全部改为盒子并用探针与 lawn/meadow 颜色差断言锁定（`diff=0.0157–0.0275`）。
      3. **雨篷/侧招 WebGL2 varying `flat` 不匹配**：VS 端 `vAwnCol/vAwnStyle/vBladeCol/vBladeInfo` 声明为 `flat out`，FS 库 `AWNING_LIB/BLADE_LIB` 却声明普通 `in`——D3D12 编译容忍，WebGL2 严格 link 报 `Interpolation types of varying 'vAwnCol' differ` 导致雨篷/侧招在 Web 端完全画不出。已在库中统一 `flat in`，Web 专探针实测雨篷 cov 0.333、侧招 emissive 0.667 恢复通过。**证明批 43 专探针双端跑通不可互相替代。**
      4. **32 位进程启动后约 25 s OOM（soak 抓到）**：批 43 初版 `NycGroundTex` 额外创建 96 MB `bgraBa` 叠加在 96 MB 原包 `ba` 上，在首次完整 GC 前使 RSS 冲至 3.34 GB、虚拟地址仅剩 52 MB（`malloc failed for 65536 bytes`）。改为原地交换 + `staging.dispose()` + 上传后 `System.gc()` 后，65 s soak 的 5 个满帧窗口 `inuse` 稳定在 1.15–1.35 GB、RSS 稳定在 **2.29–2.32 GB**，`p50=17.00 ms`，0 挂死、0 missingUniform、0 着色器失败。
    - **单目标 pass 6-MRT 网格丢弃告警消除**：主画面无告警，但 `CityProbe`（4 面 cube RT）与 `CityReflection`（1 色附件平面镜 RT）直接走 `NativeShaderRenderer`，此前每帧向 1 个颜色附件渲染 `GbCustom_` 6-MRT 材质产生约 **1,053** 次 `target set binds 1` 丢弃。现这两处在渲染前隐藏所有 `GbCustom_` 网格并在 `finally` 恢复；25 s 冒烟 `badCount=0` 且 `target set binds 1` 计数降为 **0**（路面湿反射主要由延迟 SSR 承担，未出现回归）。
    - **专属探针 `probes/nyc-ground-storefront/`**：native D3D12 **26/26 PASS**、浏览器 WebGL2 **26/26 PASS**（V 方向自锁、9 贴图非空与纹理包上传、10 个 G-buffer 模板缓存/命名/≤16 sampler 配对、lawn vs meadow 分模板、LED 前向命名与预算、`aShopWall/aShop` 属性布局、`storeyFloorHeight`/`shopAt` 确定性、干/湿路粗糙度与金属度、人行道纹理方差与路缘 DoubleSide、lawn/meadow/公园草纹覆盖与差异、橱窗视角视差/夜间自发光/店招变体、雨篷与侧招实例化流绑定及自发光、LED 前向 HDR 亮度与 `uNycTime` 9 s 换画差异）。
    - **回归、A/B、soak 与线上证据**（全部由 `as3compiler origin/main@6c50e95` 干净快照编译器构建，跑前核对 `snap-root-commit.txt`）：既有 6 探针（reflections 14、shadow 30、deferred 22、post 21、ao 33、facade-base 25）native + Web **12/12 status=0**；`nyc-facade-styles` native status=0，其 web 首轮遇 Chrome CDP `no page target` 启动偶发失败，立即单独重跑 **20/20 PASS**（status=0）。16 机位对参考 A/B：批 42 `MAE=36.566, SSIM=0.3809` → 批 43 **`MAE=35.108, SSIM=0.3966`**（MAE −1.458、SSIM +0.0157）。机位特写 `temp/nyc-v2/b43-closeups/S01..S12` 与 `L01..L04` 已目视核对 HUDSON 500 行情屏、飞机晚霞广告、洗衣店/美甲店/酒吧内景与店名、湿路夜景倒影与雨篷。65 s native soak 全绿（5 满窗 `p50=17.00`、RSS≈2.3 GB、零掉设备）。Web `build-web --only nyc-m36` + `verify-web --shots` PASS 1/1（`errors=[]`、`fails=[]`）。已增量发布 `gh-pages` 提交 `ecfb1e79f9b1cc3171166372c509c5516fe07d7b`（含 `index.wasm`/`index.js` 与 `nyc-m36/assets/nyc/v2/tex/b43-ground-storefront.binz`）；全新 headless Chrome 线上实测：`index.wasm` sha256 与本地 `686eb0193116f0e25da3a5b2f9fe012d55687a4e414066f2cdcdc5e4a0ca8278` 完全一致，stdout 含 `[CityBuilder] b43 Times Square LED screens: 7 quads in 1 forward draw`、`[NycGroundTex] uploaded 9 b43 textures` 与 `b43 textures ready`，`first frame stats ... gbCustom=53 driver=WebGL2 (Stage3D)`，`badCount=0`、`__ascErrors=0`；截图 `temp/nyc-v2/b43-live-web.png` 可见 PIZZA BY THE SLICE / WASH & FOLD 等店名与内景、湿路霓虹倒影与 60 fps HUD。
    - **诚实移交项（不在批 43 虚报完成）**：① 广告牌金属外框/灯泡矩阵、店外桌椅/报箱等小型街具几何细节未单独建模（当前 LED 屏为内容层 + 光斑层，`NycScreenLight` 光体亮度表为既有预计算通道，与 LED 实时画面的逐像素联动归后续灯光收口）；② A14 OWTC 广场前景在批 42 即被人行道覆盖路面（含斑马线/双黄线区域），中心塔为 `CityLandmarks` 简化 `silver` 色盒体（无幕墙窗格），属地块覆盖几何与地标模型简化范畴（批 43 A14 MAE 26.66→39.54，对参考 SSIM 0.3809 整体改善但该机位退化如实登记），地标逐盒拆分/专属立面（`lmPbr`/`chryslerCrown`/`metSign`/`boxLocal` 局部单位盒 + mesh 变换）批 44 已落地（A14 MAE 39.97→34.34）；A14 前景人行道盖路面的地块铺装层序为遗留 ground 项；③ 560 m/600 m 流式池 LOD、偶发 100+ ms GC 尖峰归 **批 52**；④ `CityProbe`/`CityReflection` 因单目标附件限制暂不绘制 `GbCustom_` 网格，若后续要求幕墙探针也反射批 42–43 自定义立面需补非 6-MRT 简化材质通道（归批 52 前收口）。

- **批次 44：TOWERS 退台与屋顶、消防梯重做、全量楼群/外区 `boroughs` 与 LiDAR 中央公园地形与小径几何接入**
  - `CityTowers.as`：读 `towers-v2.bin` 613 条，按 `slabs`（`from/to/overhang/polygon{outer,holes}`）生成精确多边形棱柱退台（上下轮廓带 `overhang` 外扩偏移多边形——多边形外扩按源码对 `overhang` 的处理公式，不是简单缩放中心点！先读 `towers.js`/`buildings.js` 对 `slab.overhang` 的消费代码逐行移植）与 `roofs` 8 种形状（`skillion` 单坡朝 `direction` 下落、`pyramidal/hipped/gabled` 四/双坡、`round` 拱圆顶、`dome` 穹顶、`onion` 洋葱头、`mansard` 孟莎折线顶，高 `rise`、颜色 `color`）三角网格化；材质按 `glass/brick/stone` 分配对应 G-buffer 立面材质并赋源码纹理参数。
  - `towers.js`（117 行）指定的地标名与 `landmarks.js`（676 行）手工模型分工核对：参考 `landmarks.js` 中保留的手工精细部件（如特定塔尖雕塑、钟面、特殊基座）按其源码保留并换用新 G-buffer/金属材质，与 `TOWERS` 重叠的壳按源码的隐藏集合跳过；删除旧 29 批 11 个近似手工楼的残留重复壳，更新「隐藏调查楼壳」集合与数据表一致。
  - `fire-escapes.js`（440 行新版）独立为 `FireEscapes.as` 移植并实例化；屋顶水塔三部件与 `building-details.js` 屋顶设备按新版重做并实例化（关闭批 21 旧水塔近似项）；`boroughs.js` 外区建筑与街块按离线 `pack-nyc-v2` 预处理好的分桶实例流全量铺出（11.7 万栋分块 LOD + 视锥剔除），关闭外区立面/LOD 缺失项。
  - 中央公园 LiDAR 地形（`park-v2.bin` `survey` 高程网格）：按 `park-mesher.js` / `central-park.js` / `park-ground.js` 生成真实起伏地形三角网格、OSM 园路/步道贴合地形高度（不悬空/不穿插，按 `park-fields`/`park-mesher` 高度偏移规则）、水体（用批 35 水波 IFFT 材质）与岩石；`park-landmarks.js`（715 行手摆园内建筑/纪念碑/桥/景点）按坐标全量落地；旧 `CityPark` 手工 1.05 m 台地与 9 片假草坪矩形退役。园路具体层级细节与公园长椅/灯杆若依赖 `street-details` 实例接口，留明确接口给批 44/45 收尾（不跨里程碑欠债，本批必须完成地形+园路+水体+纪念碑主体）。
  - **验收**：`drone` 高空机位与 `observatory` 86 层机位对拍参考 `ref-live-drone.png`：天际线退台轮廓、斜屋顶群、地标高度与中央公园真实地形水体一致性大幅收敛；统计静态 draw call、实例数、顶点数与 CPU 构建时间；native p50/p95 与 web 回归记录入库。

  - **批 44 完成记录（native D3D12 / WebGL2 双端专探针各 28/28、16 机位 A/B 16/16 全改善、65s soak 全绿、Web 构建/verify/本地全量浏览器实测通过）**：
    - **路线与数据源（参考运行时精确结果离线烘焙，非手猜多边形）**：用 CDP 在参考 `slop-newyork@3c90d3d` 运行时（`ab-server.cjs` 钩子补充导出 `landmarkColliders/cityBlocks`）直接烘焙已装配好的参考场景几何——TOWERS 退台与调查楼体墙（`sbStyles` 6 种 `facadeStyleMaterial(0..5)` 分桶共 175 块、1,570,152 顶点；直接复用批 42 `facadeStyleMaterial` 共享模板，带 `aBox/aWall` 与法线选轴 `uv`）、TOWERS 贴地商铺（`sbShop` 39 块、194,623 店 quad，复用批 43 `storefrontMaterial` 并补合成 `uv`）、退台屋顶（`towerRoofs` 31 块 uniform PBR）、外区 `BoroughBuildings`（214 chunk、**117,731** 实例，实例矩阵 + 尺寸 + 颜色，`outerMat` 逐像素窗格 G-buffer）、陆域使用分区与岸壁（`bLand` 32 块 / `bLandUse` 纹理、`bBulk` 16 块 bulkhead）、地标（`ManhattanLandmarks` 的 `lmPbr` 22 块、`chryslerCrown` 专属王冠材质、`metSign` + `bMetLife` 512×128 标牌纹理、`lmBox` 局部坐标单位盒 + `position/scale` mesh 变换 + `aBox` 的 `boxLocal` 材质——修掉了把世界坐标顶点再缩放一次的二次缩放 bug）、LiDAR 中央公园（`parkTerrain` 68 块真实高程地形、`parkWater` 12 块共享港水波材质水体、`parkPbr` 85 块园内构件）。旧 `CityPark`（1.05m 台地假草坪）/`CityLandmarks`（简化 11 地标壳）/`CityBridges`（桥梁已进 `bPbr` 精确几何）/旧 `island-water`（错放在 `-0.18` 的纯色平面）与内岛 `island-buildings*`/`island-roofs*` 全部退役，消除重影。新增 60,000×60,000 共享 `waterMat` 港水平面放在参考 `ISLAND_BOUNDS.waterLevel`（`harbourY=-2.2`），`CityB44.update` 每帧驱动 `uTime` 与相机基向量（A/B pose 下时间冻结 0）。
    - **水体与四纹理包（`bake-b44-wave.mjs`、`NycB44Tex.as`）**：按参考水波频谱离线 IFFT 生成 256×256 高度/导数编码波场并打包进 9 级 mip 的 `bWaterWave`（RGBA8 编码 `sx,sy,b,crest`，片元 4 层 LEAN 法线采样），连同 `bLandUse`（1024×1664，12 mip）、`bZone`（nearest）、`bMetLife`（512×128）写入 `B44TEX1\0` 大端包 `assets/nyc/v2/b44-tex.bin`（16,515,419 B）。`b44-city.binz` 为 zlib deflate-9 BDF1（32,923,368 B，解压原始 float 195.6 MB），`BdfReader` 原地 `uncompress` 读取并预分配定长 `Vector.<Number>`；native D3D12 对 RGBA 在 mip0 原地 R↔B，mip≥1 走 staging RTT `texelFetch` 拷贝，完成后 `ba.clear()` 释放原字节缓冲。
    - **PBR 材质签名 uniform 化（mode 4）与 program 预算**：`chunkByMat` 按四位小数 `c/m` 签名分组烘焙（去掉逐顶点重复 `c/m`），AS 侧 `staticPbrUniformMat(c,m)` 按签名共享 `ShaderMaterial`、以 `uSurfC/uSurfM` uniform 传材质参数，几何只需 `position/normal/index`（mode 4，6 float/顶点，替代旧 17 float/顶点），使 BDF 原始 float 从 333.7MB 降到 195.6MB、`bPbr` 块数从 157 降到 136。批 44 自定义材质统一用 `GbCustom_b44_<族>` 命名存入 `NycB44Shaders._cache`，不占 `NycFacadeMaterials` 的 `MAX_PROGRAMS=24` 槽；退役旧层后调用新增的 `NycFacadeMaterials.releaseRetiredKeys` 释放只属于退役层的 6 个键（`roof.flat.v1`、`stone.cornice.v1`、`wt.*`、`hvac.detail.v1`），应用内最终 `NycFacadeMaterials` 实测 **17/24** 键，专探针（只建 B44）为 **10/24**（初始 `ground.parkpath.v1` 第 25 键超预算异常已由「退役旧键 + B44 不占槽」根除）。PBR/land/bulk/水波等材质在 6-MRT 写公共 G-buffer；`b44Srgb` 同时放入共享 VS 头供顶点着色器使用；`NycDeferred` 只填公共 uniform，水波 `uTime` 由 `CityB44` 填。
    - **消防梯与屋顶设备流**：`FireEscapes.as` 按参考 `fire-escapes.js` 62,744 处放置（9 float/处）在焦点移动 ≥18m（距离平方 <324 短路）或初始时重建 18 个部件桶实例流（divisor=1 属性流，单 `feMat` DoubleSide 6-MRT 材质、模拟梯段斜梁/踏步/平台铁栅局部片元细节），560m 流式半径、70m 近景/115m 阴影截断；`NycRoofEquip.as` 六池（水塔三件套/空调/檐口/施工棚，放置数分别为 6,363 / 11,759 / 121,192 / 1,473）同为 560m/18m 流式阈值，各池共享 `roofInstMat(kind)`（清理未声明 GLSL uniform 消 unused 警告）。专探针锁定阈值（`1→1→2` 次重建）与 Midtown 535 消防梯实例；应用日志中构建完成时 `statsText` 的 `fe/feInst=0` 是首次相机 `update` 前的一次性字符串快照，运行后每帧 `_fe.update(focusX,focusZ,cam)` 持续更新实例。
    - **32 位 VA 内存架构（4GB LAA 上限内消除秒崩与幽灵阴影）**：32 位 exe 在旧「先全建旧层再异步建 B44 再删旧层」模式下，B44 解码/建几何与 3.4 万栋 island 旧楼 + 6.7 万棵外圈近似树的 CPU `Vector` 和上传缓冲叠加，VA 峰值逼近 3.9GB 并触发 D3D committed upload buffer 分配失败（实测失败时系统剩余 commit 仍有 ~20GB，瓶颈是**进程 VA** 而非系统内存）。根修方案：① `CityB44.replacesLegacy=true` 时 `CityBuilder`/`NycRoofDetails`/`CityIsland` **源头不创建**将被替代的网格（不重复建 GPU 缓冲；外圈近似 `island-trees` 与参考 `BoroughIslandTrees` 一并留给批 45 完整树木系统，避免近似树占 ~400MB+ CPU Vector 并做前向 draw）；② `NycM36` 把 `startB44()` 延后到 `onIslandReady`（或 island 出错）之后串行启动，消除 B44 解码与 island 构建瞬时 VA 叠加；③ B44 挂载且 island 完成后 `maybeFinalizeB44Scene()` 只做一次退役（含清退役子树 CPU 几何数组）、释放 program 槽、调新增的 `NycSunShadow.invalidateShadowCasters()` 清代理/直投列表并标记 `proxiesBuilt=false`，下一帧从最终活场景重建阴影（实测代理 178 / 直投 133，无旧楼幽灵阴影）与 `System.gc()`。最终 native VA 峰值 **3.34 GB**、稳态 **3.03–3.24 GB**（LAA 4GB 下余量充足）。
    - **专属探针与验收结果**：
      - `probes/nyc-b44/`（`B44Probe.as`）：native D3D12 **28/28 PASS**、浏览器 WebGL2 **28/28 PASS**（两端口令均在最终代码上重跑；D3D 命中 90/100、land 100/100、crown/metSign/bulk 25/100、水波 77/100、外区 cover 0.720、消防梯 0.170、屋顶设备四族与 `sbStyle0` 及 Midtown/OWTC 两整景 G-buffer 非平凡覆盖，Web 数值与 D3D 相差 ≤0.001 量级，如 0.891/0.895）。断言覆盖：4 纹理上传、804 条 cull 记录、16 位索引（最大块顶点 46,752 <65,535）、全部走 G-buffer、sampler≤16 且配对非空、VS 输入流 max=7≤8、117,731 外区实例、18m 阈值、水波 `uTime`、11 个材质族实例齐全、逐族 6-MRT 回读非空与两整景回读。
      - **16 机位对参考 A/B**（clean snap 编译器 `as3compiler@6c50e95`，1440×900，DPR=1，帧 500 截图——已核对 `[CityB44] mounted` 与 `finalized scene+shadow` 日志均在 dump 前）：平均 MAE **35.108 → 24.597**（−10.511）、平均 SSIM **0.3966 → 0.5726**（+0.1760），**16 个机位 MAE 与 SSIM 全部优于批 43，零退化**。代表机位：A03 46.33→31.84（SSIM 0.294→0.543）、A05 40.04→18.80（0.203→0.608，红砖塔楼近景几乎与参考一致）、A06 22.79→15.17、A09 26.19→15.56（SSIM 0.751）、A15 39.99→14.65（0.349→0.695）、A16 30.28→14.87。截图与并排图在 `temp/nyc-v2/b44-city/`。
      - **65s native soak**：跑满 65s 由测试主动结束（未早退），5 个完整 512 帧窗口全部 `p50=17.00ms`（稳态窗口 5/5），`deviceHung=0`、`missingUniform=0`、`shaderFail/Uncaught=0`，RSS 最低 2269MB / 峰值 2744MB / 末次 2581MB（无单调增长），外部 VA 采样稳态 3.03–3.24GB。
      - **Web 全画质**：clean snap `build-web --only nyc-m36` 成功（wasm 15,191,422 B，不含 `assets/nyc/v2` 预载，两个 `b44-*` 包经镜像落至 `index.html` 旁），`verify-web --shots` PASS 1/1（`errors=[]`）。本地 HTTP 全量页面在 headless Chrome（1440×900）实测：island 加载后 `b44-city.binz` 下载完成，BDF 解码 **972ms**、含解码的总构建 **buildMs=1177ms**（其中几何装配 `parts` 200ms），完成 `finalized scene+shadow` 全流程仅约 **2s**，零 JS/GL 异常、零上下文丢失（截图 `temp/nyc-v2/b44-live-web.png` 可见精确立面、批 43 橱窗内景、湿路反射与车流/蒸汽并存）。
    - **诚实移交项（不虚报）**：① **树木统一归批 45**：参考 `BoroughIslandTrees`（外区/园外精细树）与 `BoroughIslandTrunks` 在烘焙期即跳过、旧外圈近似 `island-trees` 退役、内岛 `CityBuilder` 仅保留中城窗口内 1,213 棵近似行道树——因此中央公园内部树冠与远处外区树木在本批截图中暂缺（如 A08 公园远眺无树冠，但地形/水体/天际线仍使 A08 MAE 25.55→20.22），批 45 一次性按 twig/branch/canopy/impostor/风摆透光接入完整树木系统；② **A14 南曼哈顿前景人行道板盖马路**：批 43 已登记的地块铺装层序问题在批 44 依然存在（批 44 精确定位并退役旧简化地标后，A14 MAE 仍从 39.97 改善到 34.34），路面优先级/铺装层裁剪归入后续地面收口（最迟批 52 前处理）；③ 港水大平面未挖中央公园轮廓洞（园地形普遍高于水面 `-2.2`，实机与 A08 未见水面穿帮，园内水体由精确 `parkWater` 面片承担）；④ 少量 LED/雨篷位置与参考的细微偏差属批 43 摆放细节（A03 中红色竖幅略偏），后续立面/广告牌精修时复核；⑤ 偶发首窗后 ~120ms 增量 GC 停顿与流式池 LOD 归批 52。

### M4 树、行人、车辆与直升机重做（批次 45–48）

- **批次 45：树木重做（`trees.js` + `tree-impostors` + 风摆 + 叶片透光 + LOD）** ✅ **已完成**（完成记录见下；外区 `BoroughIslandTrees` 树种替换与精确小枝级细节已接入，剩余地面层序问题移交批 52）
  - **批 45 完成记录（native D3D12 / WebGL2 双端专探针各 23/23、批 44 双端回归各 28/28、16 机位 A/B、65s soak 全健康指标、Web 构建/verify/本地全量浏览器实测通过）**：
    - **离线烘焙与资产**：`tools/nyc-v2/bake-b45-trees.mjs` 在参考运行时环境内直接调 `tree-geodata` / `tree-placements` 与 impostor 烘焙生成同源几何与图集：`b45-trees.binz`（4,469,348 B，BDF1 deflate）含 54,863 棵树 / 1,136 空间 cell、3 树种（plane 18,745 / locust 24,240 / elm 11,878）× LOD0/1/2 共 18 套模板几何（最大顶点数 9,106，远小于 65,535 16 位索引上限）、外区 `BoroughIslandTrees` 2,592 与 `BoroughIslandTrunks` 2,592、树池 curb/soil 各 24,495 与 grate 6,504（共 55,494）、6 组 `impostors` 图集元数据及参考 `lodProbeCounts` 5 机位期望；`b45-tex.binz`（14,964,243 B `B45TEXZ1`，14 个独立 zlib entry）含树皮 albedo/normal、叶图集与 6 组 impostor albedo/surf 多视角图集。根 `assets/nyc/v2/` 与 `apps/nyc-m36/assets/nyc/v2/` 同步，Web 端作为外部资产预取/加载（不进 `.data`）。
    - **LOD 与实例化**：`CityTrees.as` 18 个固定容量桶按 `instanceCount` 封顶写实例数据（12 float/棵：tint、species+rand、pos、yaw、scale、tier），不重分配 VBO；严格实现参考 `LOD_NEAR=24m`、`LOD_MID=70m`、impostor 48m 起且受高度 cutoff 曲线约束（低海拔 `1150/1150/950`、高空 `3000/1600/950`）以及焦点移动 `4m` 才重算的阈值。5 个参考 `lodProbeCounts` 机位全部逐项精确一致：`[1,0,1256]`、`[0,55,1000]`、`[2,26,3844]`、`[31,117,4399]`、`[0,0,7266]`；tier 分布 `22831/14041/17991` 与树种分布完全吻合。树池/外区树共 5 个静态实例 mesh 挂同一 `treeGroup`，整组仅 **23 个场景 mesh**（对探针断言 18+2+3）。
    - **材质与光照（全走 forward，不占 G-buffer program 预算）**：`B45TreeGeo` / `B45TreeImp*` / `tree-b45-*` 材质 `NycDeferred.isDeferredMesh == false`（G-buffer mesh 数为 0），`NycFacadeMaterials` 保持 **17/24**。叶材质含参考 Barré-Brisebois 风格透光（`farSide` / `exactLightColMul`）、GGX 高光、PMREM 环境反射与 CSM 阴影接收；VS 做 WNW 风向主弯曲与阵风相位风摆；`NycSunShadow` 新增 `customShadowMaterial` 回调与 `InstancedBufferGeometry` 实例几何识别，使树影投射与叶片风摆/cutout 一致，impostor 使用独立精简 alpha-test 阴影材质（`B45TreeImpShadow`，仅采样 `uAlb` alpha 做 `discard` 并输出 `vShadowNdcZ`）。`NycDeferred.getLinearForwardVariant` 补齐树环境 uniform 注入、`vNycViewPos` 已存在时跳过重复声明及 `uCsmMap0` 特征串识别，并用 `#define NYC_FWD_N37_DECLS 1` 让树 FS 的 `uTreeEnvA/B` 映射到 wrapper 已有的 `uN37EnvA/B`，将变体 FS sampler 数控制在 **8**（与 Stage3D sampler 槽上限一致）。
    - **根修与排障实证（重要避坑记录）**：
      1. **impostor 平顶实心巨块根因**：`NycTreeTex.uploadPack` 用 RT 拷贝生成 mip 1..10 时继承了前序 B44 渲染留下的 scissor / colorMask / blend / depth 状态，导致 mip alpha 被污染成 1。修复为每次 mip 渲染前显式 `setScissorRectangle(null)`、`setColorMask(true,true,true,true)`、`setBlendFactors(ONE, ZERO)`、`setDepthTest(false, ALWAYS)` 并 `clear(0,0,0,0)`，恢复 `textureLod` 原公式后巨块 100% 消失。另修 `NycTreeTex.swapRB` 通道公式为输出 `0xBBGGRRAA`（原公式错换 G/A），且只在 native BGRA8 后端交换，Web `RGBA8` 直传不交换。
      2. **着色器编译诊断不能只看 AS3 build=0**：调试期间跨行字符串替换曾把 `impMaterial` FS 末行 `+` 变为 `;`，使末尾 `"}\n"` 成为独立语句，6 组 `B45TreeImp0..5` 及 `L37_` 变体全部因缺右花括号编译失败——屏幕上残留的「棕色/彩色多边形碎片」实为 impostor 材质编译失败后渲染回退的伪影。修复后全量运行日志 **`failed to compile` 计数为 0** 才认定通过。同期在 `NycShaderLib.as` 消除 `PMREM` 采样函数的 sampler 形参与三元早退写法、位运算 `%` 改 `&`/`>>`，规避 native HLSL 编译器（FXC）内部崩溃（ICE），批 44 回归验证无副作用。
    - **32 位 VA 与替代旧层**：`CityTrees.replacesTrees` 默认 `true`，`CityBuilder` 跳过旧 `buildTrees`（中城窗口内 1,213 棵近似行道树）、`CityIsland` 在 `CityB44.replacesLegacy` 之上同步跳过外圈旧近似 `_buildTrees`（避免外圈 6.7 万近似树占去数百 MB CPU Vector 与 VBO）；树系统在 `CityB44` 与 `island` 挂载完成后串行 `load` 并在 finalize 后一次性 `invalidateShadowCasters()` + `System.gc()`。65s soak 实测 RSS 峰值 **3,063 MB**（BDF 解码瞬时），随后回落至稳态 **2,628 MB** 无增长，5 个稳态窗口 `p50` 全部 **17 ms**，`deviceHungCount=0`、`missingUniformCount=0`、`shaderFailCount=0`。
    - **量化验证结果**：专探针 `probes/nyc-trees` D3D12 与 WebGL2 各 **23/23 PASS**（含 14/14 纹理上传、mip alpha 覆盖、普查与 LOD 计数精确匹配、18 桶 instancing/16 位索引/VS ≤8 流/FS ≤16 sampler 检查、CSM 阴影 draw 计数、forward 无 G-buffer 泄漏与亮像素回读）；批 44 探针回归 D3D12 与 WebGL2 各 **28/28 PASS**。16 机位全量 A/B（500 帧冻结风摆相位）全部 `treesMounted=true, treesFinalized=true, errs=0`：平均 MAE **24.597→24.589**、平均 SSIM **0.5726→0.5761**；A08 中央公园远眺 MAE **20.218→16.717**（SSIM `0.6144→0.6494`），批 44 因外区/公园树冠缺失形成的空白被真实树冠补全；A14 MAE **37.120 / SSIM 0.4535**（优于批 44 `37.462 / 0.4518`，且此前错误的 impostor 灰白阴影带已根除）；A16 SSIM `0.6314→0.6432`、A09 `0.7509→0.7605`、A10 `0.5434→0.5492`。Web `build-web` 干净快照构建通过、`verify-web` **1/1 PASS**，本地 HTTP Chrome（WebGL2）全量加载至 `[CityTrees] finalized`（`trees=54863 cells=1136 buckets=18`）且 `badCount=0`。
    - **诚实移交项（不虚报）**：① **A07 Bryant Park 草坪局部白色铺装亮带**（本批 `28.302 / 0.5951` vs 批 44 `28.479 / 0.5877`，指标已改善但亮带仍在）属批 43/44 登记的地面铺装层序/覆盖问题，移交 **批 52** 地面层序收口；② **A11/A12/A13 局部与参考的 MAE 差**（A11 `34.72`、A12 `35.22`、A13 `20.81`）主要来自 A12 广告牌动态帧内容差异及批 43 已登记的前景铺装/细节残差，树在其中的遮挡关系已按参考恢复，归批 52/53 终验收逐项核销；③ 风摆实时动画下的叶面闪烁抗锯齿与参考 TSL 的细粒度 temporal 滤波差异留批 52 性能/画质收口复核。
  - 按离线解包树点（54,863 棵位置及树种/尺寸属性——核对 `tree-geodata.js` 与 `tree-placements.js` 从 `tree-geodata.bin` 解析字段）生成树种几何 LOD0/1/2：树皮纹圆管主干 + 主枝分叉管（参考枝干规格）+ 叶簇卡簇（叶图集用批 33 烘焙的同源像素图），远景 `tree-impostors.js` 预烘多视角 impostor 图（运行时初始化用正交相机绕 Y 烘 N 视角到 RT 图集，或离线 Node/WebGPU 烘焙 PNG 图集随包发——离线烘焙零运行时开销，优先离线烘）。
  - 材质：树叶放 forward（参考自定义叶片光照模型），Barré-Brisebois 叶片透光（行 1779–1816 公式）+ GGX 高光 + 阴影贴图 PCF/PCSS 接收 + `alphaTest` 深度裁剪；风摆（主风向 WNW、阵风相位 `gusts`、按高度比例弯曲与横向摆动公式行 1838–1968）写进叶片与枝干 VS；风摆树冠的 G-buffer velocity 按参考忽略自身微动，保持 G-buffer 干净。
  - **验收**：第五大道街景树列、Bryant Park、Central Park 三机位对拍树冠饱满度与透光感；统计树实例 draw call 数（应远小于树棵数，按参考空间桶/材质实例化合并）；确认树进入两级联阴影与 SSR/反射可见（树不再从反射里被粗暴隐藏，靠 SSR 上一帧历史自然反射树叶！——顺带检查批 32 的平面镜隐藏表是否已全部清理）。

- **批次 46：Rocketbox 骨骼行人 GPU 蒙皮 + 步态/动画混合 + 人群行为与骨骼 Ragdoll**
  - 新建 `PeopleMesh.as`：解析 `people-v2.bin` LOD0/1/2 顶点与索引（按批 33 记录的真实 header/skin 布局），建 Skinned 专用 VS 输入（position、normal、uv、joints4+weights4）；`people.webp` 以非预乘 RGBA 上传到 sRGB 采样材质（着色器读入后做 sRGB→linear 或按后端纹理格式 sRGB 转换核对，色域规则与参考 `texture.colorSpace = SRGBColorSpace` 一致），alpha 通道作为**染色掩码**按 `pedestrians.js` 的染色公式与 `people` header 平均亮度参数给上衣/裤子染色（每人/每实例通过 instance 属性传衣服两色，实现千人千色穿搭）。
  - GPU 蒙皮 LBS 公式：先按 `pedestrians.js` 中骨骼矩阵更新公式（bind 矩阵、parent FK、逆 bind 矩阵）算出每骨 `boneMatrix * boneInverse`，通过批 35/34 验证的通道传入：
    - 阶梯 1（先跑通，1 人 1 draw）：`UboWriter` 每 draw 把可见行人骨骼矩阵写进预分配 ByteArray（`N_bones ≤ 128`，16 KB 上限内）调 `setUniformBlock`；VS 内 `mat4 skin = sum w_k * uBones[idx_k]`（显式 4 次权重乘加展开，避免 GLSL 非恒定索引数组在某些老驱动的动态循环限制）。绑定姿态单测：权重归一、把全部骨骼设为 `bindPose * invBind`（即单位矩阵）时输出顶点与原始 position 最大误差 `< 1e-4`。
    - 阶梯 2（合批收口，同批必做以保 Web draw call 预算）：用批 34 `uploadTextureRegion` 每帧把全部可见行人的骨骼矩阵原位写进一张 `RGBA32F` 骨骼矩阵纹理（宽 `4*N_bones` 像素，高 `maxVisiblePeds`，1 行 1 像素 1 个 vec4；或用 UBO 大数组按 `instanceID` 索引，若 UBO 64 KB 能装下 `N_peds * N_bones` 矩阵优先 UBO 零纹理 fetch 延迟：64 KB 可容纳 `64 peds × 64 bones × 64B = 256 KB` 不够 64 人，所以用 `RGBA32F` 纹理 + `texelFetch` 最稳，矩阵数不限）。**用 `drawTrianglesInstanced` 一次画完同一 LOD 的所有行人**（instance attribute 传 `pedRow` 行号、衣服染色色、`modelOffset` 偏移矩阵或让骨骼矩阵已在世界/人局部空间表达后由 instance matrix 变换到世界），把可见 100–300 个行人压到 **3 次 draw（每 LOD 一次）**！
  - `PedAnimator.as`：移植 `gait.js`（160 行）与 `pedestrians.js` 的 clip 采样（`clips` Int16 反量化比例从 header/源码读、关键帧时间插值（四元数 slerp 用归一化 lerp 若参考也是 nlerp——以源码为准）、按父骨链 FK 累乘、`clipBones` 局部偏移合成），动作状态（站立 idle、走 walk、跑 run、交谈、打电话/手势、骑车姿态、玩家第一/第三人称身体动作）与过渡混合。编写 **Node 对拍测试**：把参考 `pedestrians.js`/`gait.js` 的姿态函数提取/驱动在同一 `(clip, time, blend)` 输入下输出每骨 4×4 矩阵，与 AS3 输出（程序打印摘要 hash/矩阵值到 stdout）逐骨比对最大误差 `< 1e-3` —— 用确定性数值钉保证动画姿势与原版一模一样，不靠肉眼看小人走没走顺。
  - 行为与碰撞升级：`pedestrian-system.js`（1,300 行）/`pedestrian-routes.js`（358 行）/`pedestrian-steering.js`（88 行）与现有 `Crowd/PedNav/PedRoutes` 做 diff 补齐新版差异；`ragdoll.js`（974 行）映射到 Rocketbox 对应骨索引（头部/脊柱/骨盆/四肢，读取参考骨名表），把 `building-collision.js` 的建筑/街具碰撞通道接回 `Ragdoll`（关闭批 24 撞墙跳过 collider 项），撞倒→布娃娃倒地→起身衔接回 `gait` 动画。
  - 阴影：行人进两级联阴影（蒙皮 VS 同样用于阴影深度 pass 画 shadow depth，用实例化批处理写深度）。**批 24 旧 §4「积木小人、放样几何缺失、行人无影、GPU 骨骼缓冲」全部关闭。**
  - **验收**：第五大道人行道与时代广场近景对拍：行人比例/服装染色/步态姿势自然且与参考同源；可见 150 人场景 draw call 增量 ≤ 6（3 个 LOD × 主/阴影视情况分别计）；Web 与 native 帧率实测。

- **批次 47：纯代码车辆几何、内饰与车漆重做 + 交通细节与碰撞粒子 + 公交/单车**
  - `Modelling.as`：完整移植 `modelling.js`（571 行）公共几何原语（横截面多边形 loft、曲线放样、路径扫掠 tube、lathe、倒角、光滑/硬边法线拆点、`merge` 合并与 attribute 生成），单元测试验证生成的顶点数/包围盒/法线单位长度与 JS 输出对拍一致。
  - `CarModels.as`：按 `car-body.js`（383 行）、`car-models.js`（148）、`car-parts.js`（472）、`car-specs.js`（421）为每个车型离线或初始化构建一次**共享几何模板**（车身壳、车窗玻璃独立子网格、内饰仪表台/座椅/方向盘可见内舱（源码 #43 标题 `inside and out` 明确说车内车外都做了！必须按源码统计内饰部件并建出，第一人称/近景能看见方向盘仪表！）、4 个可独立旋转车轮、后视镜、灯组、牌照框、出租顶灯）。AI 车流按车型分组实例化（每车型静态 body+gloss 实例属性），车轮单独一组实例化（位置随轮轴转动、前轮偏转角随转向变化，每车 4 实例 → 1 个车轮 Instanced draw 画全部车轮！这是参考或等价的高效实例化方式）。
  - 车漆材质：按 `tsl-materials.js` 行 1770 起 `Glossy vehicle paint` / `createLoftedCarMaterial` 移植 clearcoat 高光 lobe（批 38 BRDF 已支持 `BRDF_GGX_Clearcoat`）+ 金属/珍珠漆 base + 环境 `reflections` + PMREM；玻璃车窗用高 metalness/低 roughness 或 forward 透明反射；门贴/车牌 `7Y48`/`car-decals.js` 用 `assets` 或 canvas 烘焙贴图贴合曲面 UV（不再用平面薄盒贴片，关闭批 25/31 门贴/车牌旧登记项）；出租顶灯发光材质接时段开关并参与 Bloom。AI 车也有车牌/涂装（关闭批 31 无 AI 车牌项）。
  - `Traffic.as` 对 `traffic.js`（2,607 行）重 diff：车型分配、IDM、路口转弯、红绿灯、FDR/West Side 高速车流（坐标用新 `GEO` 数据补齐）、车-车 SAT 刚体接触推挤/旋转与撞车双闪计时（关闭批 23 车-车 SAT 项）、碰撞火花/烟雾粒子（实例化加色 billboard 粒子，写 `Dynamic` 粒子池，几百实例 1 draw）、车底接触阴影（`gOut` AO 或车底 AO 片——GTAO 现在已在接触处生成阴影，车底额外接触阴影面若参考有则照建）。
  - `bus.js`（246 行新版）公交几何 + 7 行 LED 路线牌图集与多 livery（关闭批 31 单一 `M15 CITY HALL` 项）；`bicycle.js`（165 行）单车车架管 loft、辐条轮圈、脚踏链条传动转动。
  - **验收**：追尾默认视角与 Times Square 对拍（重点看玩家出租车比例、后窗弧面、尾灯内构、车牌 `7Y48` 与顶灯、侧面反射天空/楼宇）：用肉眼对比参考 `ref-live-20s.png`，车辆不再像积木盒。记录每帧车辆 draw 总数与 p50/p95。

- **批次 48：直升机重做（含内饰与旋翼模糊）+ 载具动态灯进入延迟光照 UBO**
  - `helicopter.js`（1,094 行）全量移植几何（机身外壳 loft、有色/透明玻璃罩、座舱仪表台/座椅/操纵杆内饰、尾梁尾桨、滑橇/起落架、机腹灯、涂装 `N360NY` 按源码 decal 位置贴合曲面）与动态部件（主旋翼桨叶转速、旋翼扫掠半透明模糊盘材质：透明度/条纹随旋翼 RPM 与视角变化、旋翼 motion uniform 使 G-buffer velocity 或 forward 不受伪影影响、尾桨同样处理、起飞地面尘雾下洗粒子效果——源码若有下洗粒子/草吹效果逐条对照移植）。直升机放 G-buffer 还是 forward 按源码 `deferMaterials` 归属执行（透明玻璃罩放 forward）。
  - 动态点/聚光灯系统进延迟光照：从参考 `traffic.js`、`vehicle-lights.js`（79 行）、`street-details.js`、`controllers.js` 读出真实灯池上限与分配规则（车头灯 SpotLight 数量、警车红蓝 PointLight、玩家车灯、直升机探照灯、街面聚簇 Spot/Point），整理为 std140 `LightData` 数组（每灯 3–4 个 `vec4`：位置+range、颜色×intensity+type、方向+cosOuter、cosInner+参数），用 `UboWriter` 打包一次 `setUniformBlock` 上传；延迟光照 FS 循环内实现参考同款 `getPointLightInfo/getSpotLightInfo` 衰减公式（物理平方反比 + cutoff windowing 函数与 cone smoothstep 从 `lights_physical` / three TSL light 节点源码核对后照抄），循环前先按世界距离² > range² 或屏幕包围盒早退。车灯现在真正照亮前方湿沥青与水洼，警车红蓝灯染亮街面与墙，直升机探照灯扫过楼宇。
  - 顺带处理旧街面聚簇灯（`street-details.js` 的 PointLight/SpotLight 聚簇池）：合并进同一 UBO 灯管理器按距离/重要度池化（池上限 = 参考池实际容量），关闭批 23「车灯不照路面」与旧「约 240 聚簇实灯无 uniform 数组」§4。
  - **里程碑 M4 硬门**：车辆/行人/树木/直升机四大件全部换为新版模型；晚高峰/夜景车灯照亮湿路对拍通过；native D3D12 在复杂街景（Times Square 夜）保持 60 fps 目标（未达时给出 pass 级 profiling 并按白名单优化）；Web 全画质同步验证通过（`__ascErrors=[]`、帧率与画质参数记录）。

### M5 UI、地图、操控、音频与性能收口（批次 49–52）

- **批次 49：极简默认 HUD + 罗盘地标指针 + Esc 抽屉菜单 + 新版地图图层 + Barlow 字体**
  - 先用 CDP 在参考页自动导出 UI 规格 JSON（**不靠目测像素**）：抓默认 HUD 每个元素的 `getBoundingClientRect()` 与 `getComputedStyle()`（font-family/size/weight/letter-spacing/color/text-shadow/background/border/border-radius/padding/backdrop-filter/opacity），以及点开 `Esc` 菜单后所有 tab（Map / Vehicle / Time / Camera / Options 或源码实际 tab 名——以 DOM 为准）、所有 `button.choice` 文案与快捷键后缀（`Empire State Building`…、`Golden hour`…、`Walk 1`…）、触屏手刹按钮样式。把这份 JSON 作为本批布局常量表直接生成 AS3 常量。
  - 实现 `NycMinimalHud.as`（默认唯一显示的 HUD）：
    - 左上 `60 fps`（字号/字色按 computed style）；
    - 顶部 `NycCompass.as`：按 `compass.js`（154 行）原算法计算相机朝向罗盘方位字母与刻度游标（白线居中刻度）、地标菱形标记（未选中白菱形、选中/目标琥珀黄菱形如截图 `Times Square` 琥珀色），下方两行标签（名称白字 + 距离琥珀字，距离单位规则按源码：`feet` vs `miles`，如 `950 ft` / `0.4 mi`），地平线式滑入滑出/宽度按源码；
    - 左下 `getLocationLabel` 路口名（如 `5th Ave & E 37th St`，特殊位置如 `Central Park near 60th St` 格式按参考 `getLocationLabel` 实现逐行 port）；
    - 底部居中快捷键胶囊（黑半透明圆角背景 + 黄色键名 + 白色动作，文案随模式与菜单开合精确切换，参考 `interface.js` `controlHints` 与 `commonHints` 数组逐字抄）；
    - 右下大号速度数字 + `mph`（Walk 模式若源码隐藏速度表则不显示）；右上 `☰` 按钮点击开菜单（同时支持 `Esc` 开合；触屏设备显示手刹/控制键——用单点鼠标或 web `TouchEvent` 若运行时有则接，没有则用鼠标 down/up 驱动触屏按钮状态）。
  - `NycMenuDrawer.as`：按 `interface.js` 复刻 `Esc` 抽屉（标题栏、tab 栏、按钮网格、`.choice` 选中态高亮、底部通用键提示、`notify(...)` 浮动提示如切换相机/时段弹出的提示气泡——参考按键时屏幕中央或顶部短暂浮现提示文字的行为一并移植）。旧右侧大面板默认隐藏（改由调试快捷键或 URL 参数开启，保证开发调试方便且默认 1:1）。
  - 地图 `NycMap.as` 与步行小地图 `walk-map.js`：接入批 33 `geo-v2` 的全量图层（曼哈顿海岸/上下城轮廓/外区 boroughs 陆地与街网、69 码头、桥、中央公园草坪/园路/水体、plazas、地标琥珀地块），补沿路街名标注（若新版有锚点数据从新版取；若按折线求中心线段几何生成，按 `nyc-map.js` 的算法生成，关闭批 26 地图数据图层与街名标注旧 §4），新增步行模式下的 `walk-map` 视图（按源码挂点位置绘制）。
  - Barlow 字体按 §6.1 接入（优先内存 TTF Skia 注册小增强，落地前检查 `skia_text_glue.cc` 外部改动已合入；否则离线 Chrome 用 TTF 烘 BitmapFont 字库）。
  - **验收**：默认画面（不碰任何键）的截图与参考 `ref-live-20s.png` 整体构图并排：大面板消失、罗盘与地标距离对、左下路口名一致、底部提示一致；按 `Esc` 菜单截图与参考菜单截图对比各 tab 与按钮文案；web 键盘 `1/2/3/4`、`5/6/7`、`9`、`V`、`L`/`R`（以新版键位为准）CDP 实测通过。

- **批次 50：新版控制器与相机（Run/Sprint/Jump、手刹漂移、操控手感、相机参数与遮挡拉近）**
  - `controllers.js`（1,676 行）重写四模式细节：
    - 步行：默认键位提示从 `W S Run / A D Turn / Shift Sprint / C Walk / Space Jump` 按实际模式状态显示，走路/奔跑/疾跑/慢走速度常量与加速度/减速度、跳跃初速与重力、人物旋转平滑、碰撞体半径与建筑碰撞（`building-collision.js` 一致）、第一人称视角时隐藏自身头部防穿模或按源码处理；
    - 驾驶：`Space Handbrake` 手刹漂移物理（后轮侧向抓地力下降、横摆阻尼、反打修正、漂移角上限、手刹时刹车灯亮）、`B` 鸣笛（接现有声音）、上下车交互键（按源码）、车辆碰撞对玩家速度回弹与俯仰/侧倾悬挂反馈（关闭批 24/25 悬挂与侧向冲量旧项）；
    - 骑行：脚踏踩踏/滑行阻力/车把倾斜倾角/弹起特技键（若源码有，从 `interface.js` 提示表核对后实现）；
    - 飞行：直升机总距/俯仰/偏航/翻滚（键盘 W/S/A/D + 源码辅助键，从 `controlHints` 与 `controllers.js` 提取完整键表），旋翼 RPM 与起飞悬停逻辑，探照灯/航灯控制键。
  - `cameras.js`：11 个 `CAMERA_PRESETS` 精确 fov（56/60/68/52/48/58/50/52/52/46/50）与 category（`follow` vs `scenic`）；`SPEED_FOV=0.35` / `SPEED_FOV_MAX=14` 动态广角；`NEAR=0.35`、直升机座舱 `COCKPIT_NEAR=0.14`；orbit 灵敏度 `0.0065` / `0.005` 与 pitch clamp `[-0.32,0.68]`、默认 `orbitPitchOffset=0.09`、V/Shift+V 循环预设；`keepInView` 建筑遮挡拉近（`closeness` 与 `entity.position + eyeY` 公式行 179 附近）避免追尾镜头穿墙。
  - 键位映射全面按 `3c90d3d` `interface.js` 的实际 key handler 重做（**不要沿用批 25 旧键位表**——新版加了 `C Walk`、模式数字键 `1-4`、相机数字键 `5-7`、地点快捷 `8/9/0`、手刹 `Space` 等具体映射以源码 switch 为准）。`web_glue.cc` 键盘已接（阶段 512），数字键、Space、Shift、方向键、Esc 的 preventDefault 行为已就绪，只需在 web 页确认 `Esc` 不被浏览器全屏吞掉（不在全屏则无问题）。
  - **验收**：键盘逐项 CDP 实测 Walk/C/Shift/Space 步行与跳跃、驾驶 Space 漂移、B 鸣笛、模式 1–4 切换、相机 5–7 切换、Esc 菜单开合；断言 `__ascErrors=[]` 且车辆手刹时横摆角/横向滑移与参考同输入序列数值趋势一致。

- **批次 51：音频重做（新版合成器离线 PCM 库 + 多通道交叉淡化 + 双耳 HRTF 预卷积）**
  - 用 Node 在本地直接 import/执行参考 `audio-synthesis.js`（534 行）与 `audio-vehicles.js`（640 行）的纯 DSP 合成函数（若其中函数内用 `AudioContext`/`OfflineAudioContext` 节点图，则在无头 Chrome 页面里用 `OfflineAudioContext` 运行参考原始节点图**离线渲染导出精确 PCM Float32 样本**！**这个技巧比手抄 DSP 公式强得多**：`OfflineAudioContext` 是浏览器标准接口，原版的滤波器/增益包络/振荡器图原封不动跑，渲染输出 PCM 字节存成我们打包的音频资源——连引擎/警笛/风声的滤波器频响都与原版一致！）。把需要在连续参数（rpm、油门 load、滑移率）下平滑变化的声源，在参数网格点上用 `OfflineAudioContext` 离线渲染成无缝循环 PCM 数组（例如 rpm 24 个对数/线性档 × load 2 档正弦交叉淡化对；转速变化由两个相邻循环样本 `SoundChannel` 音量交叉淡化或SampleData 回放时连续振幅混合实现；受 `flash.media` 无 playbackRate 限制处，rpm 细档加密到 24–32 档 + 相邻交叉淡化后，人耳听感平滑度远超批 27 的 6 档硬切）。
  - 地面材质脚步（`audio-footsteps.js`：柏油/混凝土/草地/水洼不同脚步样本集 × 轻重）、发动机启动/换挡瞬态（`load` / gear transient）、小设备池 `{6,1,5}` 与大设备池 `{8,2,8}` 规则（若运行时 SoundChannel 并发上限允许按参考池设置，实测 `flash.media` 声道池上限）接入 `CityAudio.as` / `AudioSynth.as`。
  - `audio-acoustics.js`（106 行）距离衰减/空气截止：空气高频衰减没法对实时 stream 做滤波时，用「同一声源预烘高频衰减低通版本 PCM + 按距离交叉淡化干声与低通声」模拟 `airCutoff`（两通道音量比随距离算），比只做线性音量衰减更接近原声学效果。`PannerNode` HRTF：若参考用了 HRTF，离线用 `OfflineAudioContext` 的 `PannerNode`（`panningModel='HRTF'`）在 16 个水平方位（±22.5° 间隔）各渲染一段参考白噪/粉噪/发动机特征脉冲响应（HRIR），得到 16 组**双耳立体声 IR**；运行时对主要点声源（发动机/警笛/喇叭）预生成 16 方位卷积后的立体声循环样本，按相对相机方位在相邻 2 个方位的立体声通道间交叉淡化——**用立体声 SoundChannel 就能还原很强的双耳前后/左右方向感**（仍需 pre-check 我们的声音播放是否支持立体声双声道 PCM 不被 downmix 成单声道：批 51 先做立体声播放单测；若 `flash.media` 只放单声道混合或立体声字节解析受限，退化为纯 stereo pan + 距离音量并如实登记进 §9）。
  - 音效开关键位按新版（默认 `N` 或菜单按钮，键名持久化仅会话内，`localStorage` 进 §9）。
  - **验收**：各模式切换能听到对应引擎/轮胎/链条/旋翼声，声像随车辆左右移动改变，警笛/脚步/喇叭触发正确无爆音；`N` 静音切换与提示 UI 同步；记录播放声道峰值数无异常爆音。

- **批次 52：场景剔除 / 遮挡查询 / LOD 收口 + Web 全画质性能攻坚**
  - 对照 `scene-culling.js`（466 行）复核对象层归属（`G_BUFFER_LAYER` / `FORWARD_LAYER` / `DEFERRED_LAYER` / `LIGHTING_LAYER` 等价掩码）与各距离段的细节组开关（街具桶、店面桶、消防梯、空调、檐口、屋顶水塔等按源码距离表逐像素/逐桶切换），消除近处突然弹出或远处画过多小三角的浪费；`scene-culling` 的阴影代理与遮挡集合完整对齐。
  - 若批内 Web 全画质帧率未达标，按 §7.1 白名单顺序攻坚：① profile 打印各 pass 耗时分解（全屏 pass 数、每 pass draw 数、G-buffer draw 数与三角形数）；② 实例化合批压 draw（橱窗内景/招牌/消防梯/外区小件检查是否有遗漏的非实例化逐个 draw）；③ NSR 状态/uniform block 缓存优化（同材质连续 draw 不重传未变 UBO 与 sampler 状态）；④ 若 draw/vertex 仍超标，给 `Context3DNative` 补 GPU occlusion query（D3D12 `D3D12_QUERY_TYPE_OCCLUSION` + WebGL2 `ANY_SAMPLES_PASSED`），移植 `occlusion-culling.js`（`CELL=300`、`MARGIN=2`、`HIDE_AFTER=3`、`CUT_DISTANCE=15`、`CUT_COS=cos(0.35)`），并写一个 A/B 遮挡正确性测试（先隐藏某组，再瞬移相机到能看到该组的位置，断言同帧或 1 帧内恢复显示且对拍无丢楼）。
  - 全程画质红线锁死（§7.1），在 A/B 机上复测确认优化前后**静态图 PSNR 不下降 > 0.2 dB / MAE 不上升 > 0.2**（证明优化没有改变画面输出）。
  - **里程碑 M5 硬门**：默认与菜单 UI 和参考并排难分辨；操控与四模式可用；新版音频可听；Web 全画质帧率数据完整呈报，若仍未到 60 附具体瓶颈与已做等价优化清单（未达标项显式标黄，绝不标 ✅）。

### M6 终验收与发布（批次 53）

- **批次 53：全机位矩阵终验收、旧遗留清单核销、Web 全画质发布与文档收口**
  - 跑满 §8 的 16 个 A/B 基线用例（全部同时测 native D3D12 与 web Chrome WebGL2 两后端），每个用例记录 Tier A 数值对拍结果、对参考 `samples=1` 的 Tier B 指标、对参考默认 4×MSAA 的 Tier C 指标与 diff 热力图。全部达到 §1.4 阈值（未达标项逐个人工审查根因，若是代码缺陷继续修到达标，若是 §9 已列平台物理硬边界且指标仍达阈值则注明）。
  - 逐项核对旧 `threejs-gap.md` §4（附录 A）中哪些已经被 33–52 批关闭、哪些仅剩 §9 中的平台项，把已关闭项从活跃差距表移除，旧表保留在附录 A 不动。
  - 同步 `asaot3d/README.md` gallery 说明、`apps/nyc-m36/README.md`（顶部简介更新为新版本状态，移除「3384 栋中城 / 盒体车 / 480 积木人 / 平面反射 / 右侧大面板」等过时描述，换成新版真实指标与授权声明）、`tools/web-demos.json` 中 `nyc-m36` 卡片 blurb 更新。
  - 重编并发布 web 全画质包：`build-web.cjs --only nyc-m36` + `verify-web.cjs` + CDP 键盘实测 + 线上 GitHub Pages 增量发布（用基于 `origin/gh-pages` 的增量 worktree 提交方式只推 `nyc-m36/`、`demos.json`、`index.html`，避免全量 304 MB orphan 推送超时；并把增量发布脚本固化成 `tools/publish-web-delta.cjs` 纳入仓库，修掉旧 `publish-web.sh` 的 `\r\r\n` 行尾损坏问题），线上 URL 实测通过。

---

## 9. 固定机位 A/B 基线集（坐标来自 `3c90d3d` 离线解包与 `cameras.js` 源码）

### 9.1 A/B 对齐规程（消除人为噪声，保证比的是实现而不是随机数）

1. **窗口与像素尺寸**：1440×900、DPR = 1（CDP `Emulation.setDeviceMetricsOverride({width:1440, height:900, deviceScaleFactor:1, mobile:false})`）；native 窗口客户区也设为精确 1440×900（用引擎窗口尺寸设置 API/环境变量，启动后打印 back buffer 宽高断言相等）。
2. **冻结时间与相机**：参考端 A/B 模式接管 `cameraSystem.update` 为固定 `camera.position.copy(pos); camera.up.set(0,1,0); camera.lookAt(look); camera.fov=fov; camera.updateProjectionMatrix(); camera.updateMatrixWorld(true)`，`elapsed` 固定为 `0`（使 scenic `sway/pan/drift` 全为源码在 `elapsed=0` 的值，或者直接由覆盖矩阵忽略 sway）；我方同样直接设相机 position/look/fov 并禁用平滑跟随。
3. **动态体与随机种子**：A/B 模式下交通车/行人有两种模式，必须注明当前用哪种：
   - **环境定版模式（默认主指标）**：把玩家/相机放到目标 pose，交通与人群以固定 `mulberry32` 种子从初始加载状态步进固定 `K` 帧（如 `K = 90` 帧、`dt = 1/60`，即模拟 1.5 秒后的车/人位置），参考与我方各自模拟——**注意两边交通 AI 代码在批 47 前不完全一致，车辆位置会有差！** 所以 **M2 阶段（批 36–40）主指标用「清空移动车辆/行人动态体（两边都隐藏车与行人网格）」的纯建筑/地面/光照/反射 A/B**，把动态体差异完全隔离掉；**M3/M4 各模块验收用车/人单独特写机位（近处测试个体固定 spawn 在同一坐标与姿态）+ 满场景视觉对比**；**批 53 终验再跑「含车流人群但允许车辆位置差异」的全景视觉指标**（此时 PSNR 阈值对含车场景适当以背景建筑 ROI + 非车像素掩码 MAE 考核，或按车辆像素掩码剔除后算建筑/路面指标，并在 metrics.json 同时报告全图与掩码后两套数值，绝不只报一个好看的分）。
   - 这是非常重要的一条诚实方法论：如果车停的位置两边不一样，拿全图 PSNR 评光影管线会得出假结论；**先 mask/移除动态体校准渲染管线，再校准动态体本身**。
4. **预热与历史收敛**：每个机位切 pose 后连续以固定 `dt = 1/60` 步进 **90 帧**（1.5 秒，足够 `ADAPTATION_TIME = 0.6` s 的指数曝光收敛 99% 以上，且 SSR 上一帧历史早已是同一静态画面），在**第 90 帧之后**抓图。预热开始前把参考 `ssrPass` 噪声 index 复位到固定值（若可经句柄访问则复位，不可访问则两边固定从加载后第 0 帧起走固定步数，保证 frameId 一致）。
5. **曝光收敛加速与锁定**：参考 `applyPreset` 后 `settling = 3`（第 1 帧 adaptation=0、第 2–3 帧 adaptation=1 直接跳到 target），我方 `LightPresets` / 后处理实现同一 `settling` 逻辑，使前 3 帧行为也一致。

### 9.2 基线机位表（16 个用例）

坐标系与参考完全一致（x 东向沿网格，z 南向，y 向上，单位米；heading=0 朝南 +z，π 朝北 −z）。scenic 机位值是 `cameras.js` 中 `desiredPos` / `desiredLook` 代入 `elapsed=0` 的结果（`chryslerGCT` 的 `sway = cos(0)*2.5 = 2.5` 已计入 x；`drone` 的 `angle = 0 + 0.65`、`alt = 330 + cos(0)*90 = 420` 已代入精确三角函数值，harness 也可直接用源码数值表达式计算后打印）。

| ID | 名称 | pos (x, y, z) | look / 朝向 | fov | 时段 preset | 主要考核内容 | 建议启用里程碑 |
|---|---|---|---|---|---|---|---|
| **A01** | 第五大道南向街谷（5th & 42nd 望 ESB） | `(0, 6.5, -20)` | look `(-60, 150, 686)` | 48 | `golden` | 幕墙/砖石立面、玻璃反射、街谷 AO、PMREM 天光、远景雾 | M2 起 |
| **A02** | 时代广场十字路（Duffy Sq 望 One Times Sq） | `(-603, 5.5, -290)` | look `(-566, 40, -40)` | 58 | `golden` | 广告牌 `billboard-ads`、橱窗内景、玻璃幕墙、红绿灯与街具 | M2/M3 |
| **A03** | 时代广场夜景（同 A02 位置） | `(-603, 5.5, -290)` | look `(-566, 40, -40)` | 58 | `midnight` | 自发光 Bloom、屏幕彩光 3D 体染地、湿路积水 SSR/建筑反射、车灯 UBO、灯泡框 | M2–M4 |
| **A04** | 时代广场 Blue hour（同 A02 位置） | `(-603, 5.5, -290)` | look `(-566, 40, -40)` | 58 | `twilight` | twilight `LOOKS`（exposure 1.06, key 0.06, bloom 0.28/th 1.05）与天空过渡 | M2 |
| **A05** | 克莱斯勒 + GCT 街角（Park & 42nd） | `(302.5, 9.5, 95)` | look `(470, 120, -50)` | 50 | `golden` | 地标退台与 Chrysler 王冠材质、Park Ave 街谷透视、 taxi/车阵 | M3 |
| **A06** | ESB 86 层观景台俯瞰 | `(-58, 322, 660)` | look `(420, 150, -200)` | 52 | `midday` | Midday `LOOKS`（exposure 0.42, th 1.35, bloom 0.18）防过曝、城市屋顶/退台 LOD、远景 aerial fog | M3 |
| **A07** | Bryant Park 草坪望 NYPL | `(-259.5, 3.17, 83.5)`（lawn 初值推算，批 33 用参考 `__ab` 读回实际 `lawn` 后固化） | look `(125.8, 70, 23.5)`（随 lawn 同步校正） | 52 | `golden` | 草地 canopy 防青 Fresnel、长椅/树池/地铁口、人群模型、树木透光 | M3/M4 |
| **A08** | 中央公园南端树冠望 Pond | `(-70, 26, -1425)` | look `(-250, 6.5, -1690)` | 52 | `golden` | LiDAR 地形起伏、水体 IFFT 波纹与反射、树冠层次、园路贴合 | M4 |
| **A09** | 东河上空望 FDR / Queensboro / 天际线 | `(1640, 60, 60)` | look `(150, 150, -150)` | 46 | `golden` | 水面波纹/太阳高光、桥几何、外区建筑与树 impostor、长距雾 | M4 |
| **A10** | 高空无人机鸟瞰 Midtown | `(633.1803, 420, 685.7342)`（精确值由脚本算 `cos(0.65)*720+60`、`sin(0.65)*720+250`） | look `(60, 160, 250)` | 50 | `midday` | 全岛天际线退台/斜屋顶/塔冠完整度（对标 `ref-live-drone.png`） | M3/M4 |
| **A11** | 默认开局追尾玩家出租车（对标 `ref-live-20s.png`） | 由参考开局 spawn 实测后锁定（街牌实测 `5th Ave & E 37th St`；出生点 `empire` 落点 `x=3.70, z=477.00, heading=0`） | 参考 chase 相机在 `heading=0` 追尾位（`CAMERA_PRESETS.chase` fov 56 与 offset 公式，harness 落死后打印实际 pos/look 写死进配置） | 56 | `golden` | 玩家出租圆润车身、clearcoat 车漆、`7Y48` 车牌、顶灯、路面标线与沥青纹理、极简 HUD + 罗盘 | M4/M5 |
| **A12** | Times Square 低机位广角看车与人（传送 `timessq` 落点） | 落点 `(-581.50, 0, -324.10)`，`heading = 0`（harness 落死后记录 chase/low-angle 相机精确 pos/look 并锁死） | 固定 chase 机位（Low angle `action` fov 60 对照另存） | 56（另跑 60） | `golden` | 车辆侧面轮廓与后视镜、行人 Rocketbox 比例/步态/染色、斑马线与橱窗深度 | M4/M5 |
| **A13** | Manhattanhenge 34 街正对落日（`henge` 传送） | `(233.10, 0, 636.90)`，`heading = -π/2` | 锁定 chase 相机 pos/look（朝西落日在街尽头） | 56 | `golden` | 金色大道落日、长影穿透街谷、大气 Mie 相函数雾前向散射光晕、PCSS 远影 | M2/M3 |
| **A14** | One World Trade Center 仰望（`owtc` 传送） | `(-305.7, 0, 5210)`，`heading = 1.152572`（`atan2(101.7, 45.2)`） | 锁定 chase 相机 pos/look | 56 | `midday` | 下城 WTC 塔冠、玻璃幕墙反射天空与周边楼、广角畸变 | M3 |
| **A15** | 直升机驾驶舱视角（`pov` 机位） | 直升机定点悬停于 `(0, 120, 200)`（A/B 固定玩家直升机坐标，朝向正南） | 第一人称 cockpit 相机（`CAMERA_PRESETS.pov` fov 68，`COCKPIT_NEAR=0.14`） | 68 | `golden` | 座舱内饰、玻璃反射、旋翼扫掠盘与运动模糊、总距控制后的视场稳定 | M4 |
| **A16** | 夜间平视同向 `twilight` 第五大道 | `(0, 6.5, -20)` | look `(-60, 150, 686)` | 48 | `twilight` | 傍晚路灯/招牌亮起时刻（源码 `shop signs ... come on with the evening` 阈值规则）、室内亮窗 warmth 分布 | M3 |

`A11`/`A12`/`A13`/`A14` 四个追尾/落点机位的精确最终 `pos/look` 在批 33 台架搭好后从参考 `camera.position` / `cameraSystem.currentLookAt` 读取一次并**硬编码进 `ab-baselines.json`**（之后回归不再实时求参考相机，直接读固化坐标，避免参考控制器细微改动导致坐标漂移）。上表给出的是计算起点与精确的 `heading`/fov/seed 落点参数。

---

## 10. v2 遗留登记表（只收真正平台/物理限制项；每批关闭旧项从这里同步）

以下项目在立项时就明确难以或不可能达到 bit 级一致，给出缓解方案与影响范围；**除此之外，凡因「我们还没写 / 嫌麻烦」未做的功能一律不准进本表**，只能写进批次计划未完成项或 §9 未完成状态，防借「平台限制」之名行降级之实。

| 项 | 平台 / 物理原因 | 缓解措施（已纳入批次） | 残余差异 |
|---|---|---|---|
| 4×MSAA 子样本逐一 `load(coord, i)` 与平面斜率延展合成 | D3D12 后端 `setRenderTargetSamples` 未实现（返回 0）；WebGL2 GLSL ES 3.00 无 `sampler2DMS` | P1 用参考原生 `samples=1` 分支 + FSR1 EASU 边缘重建；P2 有指标依据时可上 1.5×（2×2）SSAA | 几何亚像素轮廓边缘与参考 4×MSAA 非逐像素相同（静态指标仍须达 §1.4 Tier C 阈值） |
| SSR 上一帧历史重投影与噪声相位的瞬态差异 | 时域历史缓冲内容依赖过去帧轨迹；`hash`/IGN 对屏幕坐标与帧号极敏感 | 固定步进 90 帧 + 复位噪声计数器使静态 A/B 收敛一致；自由运行中保持公式一致 | 相机急转/遮挡刚露出的前 1–3 帧反射边缘过渡可能有轻微颗粒/历史差，稳定画面收敛 |
| HLSL `d3dcompiler` / Tint WGSL 浮点收缩与导数微差 | 两家编译器指令选择、FMA 收缩、`sin/cos/pow` 近似与 `fwidth` 四边形差分不完全相同 | 核查并尽量开启 HLSL `D3DCOMPILE_FP_CONTRACT_OFF`（批 34）；噪声用参考的 256² 表晶格而非大数 `sin` | 局部像素亮度差通常在 ±1/255 量级，统计 PSNR 达 Tier B/C，但无法全图 bit=0 |
| 跨会话 `localStorage` 玩家位置/相机/声音开关持久化（`savePlayerState` 每 5 s） | AS3 运行时无 Web `localStorage` / `SharedObject` 落盘内建 | 会话内状态保留完整；若后续补 `SharedObject` 落盘（或 web `EM_JS` 存储胶水扩展）可再接通 | 关闭重开应用不恢复上次停车位置与声音开关（不影响同一次会话任何视觉与操控） |
| `AudioWorklet` 实时连续波形变调 / 卷积混响自动化 | `flash.media` `SoundChannel` 无 `playbackRate`、无实时滤波节点、无 worklet | `OfflineAudioContext` 离线渲染参考原节点图的 PCM 库 + 多档相邻交叉淡化 + 低通预烘版距离淡化 + 16 方位 HRTF 预卷积立体声样本（若立体声 PCM 通道验证通过） | 引擎极速拉转速时音色过渡为近似连续而非物理波形逐周期连续；混响/多普勒为预烘近似，听感接近但波形非逐样本一致 |
| 实体手柄 `Gamepad` 输入与多点触控 `pinch` 捏合 | 当前 AS3 绑定层无 Gamepad 轴事件与多点触控 identifier 事件（web 触屏可后续接 `TouchEvent`） | 键盘鼠标全量对齐；屏幕触控手刹/按键支持鼠标点击与单点触控（若运行时有 TouchEvent 则直接接） | 实体手柄摇杆与双指捏合缩放默认不可用（列入后续可选平台增强，不阻塞视觉与键鼠 100%） |
| 参考站未来继续更新（超过 `3c90d3d` 的新提交） | 线上仓库活跃，主分支随时会变 | 本项目钉死 `3c90d3d` 作为「几乎 100% 对齐」的固定目标并交付；之后如需追新版，另开 diff `3c90d3d..<new>` 的小批增量对齐 | 线上网站将来若更新到更新 commit，我们的目标版本仍是 `3c90d3d`，不静默跟漂 |

---

## 11. 风险登记与预案（实施前已知的高危点）

| 风险 | 触发信号 | 预案 |
|---|---|---|
| **G-buffer / 延迟材质 TSL 体量巨大（4,037 行 `tsl-materials.js`）**，逐行人工翻译易漏分支或写错坐标系 | 某样式窗户朝向不对、45° 转角墙法线翻轴、砖缝比例拉伸 | 严格按 `tsl-materials.js` 的 `facadeFrame`（行 322 注释专门解决世界/视图法线往返导致 45° 主墙轴跳变）与 UV 米制坐标函数翻；每样式先过 `samples=1` G-buffer albedo/normal 单独对拍，再开光照，不跳步。可分 2 个批次内部子阶段（42a 砖石两样式、42b 幕墙三样式）在同一批次内分段验收 |
| **WebGL2 复杂 GLSL FS 编译超时或指令数/寄存器溢出** | Chrome shader 编译失败 `getProgramInfoLog` 报错，或单 FS 编译 10 s+ | 按样式拆 program（每样式独立 program 而非一个巨型 switch uber-shader）；关闭不必要的材质宏分支排列组合（不用三.js 那种材质变体爆炸，我们 5 样式 + 少量 flag 控制在 ~24 个 program 内）；复杂循环用固定上界 `for` 方便展开 |
| **首屏与换机位卡顿 / shader PSO 编译卡顿** | 首次看到某立面或下雨湿路时帧时间飙到 300 ms | `shader-warmup.js` 等价预热 + 加载期 1×1 离屏预热全部 program（含阴影 VS、G-buffer FS、forward FS、后期 FS 全套变体），等 fence 完成再放行（参考 611 批预热就是这么做的） |
| **D3D12 MRT / 多附件 / 浮点深度 FBO 兼容或状态残留** | FBO incomplete 打印、画面黑、深度意外关闭 | `DeferredPipeline` 集中管理 pass 状态：每 pass 显式设 viewport/scissor、depthTest/depthWrite/blend/cull、清屏目标；`setBackBuffer` 后恢复主 pass 状态（用单测先验证后端切换目标时这些状态是否自动重置——**若后端 `s3d_native_set_targets` 不自动重置 viewport 到目标尺寸，批 34 顺手在后端 `s3d_native_set_targets` 里把 viewport 设为目标尺寸**，这是后端该做的合理职责，避免上层每次手动算）。批 34 单测覆盖此点 |
| **UBO std140 布局手写错位** | 灯颜色全乱、骨骼位置爆炸 | `UboWriter` 提供 `mat4`/`vec4`/`vec3`（强制按 16 B 对齐，不写裸 float 连排，数组只用 `vec4`/`mat4` 元素——把 `float` 参数打包进 `vec4` 分量里传递，**彻底绕开 std140 float 数组 16 B 步长坑**），配矩阵/向量已知图案上传回读单元测试 |
| **像素吞吐与 draw call 在 Web 端放大** | Web 帧率远低于 native 而同画质参数未变 | 按 §7 白名单逐项 profile 归因（区分是 CPU 提交瓶颈还是 GPU fragment 瓶颈：把全屏 pass 画到 1/4 大小对比耗时比例——若大幅变快是 GPU fill 瓶颈，若几乎不变是 CPU draw/uniform 瓶颈），只对对应层做等价优化 |
| **并行会话修改冲突** | 工作区出现非本批的 `M` 文件（当前已知 `as3compiler` 的 `test/unit/display.ts` 与 `vendor/skia_text_glue.cc`） | 每批开工先 `git status` 记录现场，提交只按文件清单显式 `git add`；不跑 `git checkout .` / `git reset --hard` / `git stash` 清理他人改动；`publish-web` 前检查 `site/` 是否含其他 demo 的并行更新，增量发布只替换 `nyc-m36/` 等本 demo 文件 |

---

# 附录 A：旧基线 c6426ce 差距档案与批次 1–32 执行记录（历史归档，不再作为对齐目标）

> 以下原样保留自 v1 版 `threejs-gap.md`（基线 `c6426ce`），其中的「1./2./3./4.」编号属于旧文档，与上文 v2 章节无关。旧 §4 表里部分「不可实现」原因已被后续引擎能力（std140 UBO `setUniformBlock`、6 通道 MRT、可采样深度、Web 键盘通道阶段 512 等）与 v2 计划推翻，请以 v2 正文 §4、§5、§8、§10 为准。

## 1. 差距总览

| 域 | 参考规模（源码事实） | 我们的现状 | 评级 |
|---|---|---|---|
| 世界数据 | 全岛 37,353 栋、70,680 棵行道树、530 地铁口、2,691 街区、132 街 + 22 大道、25 码头、6 桥、19 塔群、18 签名塔 | 中城窗口 3,384 / 1,213 / 136 / 354 / 32 + 15 | **D**（范围小 10×） |
| 建筑 | 5 种立面样式按建造年代（2 砖石 + 3 幕墙）全程序化着色器：窗格/砖缝/腰线/空调机位/视差室内/亮窗概率 | 21 批已对齐：5 样式按年代逐位复刻（2258/489/308/178/151）+ 每样式 256×512 立面 tile（砖缝/腰线/AC/亮窗/warmth）+ 屋顶檐口 7000 / HVAC 1149 / 脚手架 196 实例；视差室内 / canyon AO / 转角石垛登记 §4 | **B**（贴图烘焙 vs TSL 逐像素） |
| 街面物件 | 信号杆 + 行人信号 + 路名牌 + cobra 路灯 + 铸铁路灯 + 28k 灯杆 + 蒸汽筒 + 地铁口实体 + 热狗车 + 消防栓 + 邮箱 + 树池篦子 + 6 片 god ray | 19 批（地铁口/热狗车/树池/消防栓）+ 20 批（信号杆整套/行人信号与时钟/路名牌贴图/cobra 与铸铁灯 1,358 + 3,879/god ray ×6）；缺广场长椅花池（归 28）与 ~240 聚簇实灯（§4） | **B** |
| 树 | 3 种 × 2 变体 × 3 LOD，4 叉叶簇卡片 + 风摆 + 透光，按 200 m 网格实例化 | 1 种 × 3 变体，8 张交叉卡 + 顶盖，焊死 | **B** |
| 车辆 | 200 车 + 12 公交循环再生、6 种车型（放样车身）+ 警车/绿出租、IDM + 路口转向 + 红绿灯 + 转向灯/刹车灯/警灯 | 2,100 辆，3 种配色，盒 + 梯形舱 + 圆柱轮，车道直行 | **C**（系统） |
| 行人 | 480 个 15 骨人物、34 vec4/人 GPU 姿态、IK 步态、过街排队、避让、交谈、撞倒 → 17 点 ragdoll → 起身 | 1,260 个 5 盒方块人，步态只有相位 | **C** |
| 光照 | 4 个时间预设（golden 6°/19:50、midday 71°/12:57、twilight 月 8°、midnight 月 22°）+ 2 s 过渡 + 两级联阴影 + ~240 聚簇灯 | 22 批已对齐：4 预设精确常量 + 2 s 混合过渡（`LightPresets` / `SkyRig.applyLightState`：光/半球/天穹/雾/interiorGlow/湿路/探针）；24 h 时钟保留；两级联阴影与 ~240 聚簇灯见 §4 | **B** |
| 后期 | SSR(0.5) + GTAO(2.0 m) + FSR1 + bloom + split-tone/对比/饱和/暗角 + ACES；每个预设一套 LOOK | FS 内直接 ACES（6 算子可切）+ 自己的平面反射/探针；22 批把 4 套 LOOK 常量收进 `LightPresets`，exposure 折进光常量，屏幕空间 LOOK（对比/饱和/平衡/暗角/bloom）登记 §4 | **B** |
| 相机/控制 | 4 玩家模式（走/车/自行车/直升机）+ 3 跟随相机 + 8 场景相机 + 拖动/滚轮 orbit | 25 批已对齐：4 模式（独立物理 + 实体模型）、3 跟随 + 8 场景共 11 机位、orbit 参数（0.0065 / −0.32..0.68 / 0.45..2.4 / 4 s 回中）、9 传送、参考键位；放样玩家车身 / 手柄触屏 / localStorage → §4 | **B** |
| UI/地图 | DOM HUD（品牌/工具条/传送/街牌/小地图/模式切换/速度表/相机切换）+ 全屏地图（缩放/平移/搜索/传送） | 文本 HUD + asaotui 面板 + 172 px 迷你地图 | **B–C** |
| 音频 | 全程序化 WebAudio：风床/引擎 5 档/警笛/喇叭/碰撞/脚步/人声/信号滴答 + 3 射线遮挡 + 多普勒 | `AudioSynth` + `CityAudio`（27 批）：全部音色 PCM 预烤 + 10 Hz tick + 池 {8,2,8} + 事件 + 距离淡出 / 声像 | **B**（无变调 / 多普勒 / 遮挡射线 → §4） |
| 剔除/LOD | 分块距离剔除 + 阴影代理 + 细节 560 m 流式 | 无（静态焊死，frustumCulled=false） | **C** |

评级：**A** 已对齐 · **B** 近似/缺项 · **C** 系统级差距 · **D** 量级差距。

---

## 2. 逐域明细

### 2.1 世界数据与城市几何

| 项 | 参考（file:line） | 我们 | 差距 |
|---|---|---|---|
| 建筑数据 | `building-geodata.js` NYB1：37,353 栋，`height` 1 m、`decade`、带天井 `holes`；每栋单高度挤出到 `h+0.22` | `gen-nyc.cjs` 已解析同一二进制，但按 `WIN` 裁剪到 3,384 栋；`year` 字段已有 | 需全岛重生成（不动代码即可扩窗） |
| 建造年代→样式 | `buildings.js:338-346`：`year<1945 → 0/1`（0.8 概率石灰岩，0.2 红砖）、`<1980 → 0/3`、否则 `2/4`（0.6/0.4）；`year=0` 当现代玻璃 | `CityBuilder.bucketFor(height, year)` 4 桶（高 ≥120 或 ≥1975 → 玻璃 …） | 样式规则与数量都不同 |
| 街道/大道 | 132 编号街 + 22 大道（含 Riverside/Manhattan/St Nicholas/大学/ Irving…）+ 2 滨河高速（West Side Hwy 28 m、FDR 26 m） | 32 + 15，窗口裁剪；无高速 | 数据 + 高速几何 |
| 街区 | 2,691 个 curb island，每块带 `poly/rects/frames/park/median` | 354 个多边形，无 rects/frames/median | 数据 |
| 中央公园 | 围栏 + 石块围墙 + 9 片草坪 + 7 片水域 + 217 条园道 + Gapstow/Bow 桥 + The Mall + Bethesda 喷泉 + 5 块片岩 + Belvedere 城堡 | 1 片绿地多边形 | 缺整套 |
| 小公园 | Madison Sq / Union Sq / Washington Sq（拱门）/ Tompkins + genericParks（11 m 抖动树格、34 m 灯） | 3 片绿地 | 缺 |
| 广场 | Times Sq / Herald Sq 花岗岩长椅与花池；Duffy Sq TKTS 红色玻璃台阶（27 级）+ 玻璃售票亭 + 神父铜像 | 无 | 缺 |
| 滨水 | 护岸、双向绿道、15.2 m 高速横断面 + Jersey 隔离墩 + 双臂路灯、South St 高架、Battery 公园与 Castle Clinton、25 座码头 + 船只 | 无 | 缺整套 |
| 地标 | 11 个手工模型（见 §2.2） | 无（按轮廓挤出） | 缺 |
| 外围 | boroughs（Brooklyn/Queens/Bronx/SI/NJ 轮廓）、Palisades 高度场、19 塔群 + 18 签名塔、自由女神/埃利斯岛/总督岛、6 桥、罗斯福岛缆车 | 无 | 缺整套 |
| 地形高 | 人行道 0.22 m（我们 0.15）、中央公园 1.24、Bryant 草坪 0.34+ | 人行道 0.15 | 常量 |

### 2.2 建筑与立面

| 项 | 参考（`buildings.js` / `tsl-materials.js`） | 我们 | 差距 |
|---|---|---|---|
| 立面样式 | 5 种：石灰岩 `0xd8cdb8/0x9e937f`、红砖 `0xa45a45/0xcab9a0`、幕墙青 `0x1a3a52/0x3b4c5b`、幕墙深铜 `0x242220/0x3c3631`、幕墙银 `0x264664/0xb0bcc8`；层高 3.7/3.5/3.9/3.8/4.1，窗宽 2.6/2.4/2.7/2.5/2.9，亮窗概率 0.54/0.56/0.60/0.64/0.58，warmth 0.80/0.86/0.52/0.72/0.48 | 21 批已对齐：`CityTextures` 五样式表 + `CityBuilder.facadeStyle`（mulberry32 首抽 + 年代分支，逐位相等）；计数 2258/489/308/178/151；墙 uv 周期 = `windowWidth×2` / `floorHeight×(6|4)` | 已对齐（颜色/常数/选择） |
| 窗格算法 | `facadeCell()` 按米对齐开间（`bays=round(w/窗宽)`）、`filteredPulse` 抗锯齿、转角石垛 1.2 m、顶层残余做女儿墙 + 0.32 m 压顶 | **批 42 已接入逐像素 G-buffer 材质**（`nycFacadeCell` + `facadeStyleMaterial`/`facadeBoxMaterial`；`bays=max(floor(...+0.497),1)` 按参考公式、1.2m 石垛、0.32m 压顶/部分楼层实墙，探针实测角部玻璃 0.000 vs 中部 0.251；TOWERS 退台 slabs 楼壳接入归批 44） | 已对齐（楼壳逐像素） |
| 砖缝/腰线 | 砖 0.24×0.56 m 凸面 bump、每 6 层腰线带、窗台/过梁、约 12 % 窗下有 AC 机 | **批 42 已接入** `nycMasonry` 逐像素砖缝 + `bumpNormal` 法线凹凸、窗台/过梁、腰线与齿饰 frieze、空调箱与下方阴影及 soot streak（F01/F02 特写已目视核对）；贴邻山墙抹面按 `lotLine` 判定 | 已对齐（主体立面） |
| 夜间 | 室内视差房间（`evaluateApartmentInterior`）+ 亮窗概率 + `distantWindowLight` 远景聚簇 | **批 42 已落地** `homeInterior`/`officeInterior` 视差房间与 `distantWindowLight` 远窗 cross-fade，自发光随 `uInteriorGlow` 驱动（探针实测亮窗像素占比 0→0.047/0.035，暮光幕墙亮窗阵列与夜窗暖光已截图核对） | 已对齐 |
| 幕墙反射 | 假想邻楼天际线 + 天空渐变 + 太阳高光 + 内透 | `CityProbe` 真反射 4 面 | 我们更强 |
| 屋顶 | 女儿墙压顶 + 水塔（3 InstancedMesh：腿/桶/锥，1400）+ HVAC（1600）+ 脚手架（300，绿 0x214f37）+ 檐口（7000 实例，0.55 高挑 0.65） | 21 批：檐口 7000 实例（砖石、≤16 边/栋、0.55×0.65 屋顶下 0.33、`0xc8bca6`）、HVAC 1149 实例（w/d 2.4–5.0、h 2.4/3.4、`0x7c848c`）、脚手架 196 实例（3.8×0.85×≤8.5、y 3.82、`0x214f37`）；水塔仍为每 4 栋一个焊接六棱柱（约 500，§4） | 三类已对齐（水塔三部件见 §4） |
| 消防梯 | 预制 6 面片 + 平台/踏步，按年代 ≤30 m、≥3 层、每栋 ≤4 座、朝街面，近 512 + 远 16 格；程序化栏杆镂空 | 简单 2.4 m 挑台 + 栏杆 + 斜梯，1/4 楼 | 近似 |
| 底商 | 程序化店面着色器（门/橱窗/气窗/卷帘门 25 % 常闭 + 夜间按店关门、招牌字 16 家、遮阳篷 8 色带条纹/刀旗/28 盏聚光） | 位图 tile 一瓦两店、单一色调遮阳篷（0xa6402e）、无招牌字/卷帘门/刀旗/聚光 | 近似 |
| 时代广场 | 蝴蝶结区域 LED 屏 6 主题 canvas（≤26 m 宽、7.5–62 m 高），动画扫描线 | 批 43 已接入 7 块外墙 LED HDR 屏（`uAdSheet` + spot 高光 + 9 s 换画） | 已落地（外框/灯泡矩阵几何待补） |
| 地标保留地 | 13 处地标 3 m 外扩预留，建筑/细节不落入 | 无（**模型缺失更根本**） | 随地标 |
| 窄地块树 | 8–26 m 窄空地块补树 | 无 | 缺 |

### 2.3 街面物件、地铁、树、god ray

| 项 | 参考（`street-details.js` 等） | 我们 | 差距 |
|---|---|---|---|
| 信号杆 | 每个路口对角 2 根，柱 0.14×6.4、悬臂 6.5×0.11、两个黄灯箱（0x40×1.12×0.28，三镜片+遮阳罩）、行人信号盒 + WALK/闪手、路名牌 1.38×0.34（绿色 256×64 贴图 `5TH AVE · 42 ST`）、臂上 cobra 灯 | 20 批已对齐：218 路口 / 385 根杆 / 770 灯箱 / 385 WALK 盒与路名牌（全套带遮阳罩 8 段 visor）；参考的 `inPlaza()` 无广场矩形不判 | 已对齐（缺广场判定） |
| 信号时序 | `SIGNAL_TIMING {cycle 60, avenueAmber 26, avenueRed 30, streetAmber 56, walk 7}`；镜片按世界 Y 选色 | 20 批已对齐（`CitySignals`，3 个时钟材质，uClock 每帧写；颜色烤 ACES 显示域） | 已对齐 |
| 路灯 | cobra 头（穹顶+镜片，大道边） + 铸铁路灯（底座/柱/帽/乳白球 4.07 m，约 28k 根）；发光 0.4–1.1 → ×2.1/×1.95；36 聚光 + 48 点光 + 地面灯池贴片 | 20 批已对齐：1,358 cobra 头 + 3,879 铸铁路灯（沿街块路缘边规则，实例化）；发光按 uInteriorGlow 曲线；聚簇实灯仍为灯池贴片（§4） | 已对齐（实灯缺口见 §4） |
| 蒸汽筒 | 14 站（旧坐标→新坐标），5 段橙白 + 4 向路障 + 504 sprite | 18 批已做（站点按大道/街号解析） | 已对齐（站点坐标不同） |
| 地铁口 | 530 个，按街区边对齐 yaw；3 个合并网格：框架（底座箱 2.1×1.22×6.2、绿柱、横杆、顶盖、台阶） + 1024² 图集（绿漆条纹、楼梯暗纹、Subway 牌） + 绿灯球（上绿 0x3b9761 / 下乳 0xe2e6ce）；光点 0xb9e8c8 | 136 个：1 个绿盒 2.4×1.1×1.6 + 1 个黑洞 | **缺实体（本批）** |
| 热狗车 | 10 站；钢箱 1.3×0.75×2.04 + 台面 + 顶板 + 4 轮 + 食品盘 + 红黄酱瓶 + 伞杆 + 8 片黄蓝伞（r 1.58，y 2.46）+ 菜单 512×256（HOT DOGS / HALAL • PRETZELS）+ 3 片玻璃 | 无 | **缺（本批）** |
| 树池/篦子 | 围边 1.7×0.22×2.6（0x484642）+ 土 1.35×0.23×2.25（0x241c14）+ 环篦（r 0.24–0.82，12 边，y 0.225） | 无 | **缺（本批）** |
| 消防栓 | 柱 r 0.22→0.26、h 0.85、y 0.64、0xb8241e（r .5 m .4）；§6 每大道每行两只距路缘 0.8 m ±16 m | 20 批已对齐：实例化 8 边锥柱，按 §6 规则 290 只 | 已对齐 |
| 邮箱 | 0.65×1.25×0.65、y 0.84 | 18 批已做（y 0.625+） | 已对齐 |
| 树 | 3 种（伦敦悬铃木/蜜刺槐/美国榆）× 2 变体 × 3 LOD；1024² 图集 2×2；树干/枝管 + 叶卡；风摆；20→18 片冠壳；200 m 格 | 1 种 × 3 贴图变体，焊死 | 需重做 |
| god ray | 6 片 54×92 加色平面，opacity ≤0.065，随 `uInteriorGlow` 反相 | 20 批已对齐（`CityGodRays`，6 片烘成一个 24 顶点世界几何；坐标经 `fromOldFrame` 表换算） | 已对齐 |
| 长椅/花池 | Times Sq / Herald Sq / 公园边，InstancedMesh | 无（只被广场/公园系统调用，数据来自 `pavedPlazaRects` 与 `landmarks.js`，本 fixture 没有） | 缺（归 28 批，§4） |

### 2.4 车辆与交通

| 项 | 参考 | 我们 | 差距 |
|---|---|---|---|
| 数量 | `NUM_CARS 200` + `NUM_BUSES 12`，在玩家周围 380 m 循环再生（每帧 ≤4 次） | **已对齐**（23 批）：`CAR_COUNT 200` / `BUS_COUNT 12`、`VEHICLE_RADIUS 380`、`NEAR_RADIUS 350`、每帧 4 次再生 / 12 试 / 100 m 最小半径、跳位 >140 m 归零 | — |
| 车型 | 6 种（taxi/sedan/suv/minivan/pickup/van）+ 公交 XD40（12.1 m）；放样车身（~45 截面） | 6 种 + 公交；`BODY_SPECS` 尺寸；车体盒 + 梯形座舱 + 车顶盖 + 厢货货箱 / 公交裙边 + 圆柱轮（`DynMesh` 7 条批） | 放样车身 / 轮辐 / 座舱内饰 → §4 |
| 配色/特殊 | 每车型 8–12 色板；NYPD 4 辆、boro cab 8 辆；出租车顶灯（广告/车牌 `7Y48`） | **已对齐**（23 批）：`styles()` 色板逐项、`iColor` 逐实例颜色、双色车顶、隐私玻璃、NYPD 4 辆（白 + 深轮毂 + 蓝条）、boro 绿 8 辆、出租黄 `0xffbe14` + 顶灯、公交 4 涂装 | 车牌 `7Y48` / livery 贴花 → §4 |
| 行为 | 边-车道坐标 + 三次贝塞尔转向；IDM；红绿灯（`signalPhase`）与横街让行；左转等待；MOBIL 变道；弯道限速；避让玩家（2.2 s 预测）；碰撞/打滑/双闪 | **已对齐**（23 批）：`RoadNetwork`（277 交叉 / 218 信号）+ `Traffic`（IDM / `mayEnter` / MOBIL / 占位池 / 弯道限速 / 避让 / 再生） | 车-车 / 车-人刚体接触 → §4 |
| 高速车流 | 滨河高速 4 车道 × 2 条，每 24–74 m 一辆，IDM | 无（本 fixture 没有高速） | 缺（第 28 批全岛高速） |
| 灯光 | 头灯 96 聚光 + 28 高速 + 尾灯/刹车/转向灯/警灯红蓝频闪 | **已对齐灯态**（23 批）：自发光灯箱（头 L/R、尾 L/R、转向 ×4、出租车顶灯、公交目的地牌、警灯红/蓝），刹车 / 0.8 s 转向灯 / `shaken` 双闪 / 警灯 `fract(t*1.75+phase*0.61803)` | 实灯（SpotLight / PointLight）→ §4 |
| 玩家车 | 放样出租车 + 车门贴花 + 车牌 + 独立物理（`CAR_DRIVE`）+ 车灯 | **已对齐物理**（25 批）：`Controllers.updateCar` 按 `CAR_DRIVE` 驱动（速度 36 / 倒车 10.5 / 加速 4.5 / 制动 9 / 轴距 2.76 / 侧倾弹簧），`PlayerRender` 盒批绘制；放样车身 / 贴花 / 车牌 → §4 | 物理对齐，模型盒近似 |

### 2.5 行人

| 项 | 参考 | 我们 | 差距 |
|---|---|---|---|
| 数量 | 480（密度场 221–480，21 个热点；每帧 6 个生成） | 480（`PED_COUNT 480` / 340 基础 + 320 半径 + 350 近场；同一密度场、同一 21 热点、每帧 6 个生成预算）；面板「行人密度」映射到 `pedTarget × density` | 对齐（批 24） |
| 造型 | 15 骨、8 部位放样环带（近 ~2000 顶点 / 远 ~600）、8 色板、性别/体格/发型 morph、34 vec4/人 | 15 骨；**每骨盒体**（近 16 / 远 6 部件，30 m 两级 LOD）+ 每实例四元数（`iRot` @6）；同 8 色板与 `personAppearance` 的 `code`（TEE 前臂露肤、短裤小腿露肤）；`girth` 缩放躯干 / 腿宽 | 盒体近似（放样、morph、拇指、袖口裁线 → §4） |
| 步态 | 足部 IK 两步循环、骨盆起伏、摆臂、跑/冲刺、转身、待机重心转移 | `PedRig`（2775 行）逐字移植：`GAIT_*` / `IDLE_*` 表、足部 IK 两步循环、骨盆起伏 / 偏航 / 侧倾、摆臂、跑 / 冲刺、转身、待机重心转移、空中段 | 对齐（批 24） |
| 行为 | 人行道折线路径 + 目标（120–300 s）、路口排队、信号过街、避让（5 m 网格）、交谈、被车撞倒（ragdoll 17 点 PBD → 起身） | `Crowd`（2078 行）全程移植：`PedNav` 2 m 栅格 + `PedRoutes` 折线 / 过街 / 连接线、5 m 哈希、`walkers`/`curb` 队列、`mayCross` 信号过街、避让车辆 / 玩家、交谈、**ragdoll 17 点 PBD → 起身**（`Ragdoll` + `PedMover` + `VehShape`）、`fallenGap` 车辆刹停、`pedestrianOn`/`pedsOut` 接入 Traffic | 对齐（批 24）；车体碰撞用盒代高度场、建筑碰撞体无数据、撞击回弹只沿车向 → §4 |

### 2.6 光照/天空/雾/阴影

| 项 | 参考（`lighting.js`） | 我们（`SkyRig`） | 差距 |
|---|---|---|---|
| 时间 | 4 预设：golden（日光 6°@19:50、日光色 0xffbb78 ×5.0、天顶 0x2c568c、地平 0xebd1b5、雾 0xdcc5ae/0.00024、interiorGlow 0.48、wetness 0.28、exposure 1.04）、midday（71°、0xfff5e8×6.6、0x225ea8/0xc8dff5、0xc6dcf2/0.00018、0.24/0.08/0.42）、twilight（月 8°，天光 0x4c6ca8、0x102248/0xb86b6c、0x353c58/0.00032、1.25/0.55/1.06）、midnight（月 22°，0x3b3a44、0x10131a/0x3a3029、0x1a1816/0.0002、1.55/0.62/1.04） | 22 批已对齐：`LightPresets.PRESETS` 逐字保存 4 套预设与 4 套 LOOK（`post-processing.js:19-24`）；`blendStates` 照参考（颜色/标量线性、`skyExposure` 对数、方向 slerp、日月切换淡出淡入），`NycM36` 2 s `t*t*(3−2t)` 过渡；`P` 键 / 面板 CLOCK 四按钮切换，滑杆或 `[` `]` `N` 退回 24 h 时钟 | 已对齐（LOOK 屏幕空间部分 §4） |
| 天光 | 半球光 sky/ground + 强度（1.48/1.58/1.3/0.72） | 22 批：`SkyRig.applyLightState` 把半球光拆成 Ambient（sky）+ fill（ground），强度 `hemiIntensity × hemiK(night)`（`hemiK = 0.82 + 4.18·night`，夜间抬升替代 ~240 盏动态灯 + IBL）；主光 = `lightColor × lightIntensity × SUN_K 0.47` | 已对齐（标定常数见 `three-api-design.md` §53.13 D323） |
| 天空 | three SkyMesh（Preetham，cloudCoverage 0.36…）+ 夜 glow（天顶/地平） | 位图渐变 + 卷云（`paintSky`）；22 批：天顶/地平 = 预设 `skyTop/skyHorizon`，夜光层 = `glowZenith → glowHorizon` 按 `nightFactor` 混入，卷云量 × `cloudDensity / 0.38`；Preetham `skyExposure` 对数窗常量化（§4） | 近似 |
| 雾 | 指数高度雾 + Henyey-Greenstein 散射（uFogHeight 900） | `Fog` 线性 near/far（按 extent/fogScale）；22 批：`fogColor` 直取，`fogDensity` 按 `0.00024 / fogDensity` 缩放 near/far（golden 1.0 / midday 1.33 / twilight 0.75 / midnight 1.2） | 近似（FogExp2 + 高度雾不做，§4） |
| 阴影 | 两级联，每级 2048，`far` 随高度 220–600，`normalBias 0.05` | 单张 2048 R32F，ortho 1..3000，bias −0.0002 / normalBias 0.45（18 批） | 偏大 1 级 |
| 动态光 | 约 240 个聚簇聚光/点光（头灯 96、路灯 36+48、店面 28、警灯 6…） | 无（贴片灯池） | 引擎不支持多灯 |

### 2.7 后期

| 项 | 参考 | 我们 | 差距 |
|---|---|---|---|
| SSR | 屏幕空间反射（0.75 分辨率、0.5 强度、最大 42 m、roughness 0.75 门限、距离 180–360 淡出） | 自己的平面反射（路面）+ 探针（幕墙） | 机制不同，效果接近 |
| GTAO | 0.375 分辨率、半径 2.0 m + 去噪 | 无 | 缺 |
| Bloom | 0.35 分辨率、strength 0.24 / radius 0.40 / threshold 1.20（各预设不同） | 无（22 批把 4 套 LOOK 的 bloom / threshold 收进 `LightPresets`；需要后期 RT 链，§4） | 缺 |
| 调色 | split-tone（暗部 ×[0.965,1.005,1.045] 亮部 ×[1.035,1.005,0.965]）、对比 1.12（绕 0.18）、饱和 1.08、暗角 0.12、每预设 balance RGB | 仅 ACES + 可选 6 算子；22 批把 4 套 LOOK 的 exposure / contrast / saturation / balance 收进 `LightPresets`，exposure 折进光常量（`SUN_K` / `hemiK`），其余需屏幕空间后期（§4） | 缺 |

### 2.8 相机与玩家控制

| 项 | 参考（`controllers.js`/`cameras.js`） | 我们 | 差距 |
|---|---|---|---|
| 模式 | person/car/cyclist/helicopter 4 种（数字键 1–4），各有物理与实体模型 | **已对齐**（25 批）：`PlayerEntity` + `ModeInput` + `Controllers`（880 行：走 / 车 / 单车 / 直升机四套 `update*`、`CAR_DRIVE` / `BICYCLE_DRIVE`、`Colliders` 48 m 栅格 AABB、`PlayerRender` 画当前模式实体 + `PedRig.ride` 骑手与头盔）；数字键 1–4 切换 | 放样车身 / 圆环轮 / 旋翼扫掠 → §4 |
| 相机 | follow: chase/action/pov（5/6/7）；scenic: centralPark/fifthAve(8)/timesSquare(9)/chryslerGCT(0)/observatory/bryantPark/waterfront/drone；V 轮换 | **已对齐 11 机位**（25 批）：`Cameras`（574 行）`PRESETS` 11 条 id / fov / category、`setPreset(id, snap)` / `cycle` / `resetOrbit` / `resetForTeleport`、跟随弹簧 + `SPEED_FOV 0.35` / 上限 14、场景机位 sway / 巡游 / drone 导播；键 5–0 取 chase/action/pov/fifthAve/timesSquare/chryslerGCT，V（Shift+V）轮换 11 个 | Bryant Park 草坪盒由 fixture 公园环推导（§4） |
| 输入 | WASD/方向键 + Space/E/Q/C、拖动 orbit（偏航 0.0065/px、俯仰夹 −0.32..0.68）、滚轮 0.45..2.4、4 s 自动回中 | **已对齐**（25 批）：`ModeInput` 六通道（W/↑、S/↓、A/←、D/→、Space/E、Q/C）+ `stage` 的 `MOUSE_DOWN/MOVE/UP/WHEEL` 经面板 `blocksPointer` 过滤后调 `Cameras.beginDrag/drag/endDrag/wheel`；`wheel` 取 `-e.delta`（AIR 与 DOM 符号相反） | 无手柄 / 触屏 / 双指捏合事件（`pinch` 方法在，平台无多点事件，§4） |
| 传送 | 9 个地点（empire/timessq/chrysler/grandcentral/bryant/flatiron/centralpark/henge/owtc） | **已对齐 9 处**（25 批）：`TELEPORT_NAMES / _X / _Z / _H`（参考 `TELEPORT_LOCATIONS` 在 fixture 坐标系的解析值），`Shift+1..9` → `Controllers.teleportActiveTo` + `Cameras.resetForTeleport`；HUD 传送 popover 归 26 批 | 键位入口（无按钮） |
| 持久化 | `localStorage['nyc-player-state']` 每 5 s + pagehide | 无 | 缺 |

### 2.9 UI/地图

| 项 | 参考 | 我们 | 差距 |
|---|---|---|---|
| HUD | 左上品牌 + fps（250 ms）、右上时间 4 键/传送/地图/声音/隐藏 HUD、左下街牌 + 288×184 小地图（北针/比例/路线/箭头/FOV 锥）、下中按键提示 + 模式切换（滑动黄标）、右下 速度 mph/高度 ft/速度条 + 相机切换 | `NycHud` + `NycMap` 逐项重建（26 批）：布局、令牌、popover、黄标缓动、fps 窗口、速度条平滑 | 已对齐（差值：无模糊 / 入场动画 / 街名标注 → §4） |
| 面板 | 无侧栏（顶部工具条 + popover） | 保留 asaotui 右侧面板作增强（时刻/发光/车流/行人/雾/阴影强度/算子/音效/Reset）；全屏地图打开时隐藏，HUD 排在它左侧的可用视口里 | 增强（非复刻） |
| 全屏地图 | 缩放 0.015–3 px/m、平移、点击传送、搜索地标/街名、比例尺、数统计 | `NycMap`（26 批）：0.015–3 px/m、锚点缩放、平移、点击传送 + GPS 路线、搜索 47 道路 + 9 地标并框选、比例尺、`47 streets · 354 blocks`、罗盘、`+ - C F` | 已对齐（无海岸 / 码头 / 外区图层、无沿路街名、无地标标签 → §4） |

### 2.10 音频

* 参考：`audio-synthesis.js`（噪声/IR/燃烧 3 种×2 参考转速/旋翼/涡轮/棘轮/链条/警笛波表）、`audio-events.js`（脚步 8/人声 24/喇叭 3/碰撞 3×3/信号滴答/风床 2 通道）、`audio-acoustics.js`（3 射线遮挡 + 包围度），10 Hz 控制率，池 {motors 8, sirens 2, events 8}。
* 我们（27 批）：`AudioSynth.as` 预烤全部音色（排气 3 机型 × rpm 档位表、机械、旋翼、涡轮、棘轮、链条、警笛 wail / yelp、脚步 8、人声 6×4、喇叭 3、碰撞 body / metal / debris 各 3、信号 tick / walk、风床 2×8 s）、`CityAudio.as` 10 Hz tick + 池 `{8,2,8}` + 风床 2 = 28 通道、范围 `180/220/140/22/30/35` 与参考式 smoothstep 距离淡出、声像、碰撞 / 堵车 / 警告喇叭 / 脚步半周期落地 / 交谈轮流 / 信号相位边沿事件、`B` 键鸣笛、面板 / `N` / `S` 开关。无声卡（`Sound.play()` 返 null）如实报并复位。
* 对齐：池大小、控制率、范围、优先级、冷却、脚步 / 交谈 / 信号 / 喇叭的调度规则；**差距**：无 `playbackRate` ⇒ 排气只能按最近 rpm 档位缓冲切换（无连续变调）、无多普勒；无滤波 / 增益自动化 ⇒ 无遮挡射线、包围度、`airCutoff`、逐声源低通；无 HRTF；`load` / 换挡瞬态用速度齿比模型代替；web 构建无音频后端（见 §4）。

### 2.11 性能与剔除

* 参考：分块实例化 + 距离剔除（`cullDist = max(300, size*1100)` + 阴影代理 500 m 格 + 建筑细节 560 m 流式 + 树 LOD 105/420 m）。
* 我们：静态焊死 + `frustumCulled=false`，全量 draw；每帧 CPU 帧 17 ms（p50）。
* 差距：数据扩到全岛时必须先有（否则 70k 树 / 37k 楼放不下）。

---

## 3. 复刻计划（批次）

依赖顺序：数据 → 渲染层 → 街面 → 系统 → 外围。每批都要有截图/回读验证 + README 批次记录。

| 批 | 内容 | 关键交付 | 依赖 |
|---|---|---|---|
| **19** ✅ | 街面物件实体化（一） | 地铁口实体（框架/图集/绿灯球）、热狗车 9 站（伞/菜单/玻璃）、树池 + 篦子、消防栓规格、文字贴图能力（BitmapData.draw(TextField)） | — |
| **20** ✅ | 街面物件（二） | 路名牌贴图、信号杆整套 + 行人信号 + 信号时钟（`signalPhase/walkSignal`）、cobra 头/铸铁路灯区分（1,358 + 3,879）、消防栓 §6 重布、god ray ×6（长椅/花池 → 28） | 19 |
| **21** ✅ | 立面系统 | 5 样式按年代（mulberry32 首抽逐位复刻，2258/489/308/178/151）+ 每样式 256×512 立面/夜间 tile（砖 0.24×0.56、6 层腰线、窗 50 %×58 %、AC 12 %、亮窗 ×0.62/0.65 + warmth）；屋顶檐口 7000 / HVAC 1149 / 脚手架 196 实例；消防梯跟样式；canyon AO / 视差室内 / 转角石垛 / 水塔三部件 → §4 | — |
| **22** ✅ | 光照预设与调色 | 4 预设精确常量 + 2 s 混合过渡（`LightPresets` / `SkyRig.applyLightState`）；光/半球/天穹/雾/interiorGlow/湿路/探针映射（`City.setInteriorGlow`）；`P` 键 + 面板 CLOCK 四按钮；LOOK 的 exposure 折进标定常数，对比/饱和/平衡/暗角/bloom 登记 §4 | 21 |
| **23** ✅ | 车辆系统 | 200 车 + 12 公交（循环再生、IDM、路口转向、红绿黄灯/让行、变道、6 车型 + 公交、警车/boro、转向灯/警灯）；`iColor` 逐实例颜色；`RoadNetwork` 277 交叉 / 218 信号 + 贝塞尔连接线；动态灯 / SAT 接触 / 放样车身 / 高速 → §4 | 20（信号） |
| **24** ✅ | 行人 | 480 人：`PedNav` 2 m 栅格 + `PedRoutes` + `PedRig`（15 骨、步态表、足部 IK、外观打包、起身）+ `PedRender`（每骨盒体 + `iRot` @6、近 16 / 远 6、30 m）+ `Ragdoll`（17 点 PBD）+ `PedMover`/`VehShape` + `Crowd`（2078 行 port：生成 / 热点 / 5 m 哈希 / 过街 / 避让 / 交谈 / 撞倒 / 起身）；Traffic 的 `pedestrianOn`/`pedsOut`/`fallenGap`/`gatherMovers`/`feelFallen` 接回真实行人；放样人体 / morph / 影子 → §4 | 23 |
| **25** ✅ | 控制与相机 | 4 模式（走/车/自行车/直升机）+ 3 跟随 + 8 场景 = 11 机位 + 传送 9 处 + orbit 参数 + 参考键位（1–0, V, M, H, N, B）+ `Traffic.setPlayerEntity` 离散玩家；放样玩家模型 / 手柄触屏 → §4 | 23, 24 |
| **26** ✅ | UI/地图/加载 | `NycPlaces` + `NycMap`（288×184 卡：缓存位图 / 路线 / 航点 / 地标点 / FOV 锥 / 箭头；全屏模态：缩放 / 平移 / 点击传送 / 搜索 / 比例尺 / 罗盘）+ `NycHud`（品牌 + fps / 工具条 + 传送 popover / 街牌 / 按键提示 / 模式黄标 / 速度表 + 相机 popover）；引擎阶段五百零四修 `MouseEvent.buttonDown`；无数据图层 / 沿路街名 / 地标标签 → §4 | 25 |
| **27** ✅ | 音频 | `AudioSynth`（PCM 预烤：风床 2×8 s / 排气 3 机型 rpm 档位表 / 机械 / 旋翼 / 涡轮 / 棘轮 / 链条 / 警笛 wail 5 s + yelp 1 s / 脚步 8 / 人声 6×4 / 喇叭 3 / 碰撞 3×3 / 信号 tick+walk）+ `CityAudio`（10 Hz tick、池 `{8,2,8}` + 风床 2、距离淡出 + 声像、碰撞 / 脚步 / 交谈 / 信号 / AI 喇叭事件、`B` 鸣笛）+ `Traffic.onCollision/vehicles()`、`Crowd.onCollision`；无变调 / 多普勒 / 遮挡射线 → §4 | — |
| **28** ✅（基础层） | 全岛数据与地标 | 二进制 `island.bin`（37,352 楼 / 70,680 树 / 530 地铁口 / 39 陆地环 / 2,691 街区 / 170 公园 / 69 码头 / 36 地标数据 / 4 桥数据）+ `CityIsland`（水面 / 陆地 / 街区 / 公园 / Central Park / 码头 / 外岛楼 / 树 / 地铁口）+ 距离 + 视锥剔除；11 地标模型 / 4 东河桥已在批 29 落地；园路 / 码头细节 / 外岛街具 → §4 | 21（否则放不下） |
| **29** ✅ | Midtown 地标 + East River 桥 | `island.bin` 地标 / 桥记录追加 UTF 名称；`CityLandmarks`（11 个手工模型：ESB / Chrysler / One Vanderbilt / GCT+MetLife / Bryant Park & NYPL / One Times Square / 30 Rock / Citigroup / Flatiron / Seagram / One WTC；227 parts / 26 meshes / 18 材质）+ 12 个保留地隐藏 17 栋调查楼壳；`CityBridges`（Queensboro 悬臂 / Williamsburg + Manhattan 悬索 / Brooklyn 哥特，18,303 parts / 13 meshes）；`CityGeo.addBeam`；Bryant Park 机位改用模型草坪实界；外桥 GWB / Verrazzano、桥面交通、其余 §4 | 28 |
| **30** ✅ | Central Park 细节 | `island.bin` Central Park 段追加 217 条 drives（含 4 条 transverse）与 15 个 named sites；新 `CityPark`（1.05 m schist 台地 + 0.6 m 内缩草坪 / 9 片 lawn / 7 片水体 / 水库 6 m 环道 / 217 条园路 / Gapstow & Bow 石拱桥 / The Mall / Bethesda Terrace + 水池 + Angel 像 / 5 组 Schist 岩石 / Belvedere Castle / Pulitzer & Columbus Circle；985 parts / 10 meshes）；长椅、路灯、公园林 → §4 | 28, 29 |
| **31** ✅ | 外岛道路与街具 + 内容贴图 | `island.bin` 尾部追加 22 条大道 / 132 条横街（`GEO.avenues / streets`）；`CityOuter`（525 行）铺 29,362 块标线四边形 + 8 条 `DynMesh` 街具批次（信号 1,068 路口 / 2,136 杆、cobra 2,713、球灯 4,827、消防栓 2,567、邮箱 1,287），与窗口共享 `lampBulb / pedGlobe / bulb` 材质；`DynMesh` 补每面 0..1 UV（±X 面正向）；`CityTextures` 加 pedCloth / carPaint / carGlass / tireTread / taxiDoor / nyPlate / busDest / heliDecal，接入 PedRender / TrafficRender / PlayerRender；外区程序化街网 / 静态灯态 / 剔除 → §4 | 28, 30 |

**批次 19 完成记录（2026-12-28）**：地铁口 135/136（`subwaySites()` 逐字移植 + 7 网格 + `subwayAtlas`）、热狗车 9/9（`createFoodCartParts` 逐件 + `cartMenu`）、树池 + 篦子（`grate()`）、消防栓 `addCyl` 规格；静态网格 57 → 86 / 原生材质 58 → 79。顺带修掉引擎侧 D3D12 常量区域预算 512 → 1024（as3compiler 阶段五百零三，v0.4.485）。两处可见差异：参考的篦子环本来就被土箱盖住（同 y 保留）；我们的公园草坪铺到环边 ⇒ Bryant Park 内 1 个入口的楼梯井渐变被草压住（公园细节归 21/28 批）。

**批次 20 完成记录（2026-12-29）**：信号杆整套（218 路口 / 385 根杆 / 770 灯箱 / 385 WALK 盒与路名牌，`CitySignals` 时钟材质 ×3 + `CityTextures.streetBlade()`）、cobra 与铸铁路灯（1,358 + 3,879，沿街块路缘边规则，实例化 + `CityNative.UNLIT_INST_VS`）、消防栓 §6 重布（290 只）、god ray ×6（`CityGodRays`）；旧灯笼球路灯 / 垃圾桶 / 锥筒 / 无字路牌去掉。顺带修掉 `CityGeo._boxFaces` 的 ±Z 面 extent 用反与四侧面 u 镜像（R154）。长椅 / 花池依赖广场矩形与 `landmarks.js` 的草坪数据，改归第 28 批（§4）。

**批次 21 完成记录（2026-12-29）**：5 样式按年代逐位复刻（`CityBuilder.facadeStyle` + AS3 版 mulberry32，计数 2258/489/308/178/151 与 `temp/b21-count.cjs` 相等）；每样式 256×512 立面 tile + 夜间 tile（砖石 2 开间×6 层：跑马砖 0.24×0.56、顶格腰线、窗 50 %×58 %、过梁/窗台/中梃、约 12 % AC；幕墙 2 开间×4 层：mullion 0.075 / spandrel 0.20 / 天空渐变 / 1/3 邻楼倒影；夜间亮窗 `litProbability × 0.62` / `× 0.65` + warmth）；屋顶檐口 7000 实例、HVAC 1149、脚手架 196；消防梯跟样式。静态网格 89 → 93、原生材质 76 → 80、遮挡体 51 → 55（16 instanced）。canyon 天空 AO / 视差室内 / 远景聚簇亮窗 / 转角石垛与压顶 / 水塔三部件记入 §4。

**批次 22 完成记录（2026-12-29）**：4 套 TIME_PRESETS 与 4 套 LOOK 原值进 `LightPresets`；`blendStates` 照参考（线性标量/颜色、`skyExposure` 对数、方向 slerp、日月切换 |1−2t| 淡出淡入）；`NycM36` 2 s `t*t*(3−2t)` 过渡；`SkyRig.applyLightState` 映射主光（×0.47）/ 半球光（拆 Ambient + fill，`hemiK` 夜间抬升）/ 天穹渐变 + 夜光层 / 雾（density 缩放 near/far）；`City.setInteriorGlow` 让窗按 `uInteriorGlow` 线性、路灯/灯池/god ray 走 24 h 曲线；`roadWetness` → `reflectStrength`、`envIntensity` → `probeStrength`；`P` 键 + 面板 CLOCK 四按钮（滑杆/`[`/`]`/`N` 退出预设）。顺带删掉 `City.as` 第 20 批遗留的重复 `godRays` 块。屏幕空间 LOOK（对比/饱和/平衡/暗角/bloom）、Preetham skyExposure、`canyonBounce` consumer 记入 §4。

**批次 23 完成记录（2026-12-29）**：逐实例颜色 `iColor` 成为统一通路（`CityNative.VS_INSTANCED_COLOR` / `UNLIT_INST_COLOR_VS`，`FS`/`UNLIT_FS` 乘 `vColor.rgb`；`CityBuilder` 旧批次补白色流、`DynMesh.colorAt`）。新 `TrafficTypes.as`（TVeh/TRoadEdge/TRoadNode/TRoadCurve/TRoadMove/TOcc）、`RoadNetwork.as`（节点 = 大道×横街 277 交叉，其中 218 个信号来自 `City.signalNodes`；`otherHalf + CROSSWALK 2.5` 收边；参考 `laneOffsets` / 横街双车道规则；move + 车道映射；三次贝塞尔连接线 + 17 点弧长 LUT + 曲率）、`TrafficRender.as`（7 条 `DynMesh` 逐实例颜色；灯箱色经 `ACES(exposure 1.30)` + sRGB）、`Traffic.as` 重写（~2100 行：IDM、`mayEnter` 让行、MOBIL 变道、占位池、玩家避让、再生、灯态；行人钩子 `pedestrianOn`/`pedsOut` 暂 stub `false` 待 24 批）。`Array.sort(callback)` 不可用 ⇒ 插入排序。长跑 70 s：`placed=212` 恒定、`nan=0`、`blk=0`，`wait` 随 60 s 信号周期起伏无死锁。动态灯（96 聚光 + 6 点光）、车-车/车-人 SAT 接触与撞车双闪、放样车身 / livery / 轮辐 / 内饰、90 m proxy LOD、接触阴影平面、火花、高速车流记入 §4。

**批次 25 完成记录（2026-12-29）**：控制与相机全线落地（设计 D335–D339）。新文件 `PlayerEntity.as`（134 行：实体记录 + `resetState`）、`ModeInput.as`（33 行：六通道输入）、`Colliders.as`（429 行：48 m 栅格 AABB，`near/buildingContact/groundHeight/resolve`）、`Controllers.as`（880 行：4 实体 + 两 rig、`CAR_DRIVE`/`BICYCLE_DRIVE`、`driveSpeed`、`updatePerson/Car/Cyclist/Helicopter`、`teleportActiveTo/findTeleportPosition`、`renderBobY`）、`Cameras.as`（574 行：`PRESETS` 11 / `COUNT 11`、`setPreset/cycle/resetOrbit/resetForTeleport/onResize/beginDrag/drag/pinch/endDrag/wheel/update`、`SPEED_FOV 0.35` / 上限 14）、`PlayerRender.as`（839 行：4 条 `DynMesh` + 4 槽 `PedRender`，只画当前模式）。`PedRig.as` 新增 `ride()` + `headPosition/headQuaternion`（2775 → 2878 行）。`Traffic.setPlayerEntity`（`_extPlayer`）让离散玩家实体成为车流避让对象，`gatherMovers` 同步。`NycM36` 退役 `OrbitControls` + `F/C/V` + 6 预设（删 `applyPreset/pickView/beginChase/chaseCamera/fly/walkMove` 旧实现），改参考键位（1–4 模式、5–0 相机、V/Shift+V 轮换、N 声音、B 鸣笛占位、H、M、Shift+1..9 传送、[ ] / P / L / G / R / T / S 保留）、`stage` 鼠标四事件转发 `Cameras`、`onViewportResize` → `_cam.onResize`、速度表只在跟随相机显示（km/h + 直升机 ft）、面板 CAMERA 选择 6 → 11 项。性能：玩家初版每帧 18 ms（`PedRender` 22 条 × `CAP 512` 整批上传 ×2），加 `DynMesh.usedCount()`、`PedRender(root, cap)` + `commitPart`（空批不提交并隐藏）、玩家 `PedRender(group, 4)` 后回到 `p50 17 p95 21 p99 22 over17ms 71–77`（批 24 为 7–22，增量 = 1 个玩家 rig + 8 次 draw）。验证：原生日志 `77 materials native (lit + unlit)`、`NycM36 player: mode car, camera chase`；实拍 `temp/b25a.png`（第三人称出租）/ `b25b.png`（行人）/ `b25c.png`（单车）/ `b25d.png`（直升机 ALT 315 ft）/ `b25k.png`（5/11 第五大道机位）/ `b25l.png`（按住 W 5 s → 52 km/h D）/ `b25m.png`（3/11 驾驶舱）；web 12.83 MB / 73.0 s，`verify-web` PASS（59.3 fps）；`regress-b17` 3/3。放样玩家车身（出租 / 单车 / 直升机）、圆环轮对与轮辐、旋翼扫掠、头盔曲面、Bryant Park 草坪盒数据、`feelFallen` 对离散玩家的写回、手柄 / 触屏 / 捏合、玩家状态持久化记入 §4。

**批次 26 完成记录（2026-12-29）**：HUD / 小地图 / 全屏地图全线落地（设计 D340–D344）。新文件 `NycPlaces.as`（339 行：`LM_NAMES/LM_SUBS/LM_X/LM_Z`、`label(x,z)`、`roads()` 47 条、`matchRoads/matchLandmark`、`clampToMap`、`inCentralPark`、`streetLabel/nearestAvenue/nearestStreet/pointInRing`）、`NycMap.as`（1711 行：小地图卡 288×184 / 圆角 18 / `#0a1118` + `BitmapData 1152×736` 缓存（12 % / 8 px 迟滞）+ FOV 锥位图 + 9 地标点 + 玩家箭头；全屏模态：`MIN_ZOOM 0.015` / `MAX_ZOOM 3.0` / `GRID_BEARING 29.02` / 锚点缩放 ×1.18 / 拖动平移 / 点击传送 + `waypoint` GPS 路线 / `keyChar` 搜索（47 道路线高亮 + 9 地标框选）/ `playerLabel` / `+ - C F` / 罗盘 / 比例尺；`hasQuery()` 让 M 在搜索中当字母）与 `NycHud.as`（2214 行：品牌 + fps 0.25 s 窗口三档色、四时间按钮 + 白药丸、Teleport popover 9 项、Map / 喇叭 / 眼睛、街牌 `·` 拆分 + 绿色街名牌 + `NEAR`、模式 4 套按键提示、模式块 + 0.45 s `cubic-bezier(0.22,1,0.36,1)` 黄标、右下速度表（Alt ft / 42 px mph / 0.25 s 平滑速度条 / 顶速 18·81·43·116）+ 相机行 + Follow 3 / Scenic 8 popover；`blocksPointer` 只认面板与 popover）。`NycM36` 退役 `buildHud/hudString/updateSpeedo/buildMinimap/updateMinimap/fillSpan/fillWorld` 与 kit `Stats`（`showStats() → false`），在 `onCityData` 里按 Places → Hud → Map 顺序构造，模态打开时隐藏 asaotui 面板根（`_ui.rootDisplay().visible`，`pickAt` 跳过不可见 backing），8 个 HUD 回调接 `selectMode/stepCamera/pickCamera/pickLightPreset/toggleSound/toggleHud/toggleFullMap/teleportTo`，地图点击接 `mapTeleport`，`pointerBlocked` 统一三处守卫，地图打开时键盘喂 `keyChar`（`Esc` / 空搜索 `M` 关闭），`onViewportResize` 地图全 stage、HUD `w − 268`。引擎侧阶段五百零四（as3compiler v0.4.486）：`Stage_dispatchMouse` 的 `MouseEvent.buttonDown` 改为 `rightMouseDown || ASC_mouse_down != 0`（此前普通 `mouseDown` 恒 false，`NycMap` 的 `if (!e.buttonDown) return;` 永真 ⇒ 平移 / 点击传送失效；`ASC_MOUSE_TRACE` 实证），`unit: emit/MouseButtonDown` 3 条 pin。实测：512 帧 `p50 17.0 p95 18.0 p99 20.0 over17ms 43`、`gcmax 0.00 gcshare 0.0 %`、`rss 788 MB`（批 25 为 71–77 / 723–748 MB）；截图 `temp/b26a.png`（HUD 全景）/ `b26b.png`（全屏地图）/ `b26c.png`（键入 `empire` 到 ESB）/ `b26d.png`（Teleport popover）/ `b26g.png`（Times Square 传送后街牌）/ `b26h.png`（地图点击传送 `(-888,-96.2)`）/ `b26j.png`（`H` 只留眼睛）/ `b26k.png`（Walk 模式切换）；web 13.08 MB / 71.3 s，`verify-web` PASS（22 行 / 1258×702 / 4.1 s）；`regress-b17` 3/3。无数据图层（海岸线 / 码头 / 外区 / 地标地块 / 区域水印 / 中央公园草坪）、沿路街名（2846 项锚点表）、全屏地图地标短名、SVG 图标、径向渐变 FOV 锥、`backdrop-filter` / 噪点 / 过渡动画、`Inter` 字体、响应式断点、GitHub 链接、高度千分位与省略号截断记入 §4。

**批次 27 完成记录（2026-12-29）**：音频系统落地（设计 D345–D348）。新文件 `AudioSynth.as`（1462 行，纯代码 PCM 合成库：22050 Hz float32 经 `Sound.loadPCMFromByteArray`；白噪、排气 3 机型 rpm 档位表 13/12/9 档（20 循环、`cycles×cylinders` 发火脉冲、rms 0.30/0.9）、机械 1200 rpm（clatter + valve、rms 0.22 柴油 / 0.18 汽油 / 0.85）、旋翼 16 转 @5.2 rev/s、涡轮、棘轮 / 链条、警笛 wail 5 s 0.2 Hz / yelp 1 s 3 Hz（±425 Hz 扫 1125 Hz 9 分音，HP 480 → peaking 1750 +3.5 dB → LP 4200）、脚步 8、人声 6×4、喇叭 3、碰撞 body / metal / debris 各 3、信号 tick / walk、风床 2 条 8 s 立体声 HP 80 + LP 1550 + LP 480 × 阵风包络）、`CityAudio.as`（1010 行：`attach` 装碰撞监听；10 Hz tick；风床 2 + 池 {motors 8 ×2 通道, sirens 2, events 8} = 28 通道；范围 `ENGINE 180 / SIREN 220 / HORN 140 / STEP 22 / TALK 30 / SIGNAL 35`；淡出 = `clamp((range−d)/(range·0.3))` smoothstep；候选 = 玩家 4 实体 + 车流 `d/(1+0.07v)` 插入排序；rpm 6 档齿比锯齿 + 档位缓冲最近邻切换；警笛 yelp 窗口 `(t+i·1.7) mod 24 ≥ 19`；脚步 `(phase+offset)%1` wrap 判定 + `hash(rig.seed)` 变体；交谈 `conversation['a']` 调度 + 站定 <0.15 m/s + 轮流 + `0.35+(sin(seed·53+seq·17.13)·0.5+0.5)·0.75` 停顿；信号 `walkSignal` 边沿 + 0.12 s 延迟；AI 喇叭警告上升沿（>2 s 间隔、0.85）与 `wait > 4 s`（0.55、18+15·variation s 冷却、全局 3 s）；碰撞三件套 + 喇叭；`honk()` `B` 键 0.6 s 冷却；`stats()` 报池占用 / 计数 / 耗时 / 缓冲数）。`Traffic` 加 `onCollision` + `vehicles()`，`Crowd` 加 `onCollision`（knockDown）；`NycM36` 换 `CityAudio`、`attach`、每帧 `update`、`B` 鸣笛、开声时每 2 s 日志；旧 `CitySound.as` 删除。实测：首启用 `build 119 ms`、首 tick 建 31 缓冲 + 装载 `101 ms`，稳态 tick `0–7 ms`；25 s 实跑 `step:172 talk:10 horn:9 tick:3 honk:1`（池 `8/2/7`，54 缓冲 1.68 M 帧）；45 s `horn:11`（47 缓冲 1.62 M 帧）；临时探针碰撞 → `crashBody:1 crashHorn:1`；512 帧开声音 `p50 17.0 p95 18.0 p99 32.0 over17ms 58 gcmax 20 gcshare 1.1 % rss 676 MB` 对关声音 `p99 20.0 over17ms 33 gcmax 11 gcshare 0.1 % rss 756 MB`；web 13.24 MB / 72.6 s `verify-web` PASS；`regress-b17` 3/3。无 `playbackRate`（档位最近邻、无多普勒）、无滤波节点（无遮挡射线 / 包围度 / airCutoff）、无 HRTF、`load` 用速度齿比、小设备池 `{6,1,5}` 未检测、`localStorage` 持久化、web 无音频后端、218 路口全按大道相位出 walk 音、脚步用实体 x/z、人声 6 声线记入 §4。

**批次 28 完成记录（2026-12-29）**：全岛数据管线 + 岛层 + 分块剔除落地（设计 D349–D354，引擎阶段五百零五 v0.4.487）。
`tools/gen-nyc.cjs --full` 写 `assets/nyc/island.bin`（NYI1 大端：37,352 楼 / 70,680 树 / 530 地铁 / 39 陆地环 / 2,691 街区 /
170 公园 / 69 码头 / 36 地标 / 4 桥，3.70 MB；`city.json` 不变）。新 `CityIsland.as`（884 行）把水面 40 km²（−0.18）、
陆地（−0.04）、街区 0.13、公园 0.165、Central Park outline/lawns/water、码头 0.02、外岛楼（2 km 单元 23 格 / 116 网格，
复用 `CityBuilder.extrudeShell/ccw/facadeStyle` 与 `city.facades / city.roofs`，跳过窗口 bbox）、外侧树（1 km 单元 195 网格，
复用 `city.treeLeaves`）、外岛地铁口 394 画在 CityBuilder 层之下；`CityBuilder.buildGround` 的沥青缩到窗口矩形，
无需裁剪。`CityGeo.addFlatPoly` 加耳切（凹海岸线 / 公园湖）。剔除 = 每格 XZ AABB 距离（楼 3.2 km / 树 700 m）+ 6 个
Gribb-Hartmann 视锥平面 AABB（y 0..520），阴影不投（`BLD_SHADOW 0`）；`NycM36` 每帧传相机。`island.bin` 用
`FileLoader(arraybuffer)` + `ByteArray` 大端直读：加载 29.0 s → **1.9 s**（web 878 ms / build 830 ms）。
引擎阶段五百零五：`S3D_DRAWS_PER_FRAME` 2048、`S3D_MAX_PROGRAMS` 256（96 槽时 LRU 每帧驱逐重编译 p50 37 ms、
再多 3 个材质 `DEVICE_HUNG 0x887a0006`）、`d3d_hardware_adapter` 选最大专用显存适配器。实测 512 帧 `p50 23.0
p95 26 p99 30 over17ms 512 rss 1953 MB`（40+ fps；无岛层 19 ms，反射关档约 30 ms）；`native materials 87`；
web 17.03 MB / 79.0 s PASS（25 行 / 5.0 s），`regress-b17` 3/3。剩余：11 地标签名模型、4 桥、Central Park 园路 / drives /
sites / 长椅花池、码头棚屋、borough 道路/高速/街具、外岛 1 km + 店面 + party wall、树 3 级 LOD/树干、外岛阴影、地图岛层
数据图层 → §4。

**批次 29 完成记录（2026-12-29）**：Midtown 地标与 East River 桥落地（设计 D355–D360）。
`tools/gen-nyc.cjs` 在 36 条地标与 4 条桥记录后追加 UTF 名称（u16 BE 长度 + UTF-8），`island.bin` 3,876,162 B；
`CityIsland` 用 `ba.readUTF()` 读名，`landmarks` / `bridges` 直接按名键控。新 `CityLandmarks.as`（1159 行）：
12 个保留矩形 `RESERVES` + `isReserved`；11 个模型逐 part 移植参考 `landmarks.js`（part 记录 box / cyl /
sph / discz / wedge / prism / torus / billboard quad；原语 `_emitCyl/_emitDiscZ/_emitWedgeZ/_emitPrismY/_emitTorus`，
`fitToSite` 等价 `_addParts`：height / stretch / horizontal / offset，GCT + MetLife 并集、Bryant 取最像的街区柜
283.8×141.8、Seagram [-14,0]、OWTC 水平 1.27 / 高 541）；按材质合并 18 个 `MeshStandardMaterial` + 1 个
`MeshBasicMaterial` 信标；One Times Square 广告牌复用 `city.billboards` 5 种；227 parts / 26 meshes。
`CityBuilder` 在立面 / 屋顶细节 / 接触阴影 / 广告牌 / 冠顶五路跳过 `isReserved` 的 17 栋调查楼壳（建筑三角形
55,860 → 55,477），`CityIsland` 跳 2 栋外区保留地（33,969 → 33,967）。新 `CityBridges.as`（877 行）：
四座东河桥按 `city-config.js` 常量（长 1720/2040/1700/1480、deckY 41/41/41/38、塔高 107/102/98/84、
宽 27/36/37/26、边跨 182/220/284、锚碇 34/34/40 × 10/10/14）与 `GEO.bridges` 的 `a/dir`；`shoreCrossing`
沿曼哈顿岸环求桥塔基准；`createBeamSet.beam` 的基向量（X 沿杆、Y 厚度 a、Z 宽 b、ref 回退 +Y / ±X）用
`_beamX` 原样复现（6 quad/杆），`block` 走 `CityGeo.addBox` + yaw；桥面 `makeDeckProfile`（坡比 0.95/0.86/0.84）、
桁架、车道、吊索（5 m 间距）、项链灯（9 m）、桥塔（Queensboro 钢腿 + X 撑 / Williamsburg 铆接格构 /
Manhattan 钢门拱 / Brooklyn 花岗岩双哥特拱）、锚碇、Brooklyn 斜拉索 + 中央高架步道；18,303 parts / 13 meshes /
9 材质（桥不投影）。`CityGeo.as` 新增 `addBeam`（任意两点定向盒）。`Cameras.as` 的 Bryant Park 机位常量改为
NYPL 模型草坪的实界（−277.5..−134.2 × 26.8..140.2，顶 1.47），去掉批 25 的城市公园环 fallback（旧机位在
公园小亭子里，视线被近墙挡住）。验证：原生日志 `[CityLandmarks] models 11 parts 227 meshes 26`、
`[CityBridges] east river bridges 4 parts 18303 meshes 13`、`CityIsland … buildings 33967 … native materials 114`
（87 + 地标 18 + 桥 9 − 共享?）；512 帧 `p50 28 p95 29 p99 71 max 1675 rss 2183 MB gcmax 78 gcshare 0.5 %`
（街 36 / 俯瞰 34 / 河岸 42 fps）；截图 `temp/b29fin.png`、`b29fa2.png`（5th Ave 白柱 NYPL / ESB 方向）、
`b29dr2.png`（俯瞰 ESB / Chrysler / One Vanderbilt）、`b29bp3.png`（Bryant Park）、`temp/b29qb2.png`（Queensboro）、
`b29lb2.png`（曼哈顿下城 + Manhattan / Brooklyn / Williamsburg 桥 + OWTC）；临时改机位仅用于验证，已还原。
web 17.23 MB / 77.4 s，`verify-web --only nyc-m36 --shots` PASS（27 行 / 1258×702 / 5.5 s / 297 KB）；
`regress-b17` 14/15（`compute-m43` 为 /Error/ 正则假红，exit 0）。未做：外桥 GWB / Verrazzano、桥上交通 /
行人、地标专属 TSL 材质（纯色近似）、桥锚碇真实拱券与雕饰、外岛阴影 / LOD 等 → §4。

**批次 30 完成记录（2026-12-29）**：Central Park 细节落地（设计 D361–D366）。
`tools/gen-nyc.cjs` 在 Central Park 的 water 之后写 `driveCount i32 + 每条 {w f32, transverse i32, pts ring}`、
`siteCount i32 + 每个 {x,z,w,d,ang f32, name u16str}`；`island.bin` 3,876,162 → **3,887,095 B**（217 drives /
15 sites）。新 `CityPark.as`（564 行，10 材质）：CP 轮廓抬高为 1.05 m 台地（0.05..1.05 侧墙 + 1.05 顶盖），
0.6 m 内缩 `base` 草坪 1.19、9 片 lawn 1.21、7 片水体 1.24（最大水体 = reservoir：`_offsetRing` 外扩 6 m 环道
顶 1.56 + 侧壁，水面 1.58）；217 条 drives 按折线铺平面四边形（普通 1.242 / transverse 1.257，长度 +min(2.5,
w·0.3)）；Gapstow（24/5.2/2.25/wall）与 Bow（30/4.8/2.1/marble）用 9 段斜置拱箱 + 桥面 + 栏杆 + 2 个桥墩
（`addBeam` 实现任意 Z 旋转箱）；The Mall（18×0.16×390）→ Bethesda Terrace（48×2.2×16）+ 水池（r17/16 圆盘）
+ Angel 像；5 组 Vista Rock 等 Manhattan Schist 半椭球 + 侧岩；Belvedere Castle（12×11×10 + r3.4 塔）；
Pulitzer 圆盘（r17/16）+ Sherman 金像；Columbus Circle 圆盘 + 柱（r1.5/1.1，18 m）。`CityIsland` 移除旧
`_buildCentralPark`（原 3 材质），改调 `new CityPark().build(city, _geo)`。调试中修掉首版水库环道把 CW 水体环
与 CCW 外扩环按索引配对造成的跨水库巨型三角面 z-fight（改为同向环 + 环带 `_trackStrip`）。日志
`[CityPark] parts 985 meshes 10`、`CityIsland … buildings 33967 trees 67045 meshes 319 native materials 121
ms(load 2053, build 927)`（114 → 121 = 旧 CP 3 材质移除 + CityPark 10 材质）；512 帧 `p50 28 p95 30 p99 74
max 1706 rss 2187 MB gcmax 83 gcshare 0.5 %`（批 29 p50 28 / p99 71）；CP 视点 37 fps；截图 `temp/b30fin.png`
（Central Park Oasis）、`temp/b30m.png`（Mall → Bethesda）、`temp/b30be.png`（Bethesda / Lake）、
`temp/b30r3.png`（reservoir + 环道 + loop drives）、`temp/b30bel.png`（Belvedere / Vista Rock）；临时验证
机位已还原。web 17.28 MB / 73.5 s，`verify-web --only nyc-m36 --shots` PASS（28 行 / 1258×702 / 5.5 s /
298 KB）；`regress-b17` 14/15（`compute-m43` 假红，exit 0）。未做：CP 长椅 / 路灯 / 公园林（street-details
§7B1–B4）、岩石十二面体雕刻细节、perimeter wall / reservoir 纹理、码头棚屋、borough 道路 / 高速 / 街具、
外桥 GWB / Verrazzano、外岛阴影 / 地图岛层 → §4。

**批次 31 完成记录（2026-12-29）**：外岛道路 / 街具与内容贴图落地（设计 D367–D371）。
`tools/gen-nyc.cjs` 在 island.bin bridges 段后追加 `avenues`（22 条：x + 每段 z0/z1/w/lanes/dir）与
`streets`（132 条：n/z + 每条 run x0/x1/dir/w）；`island.bin` 3,887,095 → **3,894,275 B**（+7,180 B）。
`CityIsland` 读进 `_geo["avenues"] / _geo["streets"]` 并在 `_buildSubway` 之后调 `CityOuter.build`；
新增 `addOuterGeo / addOuterStatic / addOuterGroup`。新 `CityOuter.as`（525 行）：
**标线** 2 个静态 mesh（`outer-paint` / `outer-paint-yellow`，29,362 个平面四边形：大道白虚线按
`b=1..lanes-1` 对齐车道网格、双黄线、每路口 2 组人行横道；y −0.018 / −0.015）；
**街具** 8 条 `DynMesh` 批次（`_dPole / _dHousing / _dBlade / _dLens / _dBulb / _dGlobe / _dHydrant /
_dMailbox`）装成一个 `outer-street` 组：每大道×横街路口 NE/SW 对角 2 根 6.4 m 信号杆（路名牌 / WALK 盒 /
6.5 m 悬臂 / 转角 cobra / 大道灯箱 + 横街 90° 灯箱各 3 灯）、大道 38 m 交替 8.4 m cobra、横街 54 m 交替
3.7 m 铸铁球灯、每路口区间 2 个消防栓 + 1 个邮箱。日志 `signals 1068 (2136 masts) / cobras 2713 /
posts 4827 / hydrants 2567 / mailboxes 1287 / paint quads 29362`。首版把街具合并进静态 `CityGeo`
（1,847,872 顶点 / 913,668 三角 / `meshes 542` / p50 36 / rss 3102 MB），改实例化 + `LIMIT 1800` 后
`CityIsland meshes 319`（与批 30 同）/ p50 30–31 / rss 2285–2304 MB。**引擎侧修复根因**：`DynMesh.emitGeometry`
的 uv 一直全 0，任何带 map 的实例化批次只采一个纹素；本批补每 quad 0..1 投影 UV，±X 面交换成
`u=1−v_old, v=u_old`，门贴 / 车牌 / 机身字 / 公交牌 / 路名牌全部正向显示。`CityTextures.as`（1510 行）
新增 8 张贴图：`pedCloth / carPaint / carGlass / tireTread / taxiDoor / nyPlate / busDest / heliDecal`；
`PedRender` 加布纹；`TrafficRender` 车漆 / 玻璃 / 轮胎加图并拆出 12 槽 `_busSign`（`MeshBasicMaterial` +
`busDest`）；`PlayerRender` 车漆 / 玻璃 / 轮胎加图并新增 `_door`（2 槽 `taxiDoor`，±X 0.006×0.28×0.72）、
`_plate`（2 槽 `nyPlate`，前 y 0.485 / 后 y 0.772）、`_heliDecal`（2 槽 `heliDecal`，x±1.166 ×
0.34×1.45）。首版 `carPaint` ±10 %、`pedCloth` ±12 % 在实拍上读出横向罗纹 / 灯芯绒横条，降到 ±1.5 % /
2 px 后消失。native materials 121 → **132**（+ CityOuter 7 / 内容贴图 4）；512 帧 `p50 30–31 p95 32
p99 34–76 max 120–1747 rss 2285–2304 MB gcmax 1–80`（批 30 p50 28 / rss 2187）；`island ms(load 2145,
build 996)`；截图 `temp/b31final.png`（默认追尾 / 后牌 7Y48）、`temp/b31texact2.png`（门贴正向）、
`temp/b31texheli2.png`（机身 N360NY 涂装带）、`temp/b31texwalk2.png`（行人外观）、`temp/b31a.png` /
`temp/b31h2–h4.png`（外岛标线 / 灯杆俯瞰）；临时改 `Cameras.as` 已还原；web 17.35 MB / 81.6 s，
`verify-web --only nyc-m36 --shots` PASS（28 行 / 1258×702 / 7.7 s / 318 KB）；`regress-b17` 14/15
（`compute-m43` 正则假红，exit 0）。未做：外区程序化街网、高速、桥上交通 / 行人、外岛信号动态 / 剔除 /
球灯 dome、公交分线路签图集等 → §4。

**批次 24 完成记录（2026-12-29）**：行人系统全线落地（设计 D330–D334）。新文件 `PedNav.as`（2 m 栅格 `901×1226`，`_bld`/`_blk` 两张 `Vector.<int>` + 公园环，`blockAt/blockedAt/parkAt/onSidewalk/walkable/groundAt`）、`Ped.as`（状态记录）、`PedRoutes.as`（`along` 内缩 1.7/2.8 m、`across` 信号路口、`links` 32 m/0.2/20 m、`next(4 args)` 目标加权、`detour` 9 列 DP 条带）、`PedRig.as`（2775 行：15 骨、`GAIT_*`/`IDLE_*` 逐字、足部 IK、空中段、`personAppearance` 12 浮点打包、`PRONE_RISE`/`SUPINE_RISE`）、`PedRender.as`（16 近 / 6 远盒体 + 共享材质，`iColor` + `iRot` 通道）、`Ragdoll.as`（1134 行：`MASS/RADIUS/RIGID/RANGE/JOINT_*`、`SUBSTEP 1/120`、`ITERATIONS 4`、`TONE 14`、`SOFT_*`、`step(dt, nav, movers)`）、`PedMover.as` + `VehShape.as`（`BODY_SPECS` 盒体替代 8 cm 高度场）、`Crowd.as`（重写 2078 行：全程 port `pedestrian-system.js`）。基础设施：`CityNative.VS_INSTANCED_COLOR_ROT`（`iRot` @6）、`CityNativeSet.mirror(..., rot)`、`CityNative.addTree` 按 `iRot` 属性挑变体、`DynMesh` 的 `iRot` 流与 `partAt`、`TRoadNode.walkers/curb`、`Traffic` 的 `walkOn/mayCross/pedestrianOn/pedsOut/fallenGap/gatherMovers/feelFallen` + 宿主访问器（`crowd` 字段）、`NycM36` 改 `new Crowd(d, _traffic)`。验证：原生 512 帧 `p50 17 p95 17 p99 18–20 over17ms 7–22`、`gcshare 0–0.2 %`、`rss 689–708 MB`；日志 `200 cars + 12 buses, 480 pedestrians`、`72 materials native (lit + unlit)`；街景 `temp/b24d-crop.png` / `temp/b24g-crop.png`；临时 DBG（已撤回）驾驶全油门撞人 `temp/nyc-b24e.log`：f=600 `fallen=1` → 躺 ~7 s → f=1080 `fallen=0`，车辆按 `fallenGap` 刹停；web 12.74 MB / 66.7 s，`verify-web` PASS（59.5 fps）；`regress-b17` 3/3。放样人体、性别/发型 morph、长发壳、手指、袖口裁线、行人影子（`maskShadowNode`）、撞击火花（`setHitListener`）、撞击回弹只沿车向、建筑刚性碰撞体、`canDodge` 未带 `shift`、`pedGround` 每帧函数对象记入 §4。

---

## 4. 遗留（当前不可实现 / 明确不做）

| 项 | 原因 |
|---|---|
| TSL 节点图逐节点照搬 | 载体无 WebGPU/TSL；按 §2 表的**视觉结果与常量**用 GLSL ES 3.00 重写，不逐句翻译 |
| WebGPU 存储缓冲内 GPU 蒙皮（34 vec4/人） | 三端都没有 SSBO 通道；24 批落地为「每骨盒体 + 每实例四元数」（`iRot` @6，`PedRender` 16/6 部件两级 LOD，8 个骨 pose 每帧写进实例流，CPU 端解算姿态），实测 512 帧 `p50 17 p99 18–20` |
| 行人放样几何（`TORSO/LEG/ARM/HAND/HEAD` 环带、~2000 / ~600 顶点）、性别与发型 morph（女性 delta / 长发壳）、拇指、袖口与裤脚裁线 | 本 kit 无放样与 morph 通道；24 批用每骨盒体（16 近 / 6 远）+ `personAppearance` 的 `code` 区分前臂 / 小腿露肤（批 24 登记） |
| 行人影子（`maskShadowNode`） | 后端无 MSAA-alpha 掩码阴影通道；24 批行人 `castShadow = false`（批 24 登记） |
| 撞击火花与碰撞报告监听（`setHitListener`） | 本 demo 无粒子 / 火花系统，`knockDown` 里回调点无 consumer（`TODO-B24(onHit)`，批 24 登记） |
| 驾驶撞击回弹的侧向与悬挂部分（`vx/vz` 侧向冲量、`pitchVel` 车架下沉） | 驾驶模式车没有侧向速度与悬挂弹簧；`feelFallen()` 只把沿车向冲量加到 `_driveV`（批 24 登记） |
| 建筑刚性碰撞体（ragdoll 撞墙 / 街具） | 本 app 无 collider 数据；`Ragdoll.step` 跳过墙体通道，只用 `PedNav.groundAt` 的地面台阶与车辆 mover（批 24 登记） |
| `canDodge` 探针带当前 `shift`（参考从偏移后的线点量拐角余量） | `PedRoutes.canDodge(ax,az,ux,uz,t,offset)` 从线点量（差 ≤ `LINE_SHIFT 1.3 m`，`TODO-B24(dodge)`，批 24 登记） |
| `pedGround` 每帧静态方法值（每近处行人 1 个 `as_fn` 小对象） | 现按 `PedRig.update(..., ground, p, ...)` 传函数值；热点若显现再改缓存字段（`TODO-B24(groundfn)`，批 24 登记） |
| 约 240 盏聚簇实灯（SpotLight/PointLight） | 原生通道 loose uniform 无数组/结构化缓冲；按参考「灯池贴片 + 自发光 + 少量点光」近似，多灯按最近 N 盏 uniform 另行设计 |
| `alphaToCoverage`、`maskShadowNode` | 后端无 MSAA-alpha 通道；用 `alphaTest` 等价 |
| FSR1 上采样 | 无 FSR 库；我们按全分辨率绘制（无放大需求） |
| PMREM 15 Hz 重烘环境图 | 我们用 `SkyRig` 天穹 + `CityProbe` 4 面 256²，等价近似 |
| `localStorage` 玩家状态持久化 | as3compiler 运行期无 localStorage；需先在运行时补（另排任务） |
| 手柄 / 触屏控件 | 运行期无 Gamepad / Touch 输入（web 键盘也未接：`web_glue.cc` `(void)on_key;`） |
| HRTF `PannerNode` 与 WebAudio 图 | 无 WebAudio；27 批改为 PCM 预烤 + `SoundChannel` 音量/声像（立体声 pan），10 Hz 控制率与池 / 范围 / 事件规则按参考 |
| 音频连续变调、多普勒、滤波节点驱动 | `flash.media` 无 `playbackRate`、无滤波 / 自动化节点；27 批排气按 rpm 档位表最近邻切缓冲、警笛预烤 wail / yelp 两版、风床阵风预烤进 PCM；多普勒不做 |
| 音频 3 射线遮挡与包围度（`audio-acoustics.js`） | 无每声源滤波 / 增益自动化通道；27 批只做距离淡出 + 声像，`airCutoff` / `directGain` / enclosure 不做 |
| 音频 `load` / 换挡瞬态、小设备池 `{6,1,5}`、`localStorage['nyc-sound']` | 引擎状态用速度 6 档齿比；硬件并发 / 指针粗粒度查询缺失（固定 `{8,2,8}`）；运行期无 localStorage（默认关，面板 `Ambience` 开关） |
| 真实屏幕空间反射（SSR） + 建筑高度图反射 | **批 40 已落地**（见 §8 批 40 完成记录：`NycReflections` ReprojectedBeauty + traceLinear SSR + 6 级粗糙度模糊 + 4 m 高度图建筑反射默认全开；湿路默认走 SSR 并退役平面镜 `CityReflection` 遍历，`planarMirror` A/B 键可对照；立面玻璃幕墙材质参数待批 41–42 切换后进一步对齐） |
| GTAO + 空间降噪 / `street-light` 街谷天光反弹体 / Times Sq 屏幕光体 | **批 39 已落地**（见 §8 批次 39 完成记录：三效果默认开且双端 Web 全画质，开关中性回退；剩余项为 channel-light 0.5 s 离线表、street 2D 图集更新节奏；`lightMat` sampler 16/16 已满） |
| 精确两级联阴影（2×2048） | **批 38 已落地**（见 §8 批次 38 完成记录：`NycSunShadow` 2×2048² PCSS + shade + 交叉淡化，非旧 `depth32f` 深度比较器而是 R32F 颜色深度编码；剩余外岛 caster 与未做项见批 38 记录） |
| 广场长椅 / 花池（`addBench`/`addPlanter`） | 29 批已落 `landmarks.js` 的 Bryant Park 草坪盒与 11 地标，但 `city-grid.js` 的 `pavedPlazaRects` 仍未写进 fixture；长椅 / 花池尚无可调用矩形表，留待广场数据批次 |
| 铸铁路灯的影子代理（`shadowStandIn`） | **批 38 已建 `NycSunShadow` 500 m cell 代理网格通道**（opt-in `userData["shadowStandIn"]` 或大楼尺寸规则）；铸铁街具专用 `castOnly` 简化形状通道尚未接（外岛/细杆投影归批 44–45/52，见批 38 未做项 2） |
| canyon 天空 AO（`aoNode = canyonSkyAONode()`） | **已闭环**：`canyonSkyAO` 工具函数批 41 落地于 `NycShaderLib.MATERIAL_TOOLS` 并探针验证；批 42 主体立面进 G-buffer 后由 `FS_LIGHT` 的 `streetVis`（`NycStreetLight.nycStreetVisibility` 内部即 `nycCanyonSkyAO` + 街谷体积光混合）经 `aoTotal` 统一乘到漫/镜面间接光。参考 preWar/curtain 材质不设 `mat.aoNode`（`aoNode` 仅树叶用），故立面材质 `ao=1.0` 不重复叠 AO |
| 立面逐像素细节（室内视差 `evaluateApartmentInterior`、远景聚簇亮窗 `distantWindowLight`、转角石垛 1.2 m / 女儿墙 0.32 m 压顶 / 按米对齐开间） | **批 42 已全部落地**于五种调查立面 G-buffer 材质并经 native/Web 双端 20/20 专探针回读与 16 机位 A/B（MAE 39.232→36.566，SSIM 0.3472→0.3809）验证（见 §8 批 42 完成记录） |
| 水塔三部件实例化（腿架/桶/锥 12 边，桶板/铁箍纹理，MAX 1400） | **批 41 已落地**（3 件式 12 边几何 + 28 板条/5 铁箍 G-buffer 材质与 535 座全岛实例，见批 41 完成记录；参考 `MAX 1400` 为 560 m 流式池上限，距离流式增删归批 52） |
| 网页键盘输入、Web GPU 专属降级提示 | 引擎侧未接（见上） |
| 屏幕空间 LOOK（`LOOKS` 的 exposure / contrast 绕 0.18 / saturation / balance split-tone / vignette 0.12 / bloom 0.35 分辨率 + 阈值 + 模糊） | 本渲染器是直接呈现（`CityNative.FS` 内 ACES），没有后期 RT 链；22 批把 4 套 LOOK 原值收进 `LightPresets`，exposure 通过 `SUN_K` / `hemiK` 标定折进光常量，`toneMappingExposure` 保持 1.30（批 22 登记） |
| Preetham `skyExposure` 物理亮度窗（twilight 6.0 / midnight 0.022 的对数过渡） | 无 Preetham 天空，天穹是位图渐变；22 批把 `skyExposure` 保留在状态对象并对数插值，但天穹按 `skyTop/skyHorizon` 常量化（批 22 登记） |
| `canyonBounce`（预设的街谷反弹光量 0.52/0.58/0.32/0.18） | 状态对象保留该值；本渲染器没有间接反弹项可乘（ HemisphereLight fill 的 ground 色承担等效作用）（批 22 登记） |
| 车辆动态灯（96 盏头灯 SpotLight + 28 盏高速 + 6 盏警灯 PointLight） | 原生通道 loose uniform 无数组 / 结构化缓冲；23 批改为自发光灯箱（头 / 尾 / 转向 / 警灯 / 顶灯 / 目的地牌），车灯不再照亮路面（批 23 登记） |
| 车-车 / 车-人 SAT 刚体接触（推挤、打转、撞车双闪计时） | 23 批不做刚体接触；驾驶模式碰前车即停（`hitTraffic` 有向盒重叠），AI 车间只靠占位池与 IDM 不重叠（批 23 登记） |
| 放样车身（~45 截面）、livery 贴花、轮辐、座舱内饰、车牌 `7Y48` | 本 kit 无放样几何与 TSL 车漆着色器；23 批用 `BODY_SPECS` 尺寸的盒 + 梯形座舱 + 车顶盖重建，车牌 / 贴花只做纯色（批 23 登记） |
| 90 m proxy LOD、车底接触阴影平面、碰撞火花 | 无代理网格通道 / 无粒子系统；23 批车辆始终画全细节，阴影走 `CityShadow` 实例化遮挡（批 23 登记） |
| 高速车流（滨河高速 4 车道 × 2 条，每 24–74 m 一辆，IDM） | 本 fixture 只有中城网格，没有高速数据；随第 28 批全岛数据（`boroughs.js` 高速）一起做 |
| 放样玩家车身（出租放样壳、单车车架与圆环轮对 / 轮辐、直升机放样机身与旋翼扫掠模糊 / 运动 uniform、头盔曲面） | 本 kit 无放样几何（出租 / 直升机的目标就是 `createLoftedCarMaterial` 与 `helicopter.js` 轮廓放样）与圆环几何；25 批用 `PlayerRender` 盒批（`SHAPE_TAPER` 座舱、`SHAPE_CYL_X` 轮、4 片旋翼 2 交叉盒）+ `PedRig.ride` 骑手重建；31 批补了出租门贴 / NY 车牌 / 直升机 N360NY 涂装与车漆 / 玻璃 / 轮胎贴图，但仍是平面薄盒贴片，不是放样曲面（批 25/31 登记） |
| 场景机位的草坪 / 地标数据（`bryantParkLawn`、观景点机位走 `landmarks.js`） | 29 批已完成：`Cameras` 的 Bryant Park 机位改用 NYPL 模型草坪实界（−277.5..−134.2 × 26.8..140.2，顶 1.47），其余机位仍按参考常量（批 25 登记，批 29 更新） |
| `feelFallen()` 对离散玩家实体的冲量写回 | 离散玩家实体在 `Controllers`（不是 `Traffic._driveV`），`Traffic` 只读其位置 / 速度；被倒地行人撞到的冲量不写回（批 25 登记） |
| 双指捏合与手柄输入（`Cameras.pinch` / `applyGamepadInput`） | 平台无多点触控事件与 Gamepad 后端；`pinch(previous, distance)` 方法已就位但无人调用，手柄整段不移植（批 25 登记） |
| 地图无数据图层：曼哈顿海岸线 / 码头 / 外区（boroughs、NJ / Brooklyn / Queens 陆地、滨河高速、桥）、地标琥珀色地块、区域 / 区名水印、中央公园草坪・园路・池塘 | 本 fixture 只有中城窗口（`meta.window [-900,-1500,900,950]`）；`NycMap` 以 `MAP.land` 整块铺底 + 5 个公园环 + 354 街区 + 15 大道 / 32 横街 + 3,384 栋楼轮廓绘制，随第 28 批全岛数据（批 26 登记） |
| 沿路街名标注（`drawRoadLabels`，参考 2846 项锚点表）与全屏地图地标短名标签 | 该表即图层本身，fixture 没有；名称改在街牌 / 悬停行 / 搜索结果中呈现，全屏地图地标只画圆点（批 26 登记） |
| HUD 视觉细节：`backdrop-filter` 模糊 / `feTurbulence` 噪点 / 内阴影 / 文本阴影 / 两条舞台暗角、弹层缩放入场与 `rise-in`、悬停与按压过渡、tooltip、`:focus-visible`；`Inter` 字体（用 Segoe UI，600–800 权重塌到 bold）；文字 alpha 预混成实色（TextField 无字形 alpha）；`text-overflow: ellipsis`（超长名称撑宽而非截断）；未激活时间按钮保留 13 px 标签；无响应式断点（1240/1080/820/620）与触屏布局；品牌行无 GitHub 链接；高度无千分位（批 26 登记） | 展示层缺对应能力 / 刻意简化；小地图圆角用四个角盖近似 `clip`（本运行期无 mask 对象），FOV 锥用预烤 128 px 楔形位图代替径向渐变，`+ - C F` 控制键为文字键帽代替 SVG 图标（批 26 登记） |
| 地图搜索的高亮形状（参考按每条街的实际折线段高亮，我们画中心直线）与全地图拖动不夹边（我们夹在窗口半幅，传送点夹在窗口内缩 12 m） | fixture 道路是直线记录（`a` = x 或 z + extents），没有参考的折线段表（批 26 登记） |
| 地标专属 TSL 材质与细节（`createPreWarBuildingMaterial` / `createCurtainWallMaterial` / `createChryslerCrownMaterial` / `createBillboardMaterial` 的地标变体、钟面 / 雕饰 / 玻璃幕墙区分） | **部分推进**：preWar/curtain 逐像素 G-buffer 材质与 `boxLocal` 模板（`facadeBoxMaterial` 含 `MARBLE`/幕墙参数入口）批 42 已就绪并经探针验证；手工地标合并 `DynMesh` 几何拆出逐盒未旋转 boxLocal 立面、`MARBLE_STONE`/`SILVER_CURTAIN`/`BRONZE_CURTAIN` 精确参数模板场景接入，以及 Chrysler 王冠/钟面与广告牌专属材质归 **批 44 / 批 43**（见批 42 移交项①） |
| 其余 25 条地标记录（NYSE / Woolworth / Bank of America 等）与 11 个手工模型之外的细节 | 参考 `landmarks.js` 只手工建 11 栋；29 批照参考只做这 11 栋（保留矩形之外仍按调查楼壳绘制），其余 25 条记录作为数据与地图锚点，不做额外模型 |
| 外桥与桥上交通：GWB / Verrazzano（`OUTER_BRIDGES` 2 座）、桥面车道 / 车辆 / 行人 / tram、桥体 collider | 29 批只做参考 `EAST_RIVER_BRIDGES` 4 座东河桥的静态几何（18,303 parts / 13 meshes）；`OUTER_BRIDGES` 未建；桥面不接 `Traffic` / `Crowd` / `Colliders`，无车流与行人（批 29 登记） |
| 桥梁细节：锚碇真实拱券 / 雕饰、Queensboro 塔顶 finial / 桥面细节、桥上灯柱实灯、悬索曲线 / 吊索 LOD | 29 批锚碇用台阶盒 + 盲拱面板近似，桥塔与索几何按参考常量重建但无装饰网格；桥灯用自发光小盒，不投光；18,303 根杆 / 块静态合并成 13 个 mesh，无实例化 / LOD（批 29 登记）；p50 23 → 28 ms 的增量主要来自桥体（设计 D359） |
| Central Park 长椅 / 路灯 / 公园林（`lineBedEdges` 的 `addBench/addLamp`、street-details §7B1–B4 的 5th Ave / CPW 边界林、Ramble / 林地 / 林荫道 | 30 批已完成 drives / sites / 水体 / 桥 / Mall / Bethesda / 岩石 / Belvedere / 广场；CP 公共设施与密集公园林仍缺：CP 长椅 / 路灯实例、公园 woodland 树木散布（会新增数万棵树，受 707 万顶点/材质预算约束，随树 LOD 一体做）以及 `GEO.centralPark.paths`（数据本身为空） |
| Central Park 岩石 / 墙 / 水库细节 | 30 批用低模半椭球近似 Manhattan Schist（参考为雕刻十二面体并旋转 / 侧岩偏移），CP 围栏侧墙为纯色无砌石贴图，reservoir 环道只有外壁 + 顶环带，基座 / 水体没有参考的 `createParkWallMaterial` / 水面细节（批 30 登记） |
| 码头细节（69 码头的棚屋 / 裙房 / 岸壁）与滨水设施 | `CityIsland` 只画码头甲板四边形（0.02）；棚屋建筑、栏杆、灯、渡轮码头与岸壁几何未建 |
| 外区（boroughs）程序化街网、高速与街区路面细节 | 31 批已移植真实曼哈顿 `GEO.avenues` 22 条 + `GEO.streets` 132 条（`island.bin` 尾段）与 `CityOuter` 标线 / 街具；参考 `boroughs.js ZONE_LIST` 的 12 区程序化网格经 `temp/measure-outer.cjs` 实测 **7,337 run / 5,248,820 点**（24 m 步进），按 250 m 建筑桶过滤后仅 16 run / 203 点且与真实楼群错位 ⇒ 不搬，外区（Queens / Brooklyn / Bronx / NJ / SI）没有大道 / 横街 / 标线 / 信号 / 路灯 / 消防栓 / 邮箱；FDR / West Side Hwy 高速、外岛建筑店面 / party wall / 屋顶细节 / 1 km 网格仍缺（批 31 登记） |
| 外岛街具的精细行为：动态信号灯态 / dome 球灯 / 剔除 / 灯池 | `CityOuter` 的信号镜片是每实例 `colorAt` 的静态色（大道恒绿 / 横街恒红；窗口内由时钟 `CitySignals.lensMaterial` 的 `ShaderMaterial` 驱动，但该材质没有实例化顶点阶段）；铸铁球灯是 0.40³ 盒而不是窗口的 `addDome`；`outer-street` 组和 `addOuterStatic` 标线都不进 per-cell 距离 / 视锥剔除（`frustumCulled=false`）；外岛 cobra / 球灯没有窗口的加色灯池圆盘；路名牌沿用单一 `streetBlade()` 文案（参考同样单一文案） | 均为批 31 刻意近似 / 性能取舍；后续可给 `CitySignals` 补实例化材质、给外岛街具分块剔除（批 31 登记） |
| 车辆内容贴图的剩余项 | 31 批已加 `carPaint / carGlass / tireTread / busDest / taxiDoor / nyPlate / heliDecal / pedCloth`：车流与玩家车漆 / 玻璃 / 轮胎有程序化贴图，玩家出租有门贴与前后 NY 车牌，玩家直升机有 N360NY 侧涂装带，公交有琥珀 LED 目的地牌（全车队统一 `M15 CITY HALL`，不是参考的 7 行路线图集 / 分 livery 变体）；AI 车流无门贴 / 车牌，门贴 / 涂装仍是平面薄盒贴在盒体上（无放样曲面 UV 贴合），无单车专属贴花 | 参考的放样车身 / 曲面门贴 / 轮辐着色器、公交路线图集与 AI 车牌仍登记 §4；批 31 只补「内容贴图」通道与可复用的 `DynMesh` UV（批 31 登记） |
| 外岛建筑 / 树阴影与完整 LOD | `BLD_SHADOW = 0`：岛层不进 `CityShadow`（阴影 RT 仅覆盖玩家约 300 m，参考用 shadow proxy 网格切 500 m 格）；外岛建筑 2 km 单 LOD（参考 1 km 单元 + 店面桶 + 遮挡）；外侧树静态合并（无参考的 3 级细节：twig/branch/canopy LOD、树皮管、3 tile 叶图集，只有 9 个交叉叶卡）；外岛地铁口为井口 + 3 面绿框（非 7 件套细节） |
| 全屏地图岛层数据图层（海岸线 / 码头 / 外区 / 桥 / 中央公园园路・池塘 / 地标地块） | `NycMap` 仍以批 26 的中城窗口底图绘制（`MAP.land` 整块 + 5 公园环 + 354 街区）；`island.bin` 的 landRings / piers / bridges / centralPark 数据已就位但未接入地图绘制（第 28 批登记） |
| 引擎 D3D12 程序池 / 常量预算与桥 / 地标 / 公园无按需分级 | 阶段五百零五把程序池 96 → 256、常量区域 1024 → 2048；29 批加地标 / 桥 27 材质到 **114**、30 批 CP 净增 7 材质到 **121**，程序池仍够（p50 28 / p99 74 ms），但桥 18,303 杆 / 地标 227 parts / 公园 985 parts 都是静态合并、无实例化 / LOD（参考每材质一个 `InstancedMesh` + `scene-culling`）；若继续加外岛街具 / 桥 / 地标 / CP 林，优先做实例化 + LOD 或继续扩池并实测（批 29/30 登记） |
| 平面反射的范围剪裁（`CityReflection._skipInReflection`） | 60 fps 预算：全量镜像 walk（130 mesh / 约 1.0 M 反射顶点）约 5.5 ms CPU，叠加主 pass / 阴影后超 16.7 ms；32 批在镜像相机 `traverse` 时临时隐藏地面层与街道小件（`contact-shadow*/paint*/manholes*/sidewalks*/curbs*/signal-*/lamp-pool*/lamp-cobras*/lamp-bulbs*/subway-*/cart-*/mailboxes*/steam-*/tree-pit-*/tree-grate*/trunks*/leaves*/ground*/god-rays*/rays*/parks#*/street-blades*/walk-boxes*/ped-posts*/ped-globes*/hydrants*/cornices*/hvac-units*/scaffold-sheds*`）、整组 `bridges` / `outer-street` / `park`、岛层 `island-trees*` / `island-piers*` / `island-subway-*` / `island-parks*` / `island-sidewalks*` / `outer-paint*`；保留天空 / 建筑（含岛层楼群・屋顶・地标・陆海）/ 底商 / 雨棚 / 水塔 / 消防梯 / 广告牌 / 建筑冠 / 车流 / 人群 / 玩家。主 pass 仍完整绘制全部对象，渲染后立即恢复可见性（批 32 登记） |
