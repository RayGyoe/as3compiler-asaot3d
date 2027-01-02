# nyc-m36 · 中城街道复刻（slop-newyork）

`mrdoob/slop-newyork`（three.js r18x + WebGPU/TSL 的纽约中城街道模拟）的 asaot3d 复刻。
区别只有一条：这里没有 WebGPU / TSL 材质系统，材质全部走**原生 shader 通道**
（GLSL ES 3.00 由 `stage3d` 编成 HLSL/Metal），由 as-aot 编成原生可执行文件。
静态建筑仍是**焊死**的（47 个静态 mesh，见下表）；车 / 行人走**原生实例化**（每帧只写每实例
`iXform`/`iSize`，`VS_INSTANCED`）。kit 已有 `InstancedMesh`（M40）与 GPU compute（M43，D3D12）——
这座城的车 / 行人用的是**自己手写的每实例属性**（`DynMesh`，不是 kit 的 `InstancedMesh` 类），**不用 compute**（compute 由 `ocean-m34` 用）。
AGAL 回退**已删除**：拿不到原生通道时 `NycM36` 直接抛错——同一份画面不允许有第二套渲染器冒充。

```bash
./build.sh            # AOT（默认）：.as → C → NycM36.exe，只编不跑
./build.sh aot --run  # 构建后直接运行
```

> **v2 对标路线图（2027-01-01，对标 `slop-newyork@3c90d3d`：批 33–44 已完成，批 45–53 连续实施中）**：
> 参考新版为 WebGPU 延迟渲染管线（G-buffer/GTAO/SSR/高度图反射/自动曝光/AgX/Bloom/FSR1）。新版逐项对照、TSL→GLSL 公式表、引擎补丁清单、Web 全画质预算与批次 33–53 路线图见 **[docs/threejs-gap.md](docs/threejs-gap.md)**（批次 33 实测批注见其 M1 小节；旧 `c6426ce` 档案在附录 A）。
> 批 33 已交付全量 v2 数据/贴图/字体离线包与语义别名表（`assets/nyc/v2/tex/aliases.json`）、A/B 台架与 24 张参考基准图、Web 大资源按需加载通道，以及当前旧渲染器的[对齐前起点评分报告](docs/ab-starting-score.md)。
> 批 36–37 已交付六附件 G-buffer 延迟渲染、`NycSky` 大气天空 + 四预设 PMREM 交叉淡化与 `NycPost` 线性 HDR 后期（自动曝光/LOOKS/Bloom/AgX/sRGB + FSR1）。批 38 已交付 `NycSunShadow` 两级联 PCSS 软阴影（2×2048²、Vogel 8 搜 5/14 滤、坡度 bias、texel snap）+ `shade` 高度图远景阴影 + `shadowStandIn` 代理 caster（替代旧单图 `CityShadow`），并配套 `as3compiler` v0.4.501–v0.4.502（D3D12/WebGL2 松散 uniform 表 64→128、三后端 Stage3D 与 native 渲染目标通道互斥修复）；`nyc-shadow` 双端探针各 30/30 PASS，native A01 稳态 p50/p95 17 ms，16 机位平均 MAE 44.05→41.88（明细与剩余项见 `docs/threejs-gap.md` §8 批 38 记录）。
> 批 39 已交付 `NycAo`（GTAO `radius=2.0`/`samples=16`/`DIRECTIONS=3`/0.375 分辨率 + fast 空间 `DenoiseNode` 2 pass）、`NycStreetLight`（街谷天光可见度与阳光反弹体，等价 2048×256 RGBA16F 2D 图集替代 3D compute 体矩）与 `NycScreenLight`（Times Sq 12 通道屏幕光体，192×2480 RGBA16F 体光 + 768×2480 cast 图集 + 450 s 广告周期通道亮度表），三者默认全开且可经 `NycM36Ab.json` 独立开关；配套 `as3compiler` **v0.4.503** 根修 WebGL2 在堆 >2 GiB 后的纹理上传/读回 `0x502`（Emscripten 有符号 `>>` 算 `srcOffset` 溢出成负数，`--js-library vendor/webgl_heap_offsets.js` 用 `Math.floor` 覆写五入口）。`nyc-ao` 双端探针各 **33/33 PASS**，`nyc-tables` WebGL2 18/18，`verify-web` 1/1 PASS 并已发布 GitHub Pages 实测零报错；native 16 机位平均 MAE **41.878→40.276**、SSIM **0.3366→0.3376**，全关（`allOff`）与批 38 像素 MAE **0.000–0.095** 逐位等价回退，A01 稳态 p50 **17.00 ms**（p95 17–18 ms）。`lightMat` sampler 已达 **16/16 满额**，后续新效果须先合并或复用槽位（详见 `docs/threejs-gap.md` §8 批 39 记录）。
> 批 40 已交付 `NycReflections`（7 组全屏 pass，内部 0.75 分辨率、DPR=1：深度历史 ping-pong、ReprojectedBeauty 上一帧重投影、ReflectedScene 包装、traceLinear SSR `maxDistance=42`/`thickness=0.85`/`quality=0.25`/`hitPrevInFront` 门控 + 8 次二分、写原生 mip 0..5 的 3×3 粗糙度模糊链 `lod=rough²*5`、4 m 高度图建筑反射 `DISTANCE=1100`/`STEPS=24`/`FLOOR=3.8`/`BAY=3` + PMREM 天空合成），湿路默认改走 SSR/建筑反射并退役 `CityReflection` 平面镜整场景遍历（保留 `reflections`/`ssr`/`planarMirror` A/B 开关）；延迟/前向补齐真实相机/模型运动矢量与 `velocityViewZ`、forward 湿路按参考 `1/255` metalness 下限进入 SSR，`lightMat` 复用旧 3×3 阴影 sampler 槽保持 **16/16 满额**并做多重散射补偿。配套 `as3compiler` 根修两项 D3D12 顽疾并已推 `origin/main`：同队列 Skia/Stage3D 命令列表重叠 TDR（`f818260`/`2085a9a` 提交节奏）与纹理 `dispose()` 后 native 槽位 UAF（`6c50e95`，`CreateShaderResourceView` 内 `0xC0000005`）。`nyc-reflections` 新探针 D3D12/WebGL2 各 **14/14 PASS**，5 个既有探针双端全绿（shadow 30/deferred 22/post 21/ao 33）；`verify-web` PASS 并已发布 GitHub Pages 实测 `__ascErrors=0`、零 GL/反射错误。16 机位平均 MAE **40.276→39.156**、SSIM **0.3376→0.3458**，A01 稳态 p50 **17.00 ms**（退役平面镜抵消 SSR 增量，详见 `docs/threejs-gap.md` §8 批 40 记录）。
> 批 41 已交付立面公共材质底座与按材质 G-buffer 编译缓存（`NycFacadeMaterials` 共享模板缓存 + `MAX_PROGRAMS=24` 显式超界抛错，`NycDeferred` 识别 `GbCustom_` 前缀直接用共享模板渲染 6-MRT，楼间随机经 per-vertex `aBox` 在 VS 算 `buildingLookHash` 驱动而非按楼编 program；`NycShaderLib` 增 `intervalCoverage`/`distantWindowLight`/`canyonSkyAO`/`flatRoof`/`weatheredStone`/`facadeCell` 工具层；内岛屋顶切 `flatRoof` G-buffer，旧六棱柱水塔退役换 `NycRoofDetails` 3 件式 12 边杉木水塔 535 座 + 13643 石材檐口 + 1042 HVAC，6 个实例化 G-buffer draw 落地）。专属探针 native/Web 各 **25/25 PASS**，5 个既有探针双端 10/10 全绿，`verify-web` PASS 并已发布 GitHub Pages 实测 `gbCustom=6`、`__ascErrors=0`（详见 `docs/threejs-gap.md` §8 批 41 完成记录）。
> 批 42 已交付五种调查立面的逐像素 G-buffer GLSL 材质（`NycShaderLib` 新增 preWar/curtain/entrance 片段库：砖缝砂浆与 `bumpNormal`、窗框中梃/窗台过梁/腰线齿饰/空调箱、幕墙竖梃/玻璃色调/热弯曲法线/`metal=0.72`、`homeInterior`/`officeInterior` ray-box 视差房间与 `distantWindowLight` 夜窗、`buildingEntrance` 门洞；`NycFacadeMaterials` 新增 `facadeStyleMaterial(0..5)` 与 boxLocal `facadeBoxMaterial` 共享模板，角部 1.2m 石垛、0.32m 压顶、贴邻山墙 `partyWallHeightLocal` 空白墙；`CityGeo.addFacadeWall` 写 `aBox`/`aWall`，`CityBuilder` 内岛楼壳与 `CityIsland` 外岛楼壳全部合批进 6-MRT G-buffer，复用缓存单例 0 额外材质实例）。专属探针 native/Web 各 **20/20 PASS**，6 探针双端 12/12 全绿，16 机位 MAE **39.232→36.566**、SSIM **0.3472→0.3809**，65s soak p50=17ms 零挂死，`verify-web` PASS 并已发布 GitHub Pages 实测 `gbCustom=39`、`__ascErrors=0`（底层 3D 橱窗归批 43，地标合并网格逐盒 boxLocal 拆分与 TOWERS 归批 44；详见 `docs/threejs-gap.md` 批 42 完成记录）。
> 批 43 已交付地面 PBR / 湿路积水与铺装 / 草地与园路 G-buffer 材质（LEaN 沥青细节 + `uRoadWetness` 积水 roughness/metalness 水膜、混凝土板缝与裂纹、路缘、草地/草甸分模板、公园底纹）与 `NycGroundTex` 9 项离线烘焙贴图包（`assets/nyc/v2/tex/b43-ground-storefront.binz`，跨后端 R↔B 原地转换 + mip 1..N 渲染目标拷贝上传）、逐像素 ray-box 视差橱窗内景与 32 店名招牌条带 / 卷帘门（`GbCustom_storefront`，19,760 面）、按参考 `addBuildingDetails` 随机流精确放置的实例化雨篷（2,446，location 6/7 实例属性 + `iColor.x` 逐顶点 `part` 保持总流数 ≤8）与侧招（1,209），以及时代广场 7 块外墙外凸 0.35 m 的 `NycBillboardLed_` 前向 HDR 广告屏（10 spot 高光 + `uAdSheet` + `uNycTime` 9 s 轮换，单 draw 绘制）。同时根修 `NycDeferred.nycFresnel` 括号负号错误（原 `(f - f90*x5)/(1-x5)` 在掠射角产生巨额负 Fresnel 使路面黑屏，改为标准 Schlick `mix(f, f90, x5)`）并按参考 `applyIndirectCoverage` 语义合成 SSR 覆盖；修正 `makeTemplate` 自定义 uniform 必须传 `{ value: ... }` 盒子的调用与雨篷/侧招 VS `flat out` / FS `in` 插值不匹配导致的 WebGL2 link 失败；单目标通道（`CityProbe`/`CityReflection`）跳过 6-MRT `GbCustom_` 网格消除 1-RTT 1053 次无效 draw；`NycGroundTex` 原地色序交换 + `staging.dispose()` + 上传后 `System.gc()` 解决 32 位进程启动后 OOM。专属探针 `probes/nyc-ground-storefront` native/Web 各 **26/26 PASS**，既有探针回归双端全绿，16 机位对参考平均 MAE **36.566→35.108**、SSIM **0.3809→0.3966**（A13 黄昏湿路 MAE 35.69→20.14），65 s soak RSS 稳定在约 2.3 GB、p50=17 ms 零掉设备，`verify-web` PASS 并已发布 GitHub Pages 实测线上 `b43 textures ready` 且 `__ascErrors=0`（详见 `docs/threejs-gap.md` 批 43 完成记录）。
> 批 45 已交付完整树木系统重做（对齐参考 `trees.js` / `tree-impostors.js`）：`tools/nyc-v2/bake-b45-trees.mjs` 从参考运行时离线烘焙 `b45-trees.binz`（4,469,348 B，54,863 棵树 / 1,136 cell / 18 几何桶 + 外区 `BoroughIslandTrees`/`Trunks` 各 2,592 棵 + 树池 curb/soil/grate 共 55,494 实例 + 6 物种组 impostor 元数据）与 `b45-tex.binz`（14,964,243 B `B45TEXZ1`，树皮/叶图集 + 6 组多视角 impostor albedo/surf 图集，共 14 张纹理，运行时渲染 mip 1..10 链）。运行时 `CityTrees.as` 以 18 个固定容量 `InstancedBufferGeometry` 桶 + `instanceCount` 封顶实现参考 LOD（`LOD_NEAR=24m`、`LOD_MID=70m`、impostor 48m 起切至高度 cutoff 曲线，焦点移动 `UPDATE_STEP=4m` 门控），5 个参考 `lodProbeCounts` 机位 LOD 计数逐桶精确一致；`NycTreeShaders.as` 落地树皮/叶片风摆（WNW 主风向 + 阵风相位）、叶片透光与 GGX/PMREM/CSM 着色的 forward 材质（不占用 `NycFacadeMaterials` 24 槽，仍为 17/24；线性变体通过 `NYC_FWD_N37_DECLS` 复用 `uN37EnvA/B` 守住 8 sampler 槽上限），impostor 桶使用带 4 视角权重混合与 alpha 裁剪的独立 forward 材质，并配独立精简 alpha-test 阴影材质接入 `NycSunShadow.customShadowMaterial` 投影；`CityBuilder`/`CityIsland` 源头跳过被替代的旧近似树（`replacesTrees`），消除 32 位 VA 叠加压力。专探针 `probes/nyc-trees` D3D12 与 WebGL2 各 **23/23 PASS**，批 44 双端回归各 **28/28 PASS**；16 机位对参考平均 MAE **24.597→24.589**、SSIM **0.5726→0.5761**（A08 中央公园远眺 MAE **20.218→16.717**、批 44 缺失的公园树冠与外区树冠完整呈现，A14 批 44 因跳树暂退的阴影带保持消失且其余机位无回退失控）；65s soak 5 满窗 `p50` 全 17ms、零设备挂起/零缺 uniform/零 shader 失败，RSS 峰值 3063MB 后回落至稳态 2628MB；`verify-web` 1/1 PASS 且本地 WebGL2 全量浏览器跑到 `[CityTrees] finalized` 零异常（详见 `docs/threejs-gap.md` 批 45 完成记录）。
> 批 44 已交付 TOWERS 退台/退台屋顶/店铺外墙与调查楼体精确几何、地标手工部件（`lmPbr`/Chrysler 王冠/MetLife 标牌/局部坐标 `boxLocal` 盒实例）、全量外区 11.77 万栋楼实例（`boroughs`）与 LiDAR 中央公园真实地形/园路/水体/岸线陆域烘焙层（`bake-b44-city.mjs` 参考运行时场景离线烘焙为 `b44-city.binz` 32.9MB 与 `b44-tex.bin` 16.5MB，`BdfReader` 原地解压读取）；消防梯重做 `FireEscapes.as`（62,744 处放置、560m 流式半径/18m 重建阈值、18 部件桶共享单 DoubleSide G-buffer 材质）与屋顶设备流 `NycRoofEquip.as`（水塔 6,363/空调 11,759/檐口 121,192/施工棚 1,473 六池流式），以及参考 60km 港水共享 LEAN 水波材质（9 级 mip `bWaterWave` 贴图，`harbourY=-2.2`）。在 32 位 LAA 4GB VA 约束下落地「源头跳过被替代旧层 + island 完成后串行加载 B44 + 最后一次性退役/释放 program 槽 + 单次 CSM 失效重建」内存架构，退役键释放后 `NycFacadeMaterials` 17/24 槽；PBR 几何按材质签名 uniform 化（`uSurfC/uSurfM`，mode 4 仅 `p/n/i`），原始浮点从 333.7MB 降到 195.6MB。专属探针 `probes/nyc-b44` D3D12 与 WebGL2 各 **28/28 PASS**，16 机位对参考平均 MAE **35.108→24.597**、SSIM **0.3966→0.5726**（**16/16 机位全部改善**），65s soak 5 满窗 p50 全 17.00ms、零挂死零异常、RSS 峰值 2744MB 后稳态 2581MB，`verify-web` PASS 且本地全量浏览器加载 B44 完成挂载收尾零异常（树木 canopy/外区 `BoroughIslandTrees` 按分工随批 45 完整树木系统接入；详见 `docs/threejs-gap.md` 批 44 完成记录）。

**AIR 臂已退役**：`build-demo.sh` 只在 AOT 侧读 `features`，AIR 构建拿不到原生通道，
`NycM36` 会按设计直接抛错（见下「双后端对拍（历史）」）。旧的 `calls=50 tris=365933`
对拍读数属于 AGAL 时代，不再可复现。

3384 栋真实建筑、212 辆车（200 车 + 12 公交）、480 个行人、1213 棵行道树、约 500 座屋顶水塔 + 全城底商，
加路缘石 / 接触阴影 / 红绿灯 / 消防栓 / 垃圾桶，两级联 PCSS 软阴影 + GTAO/街谷体光/屏幕光 + 湿路 SSR/建筑高度图反射（默认替代平面镜）。
玩家可在 4 种模式间切换（行人 / 出租 / 单车 / 直升机，独立物理，参考 `controllers.js`），相机有 11 个预设
（3 跟随 + 8 场景，参考 `cameras.js`）。
全部材质走原生通道，HUD 的 `calls 0 tris 0`（AGAL 计数）就是「一条都没回退」的读数。
1280×720 下约 60 fps（Windows / D3D12 后端）。右侧是
asaotui 控制面板（就地链接的 `../asaotui`，不是复制进来的副本）。

**Web（`--target wasm`）**：`node tools/build-web.cjs --only nyc-m36` 出 `site/nyc-m36/`，
`node tools/verify-web.cjs --only nyc-m36 --shots` 出截图。这张页一度**整幅 3D 上下颠倒**（Skia 面板是正的），
根因在引擎侧：WebGL2 原生臂没有 AGAL 那条 `gl_Position.y = -gl_Position.y`（本后端所有渲染目标都是顶行在
前），于是作者的 GLSL 按 Metal/D3D12 的方向落在了 GL「底行在前」的一侧。`as3compiler` 阶段四百九十四给
原生顶点源注入同一句取反、`glFrontFace` 归回两臂统一的 `GL_CCW`（`as3compiler/docs/zh-cn/native-shader.md`
§6.21、`three-api-design.md` §43.4 D250/R130）。**应用侧不补翻 v**——同一份源还要在 Metal/D3D12 上正立。

## 数据

`assets/nyc/city.json`（362 KB，随仓库提交的 fixture）由 `../../tools/gen-nyc.cjs` 生成：

| 来源 | 字段 | 数量 |
|---|---|---|
| OSM 建筑轮廓（GeoJSON） | `buildings[{h,y,s:[[outerRing,[holeRings]]]}]` | 3384 栋 / 20,898 个轮廓点 |
| 街区面 | `blocks[ring]` | 354 |
| 东西向街道 | `streets[{n,z,segs:[[x0,x1,dir,width]]}]` | 32 |
| 南北向大道 | `avenues[{name,x,segs:[[z0,z1,width,lanes,dir]]}]` | 15 |
| 公园面 | `parks[{name,ring}]` | 5 |
| 行道树 | `trees[x,z]` | 1213 |
| 地铁口 | `subway[x,z]` | 136 |

窗口 `[-900,900]×[-1500,950]` 米，原点在第五大道与 42 街路口，+x 向东、+z 向南，
世界坐标相对正北旋转了 29.02°。最高 472 m（-711,-1251），帝国大厦 427 m 在 (201,-46)。

`assets/nyc/island.bin`（3.89 MB，第二十八至三十批，`gen-nyc.cjs --full` 写出的 NYI1 大端二进制）是
窗口之外的全岛层：37,352 栋建筑（276,215 环点）、70,680 棵行道树、530 个地铁口、39 个陆地环（Manhattan / upper /
6 岛 / 5 区）、2,691 个街区环、170 个公园环、Central Park outline / lawns / water / 217 条 loop drives & transverses /
15 个 named sites、69 个码头、36 条地标记录与 4 座桥记录（第二十九批追加了 UTF 名称：地标名 / `queensboro` /
`williamsburg` / `manhattan` / `brooklyn`）；由 `CityIsland` 在窗口之下绘制（水面 / 陆地 / 街区 / 公园 / 码头 /
外岛楼 / 树 / 地铁口），并在窗口内叠加 `CityPark` 的 Central Park 细节、`CityLandmarks` 的 11 个手工 Midtown
地标模型与 `CityBridges` 的 4 座东河桥；窗口内其余楼体仍由 `CityBuilder` 负责（12 个地标保留地的调查楼壳已隐藏）。

## 引擎约束怎么绕

| 约束 | 复刻做法 |
|---|---|
| kit 的 `InstancedMesh`（M40）不是静态城的形态 | **静态城仍焊死**：一个世代桶一个 `CityGeo`、按顶点上限分块（一桶多 chunk，全城 47 个静态 mesh）；车 / 行人反过来是**原生实例化**：`DynMesh` 每帧只写每实例 `iXform`（中心 + yaw）/ `iSize` 两行，走 `VS_INSTANCED`（下面「第五批」） |
| 索引缓冲是 16 位（<65535 顶点） | `CityGeo` 默认 `vertexCap = 60000` 顶点处分块，`addChunks` 一桶多 mesh |
| `MeshStandardMaterial` 没有顶点色 | 按「建造年代 × 高度」分 **4 个材质桶**，同桶共用一张立面图 |
| `MeshStandardMaterial` 没有顶点色（续） | 底商条带同理：**一瓦两店**（亮店 / 卷帘门）让 8 m 一瓦的贴图自身就有交替，而不是靠材质数量 | 
| 没有 IBL 烘焙 | **拿天穹贴图当环境探针**：`CityNative.FS` 做等距柱状采样，只取镜面半边（`native-shader.md` §7.12） |
| `metalness` 仍是 0 | 单次无 mip 采样补不回 `albedo * (1-metalness)` 拿走的漫反射（实测整帧 46→31），玻璃靠 `roughness` 拿光泽 |
| 阴影图（AGAL 的 fs4 在 D3D12 上绑不上） | **原生 R32F shadow pass**：`CityShadow` 每帧把遮挡体渲进一张浮点 RT，`CityNative.FS` 按名采样 + 3×3 PCF（`native-shader.md` §7.13）。`sun.castShadow` 保持 false 以关掉 AGAL 那条坏 pass；`G` / 面板开关驱动原生 pass |
| AGAL 的 8 个采样器槽（fs0–fs7） | 原生通道按反射绑定、不受 8 槽限：立面 / 自发光 / 环境探针 / 阴影图 / 反射图各占一个 sampler |
| 环境探针里没有楼（幕墙） | **幕墙反射探针 `CityProbe`**：四张 90° 水平面 256×256（锚点在相机附近，移动 >45 m 或时刻变 >0.5 h 才刷新，**每帧一张面**）；只有玻璃桶（材质名 `"glass"`）按 `reflect(-V, N)` 取，±45° 以上回退天穹 equirect（第十二批、`three-api-design.md` §52.6） |
| 环境探针里没有楼、没有白线 | **真镜面 pass**：`CityReflection` 用一台右手镜像相机把场景渲进半分辨率 RT，`CityNative.FS` 按屏幕 uv 取回（`native-shader.md` §7.14）。路面同时吃探针和平面反射等于把同一份天空算两遍，所以 `uHasReflection != 0` 时探针项关闭；湿斑用 `world.xz` 值噪声、粗糙用沿 `uv.y` 的 4 tap 拉糊。`R` 键开关 |
| 引擎有 compute（M43）但这城不用 | 车 / 人 / 灯是 CPU 每帧写**每实例** `iXform` / `iSize`（`DynMesh` 实例化批），不是 GPU 蒙皮；原生 compute（D3D12 `cs_5_1`）由 `ocean-m34` 的 FFT 用 |
| 车会「浮」（缺接地影） | 车现在自己投影（`DynMesh.castShadow = true`）；车底深色底裙 + 车尾一条自发光灯条（夜里 `0.25 + v*2.35`）仍在 |
| 面积光照代价 | 树冠做成两层交叉 billboard（每树 14 三角形）：单层四片共用一个法线，轮廓没有肩线 |
| TSL 不可用 | 天空/立面/沥青/人行道全部**生成 `BitmapData`**，地面图按 40 m 一瓦 repeat（窗口尺寸 / 40） |

## 画面

| | |
|---|---|
| ![时代广场夜景](shots/times-square-night.jpg) | ![街面白昼](shots/street-day.jpg) |
| 时代广场 · 21:30（`2` + `N`） | 第五大道街面 · 15:30（`1`） |
| ![帝国大厦观景台](shots/esb-deck-day.jpg) | ![中央公园南](shots/central-park-south-day.jpg) |
| 帝国大厦观景台 · 15:30（`3`） | 中央公园南 · 15:30（`6`） |
| ![航拍](shots/aerial-day.jpg) | |
| 航拍（`5`） | |

所有截图都是 AOT 原生构建、D3D12 后端、1280×720 实拍（`temp/shot.sh` 可复现）。

## 控制面板（asaotui）

右侧那条面板是 `asaotui`（**就地链接** `../asaotui`，`class-paths` 里两行、不复制源码），
和 `panel-m24` / `ocean-m34` 同一套接法：`Theme.setTheme(dark)` → `new UiApp(view)` →
`mount(stage)` → `attachRoot()` → `invalidate(Dirty.ALL)` → `reflow()`。

旋钮有：时刻、发光强度、车流密度、行人密度、雾开关、能见度、阴影开关、观景点下拉、Reset。
两条纪律值得记下：

- **面板不直接改场景。** 控件只写 `NycPanelState`（作者单位：小时 / 0..1 / 倍率），
  帧循环里的 `applyPanel()` 是唯一读它并写 `SkyRig` / `City` / 相机的地方。反过来
  `setHour()` 与 `applyPreset()` 会把值**写回模型**——否则按 `[`/`]` 或数字键之后，
  HUD 显示 21:30 而面板滑块还停在 15:30（第一次跑就抓到了这个）。
- **指针要拦在源头。** AIR 里面板的 mousedown 会冒泡到轨道控制器的同一个 stage 监听，
  拖滑块会顺手把城市转掉。`OrbitControls.pointerFilter` 拦 `blocksPointer(x,y)`，
  答案来自**布局**（面板恒在右边缘、满高）而不是找 display object——展开的下拉被提到
  stage 容器上，已经不是面板的子节点。

## 街面细节：底商、车轮、屋顶水塔

三样东西让「楼 + 路 + 车」从模型变成街道，代价都很低：

| 加的东西 | 为什么 | 代价 |
|---|---|---|
| **底商条带**（`CityTextures.storefrontTile`） | 立面 uv 每 4 层一循环，**没有哪段 v 表示「首层」**——把底商烘进立面图会让每一层都长出一个店面。所以每堵墙再挂一条 4.2 m 高、外凸 8 cm 的独立四边形 | 20.9k 四边形 / 41.8k 三角形，2 个 chunk、1 次 draw |
| **一瓦两店**（亮店 + 卷帘门） | 一开始 4 m 一瓦，整条街的底色一模一样 ⇒ 首层读成一条连续发光带。改成 8 m 一瓦、左亮右暗，交替立刻有「有人住」的观感 | 0（只改贴图） |
| **车底暗带**（`Traffic._under`） | 车身盒底边离地 0.25 m，早期阴影图在 D3D12 上坏掉时车看起来在飘，一条 12 三角形的暗盒当「车轮与阴影」。现在原生 shadow pass 已通车影，暗带保留作近景补充 | 2100 × 12 = 25k 三角形，1 次 draw |
| **屋顶水塔**（`CityBuilder.maybeWaterTower`） | 纽约的剪影特征，空中视角全靠它。6 边形：支架棱柱 + 水箱棱柱 + 圆锥盖 | 约 500 座 × 26 三角形，1 次 draw |

水塔的**资格判据刻意很窄**：只给 18–145 m 之间的砖石楼（300 m 幕墙塔顶是机房，不是雪松水箱）、
屋顶包围盒 ≥ 11×11 m（不然水箱会悬在女儿墙外）、并且每 4 栋才给一座（否则一个街区像梳过）。

## 与参考实现的对照（对着 WebGPU 版截图逐项补）

拿 `mrdoob.github.io/slop-newyork` 的实拍（`temp/ref-default.png` / `temp/ref-night.png`）
逐帧比，缺的不是几何量而是**「近距离细节」**：同一批建筑盒，参考图的街面之所以像街道，
靠的是贴图分辨率、植被、路缘与接地阴影这四类小东西。这一轮补了 10 项：

| 补了什么 | 上一版长什么样 | 做法 / 代价 |
|---|---|---|
| **太阳阴影（原生 R32F shadow pass）** | 路面均值 155、参考 55，明暗关系整个反了：建筑背光、太阳直射路面 | `CityShadow` 渲遮挡体进 R32F RT，`CityNative.FS` 采样 + 3×3 PCF。路面 155→88 且有向阳/楼影梯度，航拍塔楼投长影（§7.13） |
| **行道树换成叶片广告牌** | 圆锥体，读成一根绿棒棒糖 | 每树 3 张交叉 alpha-test 四边形（`alphaTest = 0.5`）+ 1 张水平盖；`leafTile` 256×256，从深到浅叠叶团、顶部几片亮叶尖；三张变体按树号取。法线一律 `(0,1,0)`，让树冠像穹顶受光。+4 draw / +46k 三角形 |
| **立面贴图 128×256 → 256×512** | 窗就是一片纯色方块，远看像棋盘格 | 加砖缝抖动、楼板线/腰线、窗洞侧壁、上下双悬窗的中梃与窗台；玻璃里烘进天空渐变 + 气窗；夜间图 34% 暖色亮窗、带百叶。**尺寸翻倍是白给的细节**，mip 链照旧 |
| **人行道 64 → 128 px、两块板不同色** | 一整片均匀灰 | 两块板各自 tint，4 px 颗粒，接缝 + 缝下一道暗线 |
| **路缘石** | 人行道和路面直接接在同一个平面上，没有 15 cm 高差 | `buildCurbs()`：绕每个街区环 `addWall` 出 15 cm 竖面，环的绕向由鞋带面积定；`DoubleSide` + 人行道贴图，色 `0x8e8a80`（第一版直接用人行道贴图原色，路缘白得发亮） |
| **接触阴影** | 楼与地面之间没有过渡，楼像贴在地上的纸 | 每栋楼脚 1.4 m 一圈条带，`contactShadow()` 羽化贴图、`transparent`、`depthWrite = false`。原生 shadow pass（§7.13）通车后它退为楼脚的近景过渡 |
| **街面设施** | 路口空空，只有路灯 | 十字路口对角各一根信号杆（悬臂 + 三灯箱，红/绿镜片走 `City.signals` 自发光 0.35+1.85×），1/3 路口消防栓，1/4 路口垃圾桶 |
| **白天项补光 + 曝光** | 街面下半截发黑，参考图是亮街 | `fill` 日光项 0.40 → 0.46、`ambient` 日光项 0.34 → 0.44、`toneMappingExposure` 1.05 → 1.30。**三者要一起调**：只抬 ambient 会把观景台压平（这一轮试过 0.62，整座城读成一片浅灰） |
| **卷云** | 天空是纯渐变，相机一转就假 | `paintSky` 里三条不可通约正弦叠出的云带，靠近天顶和地平线各淡出（`dayFactor` 曾经未定义，实际靠 `1 - nightFactor`） |
| **夜间地面别再发光** | 沥青自发光 `0x33291d` 把路面刷成橘色 | 沥青 `0x1b2027`、次地面 `0x212429`，`grounds` 自发光统一 ×0.62 |
| **玻璃幕墙提亮** | 幕墙近黑，夜景里是黑洞 | 窗格基色 `0x7695a6`，渐变 `0x63727e → 0xa3c2d6 → 0xd2e6f2`，窗框留白加宽 |

### 原生通道的第二批：连非 PBR 一起（2026-11-14）

`MeshBasicMaterial` 那几类（天穹、LED 广告牌、灯头、地铁口、冠顶）原本留在 AGAL，理由是
「unlit 不需要光照」。真正的理由是**别让两个渲染器同帧交替**：每次切回 AGAL 都会重进
`Context3D_submit`，重绑 AGAL 的 t0..t7 并有触发 lazy compile 的风险。接上之后本 demo 的
`calls=` 归零 —— **`calls 0 tris 0` 就是「一条都没回退」的读数**。

| | 接之前 | 接之后 |
|---|---|---|
| 每帧 AGAL 绘制 | 9 | **0** |
| 材质走原生 | 32 lit | **32 lit + 11 unlit** |
| 帧率（街面 15:30） | 59.7 | **59.7** |
| 帧率（时代广场 21:30） | 58.6 | **62.9** |

一条必须记住的规则：**unlit 通路不做 tone mapping**。天穹渐变、LED 墙、底商 fascia 都是
「已经是显示参考」的 sRGB 像素，再过一遍 ACES 会把蓝天洗白（实测同像素
`(166,195,217) → (199,219,233)`）。unlit 着色器只做「直乘 + 雾混合」后直接输出，也因此**不声明
`uExposure`**（未使用 uniform 会被剪掉，设不存在的名字会抛 `ArgumentError 2008`）。

### 观感缺口：第三批（2026-12-27）

上一批列出的六条里，1–5 是观感，6 是功能。1–5 在这一批补掉——而且**必须先补 493 那个缺陷才量得出**：
D3D12 上 `s3d_create` 让 `nativeNColor` 停在 0，而本 demo 走
`setRenderToBackBuffer` 直画、从不调 `setRenderToTargets`，所以 15:30 的街面在 Windows 上
实际是**只有天空**（日志 20 s 里 47749 条 `the draw is dropped`）。修法见
`docs/zh-cn/native-shader.md` §6.20；修好之后才第一次能对着同一机位做前后 A/B。

| 项 | 做法 | 实测（街面 15:30，`ASC_GPU_DUMP` 回读，`temp/nyc-stats.cjs` 固定矩形） |
|---|---|---|
| **光照平衡** | 沥青底 `0x4a4e52 → 0x6c7074`、湿路 `reflectStrength` `0.45 → 0.60`；人行道底 `0xc4c0b6 → 0x7e7c76`，接缝/高光同比压暗 | 路面 `[1150..1230,1060..1130]` 亮度 **26.2 → 53.3**（参考 ~59）、人行道 `[700..950,1120..1180]` **105.8 → 65.8**（参考 ~21–54，仍偏亮约 1.2×，没再压是因为再暗混凝土就读成沥青）；路面/人行道之比 **0.25 → 0.81**。夜景同一块：路面 29.7 → 42.6、人行道 81.5 → 45.3，整帧均值 49.5 → 48.0 |
| **车还是方的** | 车身批次改成每车 2 槽：车身 + **车顶盖**（比玻璃带窄 0.12 m、短 12%，同材质同 draw）；玻璃 `0x3b5468/0.28 → 0x46627a/0.20` | 侧影变成「车身 → 窗带 → 车顶」三段，不再是两块并排的方盒。四个轮子仍是 `_under` 暗带（R109 不变：16 位索引下每车 24 顶点，四只轮子放不进一个槽） |
| **行人步态** | 每人 3 盒 → 5 盒：加两条手臂（肩高 = 下巴下 0.29 m），反向摆 0.7× 腿的幅度 | `DynMesh(GROUP_SIZE*5)` = 1575 槽 = 37.8 k 顶点，仍在 16 位索引内，draw 数不变 |
| **雨棚** | `CityBuilder.addAwnings`：底商墙段每 ~11 m 一格、每段最多 3 格、每格 45% 概率（确定性 LCG）；每座 3 个四边形 = 斜顶 + **朝下底面** + 前挡帘，出墙 1.25 m、高 3.45 m、降 0.32 m | 新增 `awnings` 桶并进阴影 pass（雨棚的影子落在店面上才读得出「伸出来」）；静态 mesh 39 → 42、原生材质 44 → 46 |
| **车头灯** | `Traffic._head`：车头白灯条 `0xfff0d0`，白天 0.15、夜里 `0.15 + 3.0×`（与尾灯同一条 ramp）；**不加混合、不加贴地 decal**——湿路本来就是平面反射，灯条会自己映在路上 | 夜景车头读白条（采样 `(230,204,150)`）、车尾读橙红（`(255,159,91)`），灯条倒影落在湿路上 |

**仍没做的**：Drive 模式、HUD 迷你地图、音效——这三项是**功能**不是观感，本轮不做。

### 观感缺口：第四批评估（2026-12-27，对照线上 WebGPU 版实拍）

线上参考：`mrdoob.github.io/slop-newyork`（three.js · WebGPU · TSL），本轮实测截于内置浏览器面板
（`temp/ref-webgpu-golden-hour.png`：Golden Hour、5th Ave / E 37th St、第三人称跟车）。
自家现状：同一时刻用 `ASC_GPU_DUMP` 回读整帧（`temp/gap-street.bmp`，5th Ave / ESB 街面，15:30，native 阴影 +
湿路倒影都开）。两边机位/时刻不同，所以下面按**物件类别**逐项比，不按像素均值比。

| # | 项 | 参考实现 | 我们现在 | 优先级 | 做法 / 代价 |
|---|---|---|---|---|---|
| 1 | **车辆外形** | 可读的轿车/出租车：溜背车顶、倾斜前后风挡、保险杠、轮拱与轮毂、牌照/顶灯、灯组 | 车身 + 车顶两个方盒 + 一条红尾灯条（车轮只有 `_under` 暗带） | **P0** | 车身批次加一档：车顶改成「梯形顶」而不是等宽盒（每车 2 槽 → 3 槽：车身 / 梯形座舱 / 车顶盖），风挡用斜面四边面而不是竖直面；`DynMesh` 从 `GROUP*2` 提到 `GROUP*3`（50400 → 75600 顶点，16 位索引仍够）；车轮加 8 边棱柱（每车 2 轮 → 16 三角 × 2）会超 65535 顶点，需分两个 `DynMesh` 或改用 32 位索引后评估 |
| 2 | **路面标线 / 斑马线** | 车道虚线（有磨损）、路口斑马线、路缘深色带、井盖 | 整条街只有一根白线；路口没有斑马线；人行道一侧过亮（近白） | **P0** | 纯贴图 + 一个静态四边形层：`CityTextures.roadTile` 加虚线/磨损，路口加 `crosswalk` 四边形（1 个 draw）；人行道 tint 压到 0.62–0.7，路缘 keep 0.55；井盖 16 边圆片 × ~200（1 chunk） |
| 3 | **立面质感与用色** | 红砖/棕/米黄多色 + 砖缝、窗套/窗台、层间腰线、消防梯、底商招牌与卷帘门纹理 | 立面 256×512 一张通用贴图，整体灰米色；窗是平面方框；底商是一整块蓝板 + 一个米色块 | **P0** | ① `facadeTile` 做 3 套色板（红砖 / 棕砖 / 米石）按楼号选；② 底商贴图按 2 m 一瓦重画：卷帘门条纹、橱窗斜反光、招牌色带；③ 层间腰带用贴图竖纹而不是几何；④ 消防梯极简（每层 1 个 Z 形条 × 2）作为可选第二批 |
| 4 | **光照色温与大气透视** | 低角度暖光 + 冷天光补光；远处楼群被粉紫色雾气推远；天空有云层与地平线暖带 | 15:30 直射白、天空纯蓝渐变、远处只是均匀蓝灰雾 | **P0** | 只需改常量：日光色 `0xfff1d6 → 0xffe2b8`、雾色加一点暖（`0xa9bdd4 → 0xb6b6c8`）、雾密度按太阳高度插值；`paintSky` 的云带在低仰角再开一条（现在只在高仰角可见） |
| 5 | **行道树** | 大冠幅、层叠叶片、有明暗体块 | 3 张交叉叶片卡 + 顶盖，冠幅小、颜色发灰 | **P1** | 每树 3 卡 → 4 卡 + 一张更亮的顶盖；`leafTile` 加一层暗部叶片；树高 1.15× |
| 6 | **街道家具与灯光** | 双悬臂路灯（暖色灯头）、大号信号灯、垃圾桶/消防栓/锥桶/路牌成组出现 | 已有信号杆 + 少量消防栓/垃圾桶，路灯头不发光 | **P1** | 路灯头加自发光（夜间 `0.15+2.5×`），信号灯箱放大 1.3×；路口再加一组路牌 + 锥桶（每样 1 chunk） |
| 7 | **玻璃幕墙反射** | 幕墙映出对面楼体与天空，有清晰竖向渐变 | 幕墙只有天空渐变（贴图烘死） | **P2** | 走 envMap（已有 `CityEnvMap`）把幕墙材质改为带 env 反射的 lit 着色器；或贴图里烘一条楼影渐变 |
| 8 | **车底/楼脚暗部** | 车下有实阴影与接触暗部，楼脚有 AO 渐变 | 车影已有（原生 shadow pass），楼脚 `contactShadow` 条带在近景偏淡 | **P2** | 已有 shadow pass 加 `pcf` 半径；楼脚条带 alpha ×1.3 |
| 9 | **功能项（非观感）** | 第三人称跟车 / 第一人称步行、迷你地图、速度表、时段按钮、音效 | `F` 步行模式已有；无跟车、地图、速度表、音效 | — | 第三批已定「本轮不做」；建议单独排一个功能阶段 |

**建议的落地顺序（每步单独可验收，A/B 都走 `ASC_GPU_DUMP` 回读同一机位）**

1. **P0-A 路面色**：标线 / 斑马线贴图 + 人行道压暗（只改贴图和材质常量，不动几何）。
2. **P0-B 车形**：梯形座舱 + 斜面风挡（改 `Traffic` 的 `DynMesh` 槽数与 `DynMesh.commit` 顶点表）。
3. **P0-C 立面**：3 套砖色板 + 底商重画（只改 `CityTextures` 与 `CityBuilder` 选色）。
4. **P0-D 光色**：日光色 / 雾色 / 云带常量（改 `CityNative` 与 `paintSky`）。
5. **P1**：树、街道家具灯、路牌；**P2**：幕墙 env 反射、暗部强化。

**性能提示（与本轮引擎改动的关系）**：P0-A/P0-C/P0-D 都是贴图与常量，零新增 draw；P0-B 把车身 `DynMesh`
顶点数从 50400×2 提到 75600 左右，**会线性放大** 现在已经是大头的「动态几何每帧重上传」
（`VertexBuffer3D_uploadFromVector` 2.9–3.1 ms / 帧，`PROBE7v`）——所以 P0-B 之前先把这条解决
（见 `TODO.md` 阶段四百九十六的遗留项），否则帧率会再掉 1–2 ms。

### 观感缺口：第五批落地 P0-A/C/D + 动态几何改实例化（2026-12-27）

第四批评估的 P0 里先落了**不新增 draw** 的三项（A / C / D），同时把「动态几何每帧整体重上传」这条遗留项从根上
解决（引擎侧 E6 实例化 + D3D12 阶段编译内容缓存，见 `as3compiler/docs/zh-cn/native-shader.md` §6.24 与
`three-api-design.md` §44）。同机位 A/B：`ASC_GPU_DUMP` 回读 `temp/gap-street.bmp`（修前）→ `temp/gap-street2.bmp`
（P0 之后）→ `temp/inst-street.bmp`（实例化之后）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **P0-C 立面色板** | `CityTextures.facadeTile(kind, night, tone)` 三套砖色（红砖 `0xa9624f` / 米石 `0xbfb29c` / 棕砖 `0x9d8b76`）；非玻璃的白天分支画砖缝：每 8 px 一道灰浆线、16 px 一砖块带逐块色差、奇数行错半块 + 1 px 竖缝；层间腰线改用 `wall` 的 1.10× / 0.74×。`CityBuilder.BUCKET_COLORS` 前三个改为近白（`0xf2e8e2` / `0xf2efe6` / `0xe9e4dc`）——**色相交给贴图**，玻璃桶不变。夜景（`night = true`）路径完全不变，`setNight` 的发光只吃夜色贴图 | 街面回读：近处米石大楼出现石缝；中远景 3 栋红砖楼 + 1 栋棕砖楼可辨（以前全城一个灰米色） |
| **P0-C 底商** | `storefrontTile` 白天「营业」那一跨从三块蓝矩形重画成房间：窗框暗边、室内、后墙、3 层货架（每层 5 件商品）、右侧门、玻璃斜反光条纹 | 回读可见货架与门 |
| **P0-A 人行道 / 路缘** | 人行道材质色 `0xffffff → 0xd6d3cc`（0.84×）；路缘 `0x8e8a80 → 0x6e6a62` | 同机位采样（12×12 均值）：人行道 (58,70,82) → (49,59,68)；沥青、天空像素不变。路面标线 / 斑马线原已存在（`buildStreetPaint`），本轮未动 |
| **P0-D 光色 / 云** | `SkyRig`：白天日光 `0xfff6e8 → 0xffefd2`（略暖）；卷云淡出从 `t < 0.50 / (0.50−t)/0.14` 改为 `t < 0.52 / (0.52−t)/0.07`、峰值 0.55 → 0.62——街面机位（t ≈ 0.44–0.49）原来看不到云带。雾色未改（仍随 `skyHorizonHex`） | 街面这条缝里天空只露 ~35 px 宽，仍是渐变；要复查云带用航拍机位 |
| **动态几何 → 实例化** | `DynMesh` 改成实例化盒批：几何是一个 24 顶点单位盒，每帧只上传每实例 `iXform=(cx,cy,cz,yaw)` / `iSize=(sx,sy,sz,0)` 两行（`BufferAttribute.divisor = 1`）；新顶点阶段 `CityNative.VS_INSTANCED`，片元阶段不变；`Traffic.as` / `Crowd.as` 一行未改 | `ASC_FRAME_STATS` 多窗口：p50 17 / **p95 17–18**（修前 32）/ p99 20–25（修前 36）ms；over17ms **24–25 / 512**（修前 74–94）；GC 对象 30 s 内 1.24 M → 1.63 M（修前 1.96 M → 2.93 M）；启动到 frame 12 3.97 → 1.69 s |

**P0-B（车形）现在可以做**：实例化之后车辆批次的顶点数**恒定**（一个单位盒 × 实例数），加座舱 / 风挡 / 车轮不
增加每帧上传量；可以给 `DynMesh` 加第二种单位几何（按 `iSize.w` 或另一个每实例打包字段选形状），或在 `VS_INSTANCED`
里按 `iSize.w` 做形状分支 —— 留到下一批。

**仍开着的性能项**：GC 切片单帧 21–42 ms（over17ms 的主要来源）、`CityShadow._drawCasters` 1.0–5.5 ms 随围栏时机波动。

### 观感缺口：第六批落地 P0-B + P0 余项 + P1 + P2（2026-12-27）

第五批之后按顺序把第四批评估表里剩下的 **P0-B（车形）**、P0 余项（雾 / 路面磨损）、**P1（树 / 灯 / 信号 /
路牌锥桶）**、**P2（幕墙反射 / 楼脚暗部）** 全部落地。同机位 `ASC_GPU_DUMP` 回读：
`temp/inst-street.bmp`（第五批）→ `temp/p0b-street.bmp`（车形）→ `temp/p0-remain-street.bmp`（雾 + 路面）
→ `temp/p1-street.bmp`（树 / 家具）→ `temp/p2-street.bmp`（幕墙 + 暗部）；航拍 `temp/nyc-p0aerial.bmp`；
夜景 `temp/nyc-p2night.bmp`（`N` 键 21:30）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **P0-B 车形** | `DynMesh` 增加**单位几何**参数（`SHAPE_BOX` / `SHAPE_TAPER` / `SHAPE_CYL_X`）：`SHAPE_TAPER` 是顶面 x 0.78×、z 0.62× 的梯形棱柱（斜面 = 前后风挡），`SHAPE_CYL_X` 是 18 顶点 / 32 三角的**共享顶点** 8 边棱柱（先写到 80 顶点/实例，4200 实例 × 2 pass = 33.6 万顶点调用，改共享后 7.6 万）。`Traffic` 每车改为：车身盒 → 梯形座舱（玻璃，后移 0.30 m）→ 与座舱顶同宽的顶盖 → 两根车轴各一个轮（直径 0.66 m，宽 `CAR_W+12 mm` 冒出侧板）→ 黄色出租车额外的顶灯（`_signs`，夜里随 `setNight` 自发光） | 街面回读：近车可读出溜背座舱、斜面风挡、两个黑色圆轮盘、顶盖；出租车有浅色顶灯。`DynMesh.as` 的 API（reset/box/boxAt/commit）与槽位约定不变，`Crowd` 未改 |
| **P0-D 余项 雾** | `SkyRig`：雾色 = 地平线色混入尘霿 `0xcbb4c2`（`(0.22 + 0.26·golden)·(1−night)`）；新增 `_fogSun = 1 − 0.25·golden`，`setFocus` 的 near/far 都乘它（低太阳时雾提前 25% 合拢） | 航拍回读远景楼群被雾推远；夜景雾色不变（`night` 系数为 0） |
| **P0-A 余项 路面** | `CityTextures.asphalt()`：这块贴图是 128 px 铺 40 m（地面 repeat 400 / 16 km），所以加的是 2–10 m 级特征——两条轮迹带（+6% 抛光沥青、噪声更小）、两块深浅不同的修补块（带接缝）、三处油渍（暗芯 + 湿边）、两条 1 px 台阶状裂缝 | 街面回读路面不再是一整片均匀噪声；倒影采样同一表面，刻意压得很轻 |
| **P1 行道树** | `CityBuilder.buildTrees`：`size × 1.15`（树高 7→8 m 级）；每层 **4 张**交叉卡（90° 间隔，上层错 45°）→ 每树 18 三角；`leafTile` 最前加一层更暗的 `0x1f2e18` 内部叶 + 顶部 1/4 再加 18 个亮叶团 `0x86a562`（顶盖与卡片上缘采样这一带） | 街面回读近树冠幅明显变大、明暗分面可辨 |
| **P1 路灯** | 灯头从 `MeshBasicMaterial` 换成 `MeshStandardMaterial`（`emissive 0xffc074`），`City.setNight` 改为驱动 `emissiveIntensity = 0.15 + 2.5·night` | 白天灯头是可见的暖色灯罩（不再是黑片），夜景回读灯头亮起 |
| **P1 街道家具** | 信号灯箱 `0.40×1.15×0.34 → 0.52×1.50×0.44`、灯珠 `0.20 → 0.26`（1.3×）；`count%5==1` 的角加路名牌（2.9 m 杆 + 0.95×0.58 绿牌），`count%7==2` 的角加 3 个橙色锥桶（两层棱柱） | 静态网格 42 → **45**（signs / cones / …），每步只多 2 个 draw |
| **P2 幕墙** | 玻璃桶 roughness `0.30 → 0.24`（`envIntensity` 0.52 → 0.60，天空探针在掠射角更亮）；`facadeTile(GLASS)` 约 1/3 的窗格改为「对楼倒影」变体：上 30% 仍是天空亮带，下 70% 是一条从窗台往上爬的深色楼影（`0x44586a`） | 街面回读右侧玻璃塔出现竖向的明暗窗格变化，不再是整面同一个渐变 |
| **P2 楼脚暗部** | `contactShadow()` 条带 alpha `0.55 → 0.72`（README 的 1.3×） | 近景楼脚与地面的接缝更实 |

**未做（可选）**：第四批表里 P0-C 的「消防梯极简几何」仍是可选项，没做；P0-D 的日光色保持第五批的 `0xffefd2`（没再往 `0xffe2b8` 推，避免街谷墙面过黄）。

**性能**：`ASC_FRAME_STATS` 多窗口 p50 17 / p95 18–20 / p99 21–27 ms，over17ms 43–85 / 512（GC 切片单帧 `gcmax` 18–55 ms 是主要来源，窗口间波动大）。原生材质 46 → 50、静态网格 42 → 45；**对象数增长变快**：25 s 处 2.04 M（第五批同点是 1.63 M），待下一轮性能阶段根因（GC 切片 / 每帧分配）。

### 观感缺口：第七批落地 P0-C 消防梯余项 + 功能项（2026-12-27）

第四批评估表里剩下的两类「没做」一次收掉：**P0-C 的可选余项（消防梯极简几何）**，以及 **第 9 行的功能项**
（第三人称跟车 / 迷你地图 / 速度表 / 时段按钮；音效仍不做）。同机位 `ASC_GPU_DUMP` 回读：
`temp/nyc-b7-esc.bmp`（第五大道）、`temp/nyc-b7-ts.bmp`（时代广场）、`temp/nyc-b7-cps.bmp`（中央公园南）、
`temp/nyc-b7-chase.bmp`（跟车中）、`temp/nyc-b7-mcc.bmp`（`M` 关地图 + 跟车释放后复位）、
`temp/b7-cps-esc.png`（贴墙正视验证机位，临时改的 preset 6，已还原）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **P0-C 余项 消防梯** | `CityBuilder.maybeFireEscape`：战前砌体楼（`MASONRY_WARM` / `MASONRY_PALE`，10–60 m）的**临街墙**上叠铁艺挑台。每层 = 台板（顶面 + 底面）+ 两道外沿栏杆条 + 一道与下一层相连的斜梯四边面（逐层换端，Z 形）；一栋楼只建一段，挑台宽 2.4 m、挑出 1.02 m，位置按建筑下标的 hash 偏移，**1/4 入选**。墙面选择不是「最长边」而是「**外侧 5 m 是空地的边**」（`CityData.blocked`）：实测第一版取最长边时几乎全落在宗地侧墙，用洋红材质探针在第五大道 / Bryant Park 机位数到 0 个像素；改成临街判据后 2,055 栋合格楼里 1,808 栋有临街墙 | 446 垛 / 2,536 层 / 25,360 三角 / 50,720 顶点，正好塞进**一个** 58,000 顶点 chunk：静态网格 45 → **46**，阴影投射体 19 → 20；新增材质 1（`0x3a3f46` 铁灰、roughness 0.86） |
| **跟车（`C`）** | `Traffic` 新增只读接口 `carCount / visibleCount / carX / carZ / carDir / carSpeed / nearestCar`；`NycM36` 的 `beginChase / endChase / cancelChase / chaseCamera`：找离轨道目标最近的**已绘制**车辆，相机钉在车后 7.4 m、高 3.15 m，看向车头前 6.5 m；帧率无关指数平滑（`1 − e^{−9 dt}`），位移超过 30 m（车道首尾回绕 / 刚进入）直接吸附；期间 `OrbitControls.enabled = false`，退出恢复进入时的机位；选观景点、按 `F` 都会先退出 | 回读：车尾居中、尾灯可见，HUD 多一行 `chase car #737  33 km/h  (C releases)`；按两次 `C` 后日志出现 `chase released` 且相机回到进入前的机位（`temp/nyc-b7-mcc.bmp`） |
| **迷你地图（`M`）** | `buildMinimap`：172 px 的 fixture 平面图（公园包围盒 → 街区 → 大道条 → 3384 个建筑包围盒 → 边框）一次性画进 `BitmapData`，每帧只移动 7×7 的橙色标记 `Bitmap`；左下角，随 `stage.stageHeight` 重定位；`M` 开关，`H` 仍只管 HUD | 回读：曼哈顿网格可辨、标记落在相机所在街区；`M` 后图像中无地图（`temp/nyc-b7-mcc.bmp`）。**踩坑**：透明 `BitmapData` 上 `fillRect` 会按颜色的 alpha 字节写像素（adl 51.4.1 实测：`0xffb347` 写入 `0x00FFB347`，像素不可见）——改用 `0xffffb347`。这是对的语义，不是缺陷（`temp/refbitmap/probe.cjs`） |
| **时段按钮** | 面板 CLOCK 组在时间滑杆下加一行 4 个按钮 `06:00 / 12:00 / 17:30 / 21:30`，只写模型（`s.hour = …`）+ invalidate，场景与滑杆仍由 `applyPanel → setHour` 同步 | 回读：四个按钮放进 240 px 面板内宽不换行；注入一次鼠标点击（`temp/nyc-click.cjs`，点中 `17:30`）日志出现 `NycM36 time 17.5h  sun 15.3deg` |
| **HUD** | 行数从 6 涨到 7（键位提示拆两行 + 跟车速度行），`_hud.height` 96 → 114；键位提示加 `C chase  M map` | 回读无截断 |
| **编译器回灌** | `DynMesh` 构造器 `shape:int = 0` 还原成 `= SHAPE_BOX`：as3compiler 阶段 498 起默认参数值按**声明作用域**求值，类常量可见 | 构建通过，行为不变 |

**未做（仍不做）**：音效、`P0-D` 的日光色（保持 `0xffefd2`）、`Drive` 式的车外视角（跟车是第三人称跟随，不驾驶）。

**性能**：`ASC_FRAME_STATS` 30 s 单窗口 `p50 17 / p95 21–22 / p99 23–30 ms`，over17ms 65–111 / 512，
`gcmax` 25–46 ms（GC 切片仍是主要来源，与上一批同）；对象数 30 s 处 2.52 M（上一批 25 s 2.04 M 的
增长回归**未修**，仍待专项）。静态网格 45 → 46、原生材质 50 → 51。

### 性能：第八批 GC / 对象增长专项（2026-12-28）

第七批收尾时留下的头号性能项：30 s 内 GC 对象 1.60 M → 2.52 M、GC 切片单帧 34–51 ms（over17ms 的主要来源）。
`ASC_GC_STATS` 只报 ≥64 KB 的块，这里的增长全是海量小对象，于是临时加两个探针（`temp/gctype-dump.cjs` 打
`GCTYPES`/`GCALLOC`，`temp/gctype-attr.cjs` 在 `gc_alloc` 记返回地址直方图 + lldmap 符号化；探针 exe 只在
`temp/probe-nyc-m36/`，仓里的 C 与二进制都未打补丁）归因，三处根因全在引擎侧修掉，**demo 的绘制逻辑一行未改**：

| 根因 | 修在哪 | 结果 |
|---|---|---|
| 每 draw 的 uniform/sampler 路径反复分配：`_toNumbers`（`new Vector.<Number>()` + push）、`_uploadPlanned`（每个 int uniform 一个 `new Vector.<int>(1)`）、`_applySamplerStates`（`as_str_from_int(key)` 作 Object 键 + `split("/")`）、`_uploadAuthorUniforms`（`Vector.<int>(plan["kinds"])` 复制） | 编译器（as3compiler 阶段 500 / D268）：`Vector.<T>(v)` 同元素类型是**恒等**，`as_vector_<T>_coerce_any` 加快路径；seam（D269）：sampler 表改 `Array`、`_modeCache` + `parseSamplerMode`、共享 `_iv1`、`kinds` 改 `Array`、1–4 分量 Array uniform 走 `_fnU1f.._fnU4f` | 对象 776 152 → 830 784（+27 k/窗口）、gcmax 6/0/1 ms |
| `Object3D.lookAt` / `Matrix4.lookAt` 每帧 `new Matrix4()`、`Euler.setFromQuaternion` 的 `new Matrix4()`（quaternion `onChange` 每帧 3 次）、`AGALRenderer._collectLights` 每帧两个 `new Vector.<DirectionalLight>` | kit（D270）：`Object3D.lookAt` / `Matrix4.lookAt` 静态 scratch、`Euler._sqMatrix`；seam（D271）：`_lightCasters/_lightPlain` 复用 | 对象 750 094 → 751 298 → 752 502（**+1 204/窗口** = HUD 文本 1 161 string + 43 instance） |
| GC 切片 | 分配源没了，切片自然消失 | **gcmax 0.00 ms**（首窗 6 是启动）、gcshare 0.0–0.1 %、heaptotal 255 MB、segs 1 189 恒定、rss 491–503 MB、p50 17 / p95 21–22 / p99 23 ms |

**剩余**：over17ms 仍在 100–135 / 512，但不是 GC —— 是应用自身 CPU 帧（阴影 3.9 + 倒影 4.7 + 交通 2.5 + 人群 1.5 ms）。
HUD 文本（每 12 帧刷新一次，约 2.3 obj/帧）按设计留着：29 MB 阈值下约 40 分钟才触发一次 GC。实测数据见
`temp/nyc-gc-fix3.log`（32 s `ASC_FRAME_STATS`）与 `temp/nyc-gcalloc-fix4.log`（`GCTYPES`/`GCALLOC` 计数），
设计侧记录在 `three-api-design.md` §51（D268–D271、R139）。

### 第九批：音效 + 色调映射统一（2026-12-28）

第八批收尾后的待办队列前两项：一直标「不做」的**音效**，以及把原生片元手抄的 ACES 换回 kit 共用算子并做成可选。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **音效（`S`）** | 新文件 `src/city/CitySound.as`：**纯代码合成** 4.0 s 立体声 22050 Hz float32 循环（棕噪声车流 + 0.25 Hz LFO 嘶声 + 每循环 4 次过车声像 + 52/78 Hz 嗡声，0.2 s 重叠交叉淡入接缝），`Sound.loadPCMFromByteArray` 载入后 `play(0, LOOPS, ...)`；默认 **off**，面板 AUDIO 组 `Ambience (S)` + 音量滑杆，`S` 键同写模型；无声卡时 `play()` 返 null ⇒ 模型写回 false + 日志 `ambience off -- no audio device`。`--air-app` 见 `flash.media` 自动接 `vendor/audio_glue.c` + `ASC_HAVE_AUDIO=1` | 日志 `NycM36 ambience on (55%)`，`SoundChannel.position` 0→~3 900 ms 循环、左右峰值 0.09–0.31（临时探针读数，已撤）；**踩坑**：`loadPCMFromByteArray` 读 ByteArray 的**当前** position，不先 `position = 0` 就静音（R140） |
| **色调映射统一** | `CityNative.FS` 删掉手抄的 `ACES_IN/ACES_OUT/acesFilmic` 与 `uExposure`，改用 kit `ToneMappingChunks.PARS`（r187 算子族，AGAL 侧 M41 同一组）；算子由 `uToneMode` uniform 分支选择（不重编 51 个 program），曝光直接传 `toneMappingExposure`；面板 ATMOSPHERE 组新增算子 select（ACES / AgX / Neutral / Reinhard / Cineon / Linear），`T` 键循环，HUD 加 `tone ACES` | ACES 默认画面与改前 3D 区 **97.45 % 像素只差 1 码值**（其余差异在面板列段，R141）；切换算子日志 `tone mapping ACES (4)` → `AgX (6)` → `Neutral (7)` → `Reinhard (2)`，第 500 帧 dump 均值 rgb ACES (53.1,64.7,76.1) / AgX (67.2,79.0,89.1) / Neutral (40.1,55.4,67.6)；截图 `temp/nyc-tone-v2-a.png`（ACES）、`temp/nyc-tone-v2-b.png`（Reinhard） |

### 第十批：原生阴影强度接 M42 `shadow.intensity`（2026-12-28）

M42 给 AGAL 侧加的 `DirectionalLightShadow.intensity` 原生通道还没接，面板也一直没有强度旋钮。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **阴影强度** | `CityNative.FS` 加 `uShadowIntensity`，`shadowTerm` 返回 `mix(1.0, sum/9.0, uShadowIntensity)`；真值仍是 `sun.shadow.intensity`（`updateFrame` 照 `bias`/`normalBias` 读），面板 ATMOSPHERE 组 `Sun shadows` 下加 `Shadow strength N%` 滑杆（只写模型，`applyPanel` 唯一写灯 + 日志 `shadow intensity 40%`），HUD 改 `shadows on (native N%)`；顺带修 `NycPanelState` 第九批注释错位 | 真输入点击滑杆 40%：日志 `NycM36 shadow intensity 40%`、HUD `shadows on (native 40%)`、左楼阴影面明显变亮（`temp/nyc-pc2-c-b.png`；默认 100% 见 `nyc-pc2-a-a.png`） |

**探针口径**：`PostMessage` 鼠标注入对面板无效，必须真输入（`SetCursorPos` + `mouse_event`，`temp/realclick.ps1`），坐标是客户区物理像素（R142）。

### 第十一批：井盖（第四批评估 #2 的余项，2026-12-28）

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **井盖** | `CityGeo.addDisc(x, z, radius, y, sides)`：贴地 n 边形圆盘（中心 + 边上两点一三角，法线 +y，从 +y 看逆时针）；`CityBuilder.buildManholes` 沿每条 avenue / street segment 走 LCG（`0x1d872b41`），横向偏移在车道内（半宽 − 1.1 m），纵向 36–50 m / 90–150 m，跳过路口斑马线与交叉大道（`nearCrossStreet` / `nearAvenueLine`）；半径 0.40 m、16 边、y = 0.03；铸铁 `0x30343a` roughness 0.74 metalness 0.25 | 691 + 425 = **1,116 个 / 53,568 顶点 = 1 个静态网格**（46 → 47），材质 51 → 52；洋红探针确认落在路面（预设 4，`temp/nyc-mhp4.png`），还原后街面近景可见深色圆盘（`temp/nyc-mh4-crop.png`）；60 fps 不变 |

### 第十二批：幕墙真反射（第四批评估 #7，2026-12-28）

第四批差距表第 7 项：参考图里玻璃幕墙映出对面的楼和天空、带竖向渐变，我们只有烘焙的天空渐变（环境探针里没有楼）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **幕墙反射探针 `CityProbe`** | 新文件 `src/city/CityProbe.as`：相机附近（y = 8 m）一台 90° 方形相机朝 +X/−X/+Z/−Z 各渲进 256×256 RGBA8 RT；`CityBuilder` 给幕墙桶命名 `"glass"`，`CityNativeSet` 只给该材质开 `uHasProbe`；`CityNative.FS` 新增 `probeColor(R)`（按象限选面 + 透视除法取 uv，仰角 25°–41° 渐变回天穹 equirect），显示空间 Fresnel（f0 0.06）混入，metalness 仍为 0；锚点移动 > 45 m 或时刻变化 > 0.5 h 才刷新，**每帧一张面**、4 帧一轮，静态镜头零开销 | 预设 2 上半画面 **50 % 像素差 > 2 码值**（均值 7.2，256 与 128 px 面只差 0.2）：左侧玻璃塔映出对面楼面与黄/绿广告牌（`temp/po2-mid.png` 对 `temp/np2-mid.png`、`temp/pq2-mid.png`）；预设 1 / 5 的玻璃楼同样有变化；静态 512 帧窗口 `over17ms 86–89`、`gcmax 0.00`、对象数恒定（`temp/nyc-probe-stats.log`） |

**坑（R143）**：四个面在**同一帧**渲完会撞上 D3D12 一帧 512 次常量上传的上限（`stage3d_d3d: constant regions exhausted (512 uploads in one frame)`，后面的 draw 可能读旧常量）⇒ 改成每帧一张面；另外时刻变化要加 0.5 h 滞回，不然拖滑块时每帧都重置刷新。A/B 对照用 `temp/toggle-probe.cjs` 临时把 `CityProbe.ok` 置 false 重新构建。

### 第十三批：驾驶模式（`V`）+ 独立速度表（第四批 #9 余项，2026-12-28）

第四批评估第 9 行的余项：第七批已有跟车 / 迷你地图 / 时段按钮，缺的是**能开**和**独立速度表**。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **驾驶（`V`）** | `Traffic.beginDrive / endDrive / drivenCar / driveSpeed` + `driveThrottle / driveSteer`：车速与位移在 `Traffic.update` 里积分；沿所在 avenue 车道 z 前进（段端回绕同 AI 车），x 为车行道内（半宽 − 1 m）横向偏移——**不做自由 2D 转向**（fixture 没有路面碰撞，自由转向会穿楼）；顶速 24 m/s、倒车 −6 m/s、油门 4.6 / 刹车 9.5 / 滑行 2.0 m/s²、横向 3.4 m/s（低速线性缩到 0）；`carX/carZ/carSpeed` 对驾驶中的车返回驾驶状态；密度滑杆裁尾时仍绘制玩家车；`endDrive` 把 z 写回 `_vehPos`、下一帧 AI 从车道 x 续上。`NycM36`：`V` 进入/退出（未跟车则先 `beginChase()`），`C`/`F`/选观景点/Reset 先退出；`updateFrame` 在 `_traffic.update` 前把按住的 W/S、A/D（或方向键）写进 throttle/steer；HUD 跟车行变为 `drive car #735  W/S throttle  A/D steer  (V releases)` | `temp/nyc-drive-verify.cjs`（`V` → 按住 `W` 4 s + `D` 1.4 s → 第 860 帧 dump → 松开 → `V`）：日志 `chase car #735` → `drive mode on (car #735, ...)` → `chase released` → `drive mode off`；`temp/nyc-drive-d2.png` 黄色出租车在镜头前、已向右变道（`temp/nyc-drive-d1.png` 为对照） |
| **独立速度表** | 单独 `TextField`（`_speedo`，Consolas 22 px 琥珀 `0xf0b402` 深底），3D 视图底部中央（`x = stageWidth·0.30, y = stageHeight − 56`），仅驾驶时显示，文本 `" 86 km/h   D"`（挡位 R/N/D），只在整数 km/h 变化时重赋文本 | `temp/nyc-drive-d2.png` 底部 `86 km/h  D`；HUD 宽度 648 → **760**（加 `V drive` 后 648 截断在 `Q/E down-u`，见 `temp/d1.png`） |

### 第十四批：观感细节第二批（车道线 / 灯笼球 + 夜灯池 / 轮毂 / 屋顶贴图，2026-12-28）

第四批差距表清零后，再对实拍找一轮街面与大景缺口。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **车道网格标线 + 双黄线** | `buildStreetPaint` 不再在 `ax` 画一条虚线，而是按 `Traffic` 用的车道网格落线（车道 k 在 `ax + ((k+0.5)/lanes − 0.5)·w·0.78`，分界在 k 与 k+1 之间）；`dir == 0` 的两向大道把中间分界换成双黄实线（`ax ± 0.20`，0.14 宽，3.3 m 段，单独 `paint-yellow` 网格 0xc9a42e）；标线遇路口断开（`nearCrossStreet(…, 11)`）。原来 3 车道大道的虚线正好画在中间车道正中 | 38 条分界线、6,267 段虚线、484 个黄段（paint、yellow 各 1 chunk，+1 draw）；预设 4 白天近景两条平行白虚线（`temp/w4b.png`） |
| **灯笼球灯头 + 灯臂方向** | `addLamp` 的平板灯头改成 8 边棱柱 + 锥帽的灯笼球（半径 0.24 m，56 顶点/灯），`lampHead` 改淡色（0xf1e6cf / 0xffd9a0，白天 0.35 → 夜 2.85）；**顺带修 bug**：`armYaw` 原来恒为 π/2，灯臂顺路缘伸、没到路上方，现在 `side > 0 ? π : 0`、臂长 1.1 → 3.2 m | 352 盏灯；预设 1 夜景（`temp/w1n.png`、`temp/w1n-globe.png`）灯杆上是发光白球、沿大道排成亮串 |
| **夜间地面光斑** | 每盏灯一个 20 边圆盘（半径 7.5 m，y = 人行道 + 2 cm）合并成一个网格 + 一个 `MeshBasicMaterial`（`City.lampPool`，transparent + Additive + depthWrite off + fog off，0xffbe6e，map = `CityTextures.lampPool()` 的径向亮度坡），`City.setNight` 令 `opacity = night × 0.5` | 预设 1 夜路近景见橙黄钠灯池（`temp/w1n-pool.png`）；白天 opacity 0 不亮、+1 draw。**坑（R144）**：alpha 通道做遮罩在本 unlit 路径取样为 0（`map=null` 洋红整盘可见、换 alpha 遮罩消失），改成不透明灰度 RGB 坡 + alpha 0xFF |
| **出租车漆色 + 轮毂** | `PALETTE[0]` 0xf0b402 → 0xf6c018、roughness 0.35 → 0.32；新增 `_hubs` 每车两轴各一个 8 边轮毂盘（直径 0.34、宽 CAR_W + 0.03，0xb9bfc6） | 4,200 实例 +1 draw；`temp/w4b.png` 车侧见浅灰轮毂（`temp/w4.png` 为改前黑轮胎） |
| **屋顶贴图** | `CityTextures.roof()` 256² / 24 m 周期（卷材条带、搭接缝、潮湿修补块、排水口），`addRoofCap` 加 `uvScale` 参数，`CityBuilder` 传 `ROOF_UV = 1/24`，`roofMaterial` 0x6f6e66 → 0xffffff 挂图 | `temp/w3.png` 观景台屋顶不再是单一灰色 |

静态网格 47 → 49（`paint-yellow`、`lamp-pool`），动态 draw 9 → 10（`car-hubs`），日志 `39 materials mirrored` /
`55 materials native`；30 s `ASC_FRAME_STATS`（`temp/nyc-b14-stats.log`）p50 17 / p99 25 ms、over17ms 15–31 / 512、
gcmax 0.00、对象数恒定。设计记录在 `three-api-design.md` §52.8（D279–D282、R144）。

### 第十五批：驾驶模式自由漫游（可转向 / 进横街 / 路网碰撞 / 车流实体，2026-12-28）

第十三批的 `V` 驾驶只能沿进入时那条车道的一维直线走（固定在 `_laneX`，`driveSteer` 只是路缘内 ±1 m 的
横向滑动），不能转向也拐不进横街。这一批补成真正的自由驾驶。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **可行驶路网集合** | `Traffic.buildRoadRects()`：把 `city.json` 每条 avenue seg（沿 z）与 street seg（沿 x）按 `DRIVE_MARGIN = 1.05 m` 收缩后收进 `_roadX0.._roadZ1`，`onRoad(x, z)` = 落在任一矩形内。路口两条走廊重叠 ⇒ 并集可行驶、能转角 | 共 **59 条**（大道 18 + 横街 41），半宽 < 1.2 m 的窄段跳过 |
| **heading 自行车模型** | 新增 `_driveHeading`（前进向量 `(sin, cos)`，同 `VS_INSTANCED` 的 yaw 约定）与 `_driveSteer`（缓动 3.2/s）；`yawRate = v / 2.6 · tan(steer·0.55)`，再按 `DRIVE_LAT_MAX = 9.5 m/s²` 截断（`yawRate ≤ a/v`）。满舵最小半径 4.24 m；24 m/s 满舵约 60 m 半径缓转。倒车偏航随 `v` 反向 | 直线 3.4 s：`x=-2 z=715 → z=801 heading 0 deg, 82 km/h`（进入时有 ~12 m/s 初速） |
| **路缘碰撞** | 候选点 `(nx,nz)` 不成立时依次试 `(nx,z)`、`(x,nz)` 单轴滑动分支（贴路缘滑、车速 `1 − 1.5·dt` 衰减），都不成立 → `_driveV = 0` | 右转进 725.2 横街：`off at x=54 z=722 heading 101 deg, 12 km/h`，`temp/roam-t3.png` 车在东向横街上、速度表 29 km/h；转弯中 `temp/roam-t2.png`（车体随 heading 旋转、相机已绕到车后 38 km/h）；左转进 803.1 横街：`x=-24 z=807 heading -79 deg, 16 km/h` |
| **按朝向绘制** | `Traffic.update()` 的 AI 与驾驶共用部件摆放：`heading` = 车道方向（0/π，等价原 `±z`）或 `_driveHeading`；车体/车顶/座舱/底盘/尾灯/头灯/两轴/轮毂/顶灯全沿 `(hfx, hfz) = (sin, cos)` 换算，`yaw` 写 heading（`DynMesh.boxAt` 本就收 yaw） | 见 `temp/roam-t2.png`（转弯中车头偏右） |
| **跟随相机读 heading** | `carHeading(i)`（驾驶 → `_driveHeading`，AI → 车道方向），`chaseCamera` 改用它算 `p = car − f·7.4`、`t = car + f·6.5` | AI 车与原偏移逐字等价；转弯时相机自动绕到车后 |
| **退出归位最近车道** | `Traffic.endDrive()` 对每条车道取 `(laneX − x)² + (clamp(z, laneZ0, laneZ1) − z)²` 最小者，`_vehPos` 夹进该 lane 区间（玩家可能已在几条街之外） | 日志 `drive mode off at x=… z=… heading … deg, … km/h`（交还前读姿态） |
| **车流实体** | `hitTraffic(x, z, self, n)`：其他可见车当世界轴盒（\|dx\| < 1.75、\|dz\| < 4.1），命中原地停住（`v = 0`）。AI 车不为玩家刹车，后车仍可能穿过停住的玩家 → 第十六批已补（见下「第十六批」） | `W` 7.4 s 落地 `z=831, 0 km/h`；`temp/roam-tr.png` 玩家出租车贴在前车后 3 m 停住；另一车在 z=754 被拦停 |
| **`S` 键让位** | 驾驶时 `S` 是刹车，`handleKeys` 里的环境声开关加 `&& !_driving` | 刹车不再把 ambience 切一次（改前日志出现过 `ambience on (55%)` 夹在刹车中间） |

回归：静态网格 49、动态 draw 10、`39 materials mirrored` / `55 materials native` 均不变；30 s `ASC_FRAME_STATS`
（`temp/nyc-b15-stats.log`）p50 17 / p95 18 / p99 25–26 ms、over17ms 34–57 / 512、gcmax 0.00、rss 524 MB；
驾驶 35 s（`temp/nyc-roam-st.log`）p50 17 / p99 24–26 ms、gcmax ≤ 1、rss 525 MB 不涨、对象数恒定。
设计记录在 `three-api-design.md` §52.9（D283–D285）。

### 第十六批：AI 车跟驰排队（玩家停住时不穿车，2026-12-28）

第十五批的车流实体只拦玩家（`hitTraffic`），AI 车不会为玩家刹车，后车直接穿过停住的玩家。这一批给 AI 车加了
跟驰：同一车道上，每辆车与前方最近的车（玩家或下一辆 AI 车）保持 **5.2 m 中心距**（车身 4.55 m + 0.65 m
保险杠间隙），按恒定车头时距减速——队列自然形成，玩家开走后又自然消散。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **车道分桶 + 前车距离** | `Traffic.buildFollowing(n)`：每帧把前 n 辆车计数排序分到各自车道桶（`_laneHead/_laneCnt/_laneCur/_laneOrder`，O(n)、零分配），桶内按行进方向插入排序（不能超车 ⇒ 顺序稳定，约 n 次比较），写出 `_gapAhead[i]`（到同车道下一辆车的距离，队首 1e9）。主循环只读 `_gapAhead[i]`（每车 O(1)） | 2100 辆 / 41 条车道（每道 51 辆）。逐车重扫自己车道是 Σn_l² ≈ 108 k 次比较（第一版 over17ms 82–86）；分桶+插入排序后基线 30 s over17ms 30–62 / 512（批 15 为 34–57），p50 17 / p95 18 / p99 25–26、gcmax 0.00 |
| **跟驰律（AI 对 AI、AI 对玩家）** | AI 分支 `sp = min(_vehSpeed[i], max(0, (ahead − AI_GAP) / AI_HEAD))`，`AI_GAP = 5.2 m`、`AI_HEAD = 1.5 s`；减速 = v / AI_HEAD，gap 渐近 `AI_GAP` 无过冲，不需要每车刹车状态。玩家车用 `_driveX/_driveZ` 显式参与：横向 ≤ `AI_SIDE_X` 2.2 m 才算挡在这条车道（停在横街/人行道上不挡车） | 临时探针 `temp/nyc-roam-q5.log`：玩家在 z=667 停住（pv=0），同车道后车 **5.2 / 10.4 / 15.7 / 21.2 m** 依次排队；`q6`：再起步后 5.2 → 11 → 21 m 逐档拉开，后车随行不穿车；`q4`：minGap 14.5 → 5.8 → 5.3 渐近 |
| **玩家槽位不进桶** | `buildFollowing` 用 `skip = driveActive ? _driveCar : -1` 在计数与散布两处跳过玩家（驾驶时它的 `_vehPos` 是旧的；进桶会让后车按 4 m 前的旧位置停车） | 排除前 minGap 卡在 **10.1 m**（`q3`），排除后一路缩到 5.2 m；退出 V 后该车回到桶里照常跟驰 |
| **两处顺带修** | ① `update()` 里出租车顶灯的 `_signs.boxAt` 被写了两次（批 15 拼入时同一行残留旧语句，后写的 `x` 覆盖了先写的 `cx`，顶灯偏前 0.30 m）；② `buildRoadRects` 上方残留一行旧注释 | 出租车顶灯回到车顶盖中心 |

回归：几何与材质计数不变（49 static meshes、动态 draw 10、39 mirrored / 55 native）；30 s 基线 `ASC_FRAME_STATS`
（`temp/nyc-b16c-stats.log`）p50 17 / p95 18 / p99 25–26 ms、over17ms 30–62 / 512、gcmax 0.00、rss 524 MB；
驾驶 30 s（`temp/nyc-roam-st2.log`）p50 17 / p95 18 / p99 25–26、over17ms 60–64 / 512、gcmax 0.00、rss 525 MB；
直线 `x=-2 z=666 → z=739, 82 km/h`、右转 `x=1 z=680 heading 79 deg` 与批 15 一致。设计记录在
`three-api-design.md` §52.10（D286–D288）。

### 第十八批：ConEd 蒸汽筒 + 蒸汽羽流 + USPS 蓝邮箱 + 阴影两处缺陷（2026-12-28）

参考实现的 `js/street-details.js` 里还剩两样街面物件我们没有：§3 的 ConEd 橙白条纹蒸汽筒（每筒 4 面路障 +
36 片随风漂的蒸汽 sprite）与 §6 的 USPS 蓝邮箱。补齐的过程中撞出两个阴影缺陷——**实例化批次的遮挡体
从来没真正进过阴影 pass**，而且就算进去了，bias 也把车这一级别的遮挡体全吃掉了。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **蒸汽筒 + 路障（静态）** | 新文件 `src/city/Steam.as`（站点表 / 羽流 / 着色器）+ `CityBuilder.buildSteam()`：每站 5 段 0.56 m 棱柱交替 `0xff5518` / `0xf4f6f8`（半径 0.36 → 0.26 m，`addDisc` 封顶，总高 2.8 m）+ 四向 0.92 m 的 NYCDOT 木路障（白腿 0.08×0.96×0.08，两道 5 段 0.34 m 横条橙白相间）。14 个站点由 `Steam.sites(city.json)` 解析：街号 → z 再加 18 m（避开斑马线），x = 大道中线 ± 半宽×0.80（停车道：4 车道 19.5 m 大道的车外缘 6.63 m，筒外缘 7.80、路障 8.72 < 路缘 9.75） | 14 个站点；2 个静态桶、7 个 chunk（`steam-stack-orange` / `steam-stack-white`，均 castShadow）；街面预设 0 远看是橙白小柱 + 路障（`temp/b18a-crop.png`），近景 `temp/nyc-b18close.png` |
| **蒸汽羽流（1 次 draw）** | 每站 36 片实例化广告牌（共 **504** 实例）：顶点阶段照抄参考 `createSteamMaterial` 的 position/scale 节点（`life = fract(phase + t×0.16)`，lift / drift / curl / scale 是同一组常数），做完世界位移再在视空间做广告牌偏移；片元阶段用 3 阶值噪声 fbm 代替参考的 smoke 位图，按 `uSkyTop/uSkyHorizon/uSun` 混四段蒸汽色，`vLife` 入场淡入 + 顶部 1.45 次幂淡出 | 自己的 `ShaderMaterial`（透明、无深度写、不 tone map —— 与 unlit 通路同一「显示参考」口径；`CityNative.addTree` 不镜像它）；`mesh.castShadow = false`（原因见下）；+1 draw；`setSky()` 跟 `SkyRig` 的 `skyZenithHex / skyHorizonHex / sunHex` 走（`setHour` 里同步） |
| **USPS 蓝邮箱** | `CityBuilder.buildMailboxes()`：每条大道、每个街块中点偏北 22 m、路缘外 1.2 m 放一个 0.65×1.25×0.65 的箱子（`0x183c7a`，roughness 0.45 / metalness 0.35）；`onBlock()` 偶奇点在环内 + `CityData.blocked(pad 0.55)` 保证在人行道上、不压楼 | 试 276 处 → 在人行道 212 → 落成 **211** 个；1 个 chunk、1 个 draw |
| **缺陷 1：实例化遮挡体在阴影 pass 里是一个原点单位盒** | `CityShadow.SOLID_VS` 只声明 `aPos` ⇒ `_bindAttributes` 绑不到 `iXform`/`iSize`（`buffers["inst"]` 保持 0）⇒ `drawNative()` 发的是**非实例化**绘制：E6 实例化之后，2100 辆车 + 1260 个行人那 7 个 `DynMesh` 批次各在原点盖了一个 1 m 盒子，谁也没投出影子。修法：新增 `SOLID_INST_VS`（`layout 0 aPos / 3 iXform / 4 iSize`，变换与 `CityNative.VS_INSTANCED` 逐字相同）与 `_solidInst` 深度材质，`_drawCasters` 按 `geometry.getAttribute("iXform") != null` 选它；日志加「(N instanced)」计数 | 日志 `27 casters (7 instanced)`；实例化遮挡体开/关 A/B（旧 bias 下）**0 像素差** ⇒ 下面那条才是车影看不见的主因 |
| **缺陷 2：阴影 bias 是归一化深度，不是米** | `sun.shadow.bias = -0.0012` 量的是正交投影深度 [0,1]，而 `SkyRig.updateLightPositions` 固定光源在焦点 1200 m 外、`cam.near = 1 / far = 3000` ⇒ 1 个深度单位 = 2999 m，−0.0012 = **3.6 m**：任何比 3.6 m 矮的遮挡体（车 1.5 / 行人 1.8 / 邮箱 1.25 / 蒸汽筒 2.8 m）在 `ref > d` 的比较里永远落在阈值内。改 `-0.0002`（0.6 m） | 近景 A/B（`temp/b18-bias-old.png` → `temp/b18-bias-new.png`）：车旁路面 696 px 变（>30 差 319 px）；街面预设 0 均值不变（G 56.90 → 56.88）、左立面无自阴影噪点（`temp/b18e-crop.png`）；「把实例化遮挡体整体抬高 60 m」探针 890 px 变，证明深度确实写进了阴影图（`temp/ab-on.bmp` vs `temp/nyc-b18close.bmp`） |

回归：静态网格 49 → **57**（蒸汽筒 7 chunk + 邮箱 1）、`39 → 42 materials mirrored`、`55 → 58 materials native`、
动态 draw 不变；30 s `ASC_FRAME_STATS`（`temp/nyc-b18f.log`）p50 17 / p95 18 / p99 18 ms、over17ms **68–77 / 512**、
gcmax 0.00、rss 530 MB；web 构建 11.73 MB、`verify-web --only nyc-m36 --shots` PASS（17 行、0 error）、
`temp/web-fps.cjs` **60.15 fps**（worst gap 16.9 ms）。设计记录在 `three-api-design.md` §53.9（D302–D304、R147–R148）。

### 第十九批：街面物件实体化（一）—— 地铁口 135、热狗车 9、树池 + 篦子、消防栓规格（2026-12-28）

按 `docs/threejs-gap.md` §3 的批次顺序做第一次「对照参考源码逐件复刻」。参考源码在 `temp/refnew/slop`
（`mrdoob/slop-newyork` @ `c6426ce`）：`js/subway-entrances.js`（`createSubwayEntrances` + `obbOverlap`）、
`js/street-props.js`（`createSubwayEntranceParts` / `createFoodCartParts` / `createTreeGrateMaterial` /
`subwayAtlas`）、`js/street-details.js`（`findPropSite` / `cartLocations` / 树池三段）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **地铁口（135 / 136）** | `CityBuilder.subwaySites()` 逐字移植 `createSubwayEntrances`：16 m 内的候选街块 → home block（唯一包含原点的环）→ 20 m 内的建筑 → 最近的街区路缘边（`yaw = atan2(dx,dz) + (t < len/2 ? PI : 0)`，按距离插入排序，同块前 2 条）→ 0.75 m 网格螺旋（12 m 盘内，按距离排）→ `_ringHas` 在块内 → 与建筑 OBB 相交（`SUB_HW 1.26 / SUB_HL 3.21` 对 AABB）→ 与先前入口 OBB 相交（`occ` 每站 6 float：cx,cz,hx,hz,cos,sin，**同一份 `occ` 被 `_cartFits` 复用**）→ 3 列 × 9 行（列 ±1.26、行 −3.21..+3.21 步 0.8025）必须都在同一块 → 落成。造型照 `createSubwayEntranceParts`：井框 2.1×1.22×6.2（y −0.39 埋入地面）、两条钢轨 0.14×0.13×6.2（y 0.285）、绿色栏杆柱 0.09²（±0.98，z −2.98/0/2.98，高 2.07 / 1.12 / 1.12）、横杆 0.07×0.065×6.02（y 0.46 / 1.37）、端栏、灰台阶 1.78×0.08×0.24（z 2.98）、深色端板 1.9×0.42×0.09（y 1.66）+ 6 张图集平面（两侧栏杆 5.94×0.88、端栏 1.88×0.88、楼梯井 1.81×5.92 平铺、前后两块牌 1.86×0.40）+ 2 只球形灯（±0.98, 2.57, 2.98；半径 0.23，上半 `0x3b9761` / 下半 `0xe2e6ce`，roughness 0.4、emissive `0xb7d9ba`×0.18、不投影不接收） | 136 个调查点 → 落成 **135**（1 个候选全被 OBB / 块包含性筛掉，与参考「fit 不到就跳过」同口径）；7 个新网格 `subway-frame / -green / -step / -dark / -details / -globe-top / -globe-bottom`，+1 套新贴图 `subway-details`（`alphaTest 0.1`、`DoubleSide`）|
| **地铁口图集 `CityTextures.subwayAtlas()`** | 1024²（`street-props.js:102-118`）：绿条纹 `0xff254938`（顶栏）、楼梯井渐变 `_stairRow()`（272→752，15 级踏步）、侧带 `0xff18201c`、牌底板 `0xff111615` + `0xfff2f1e8` 细线 + `"Subway"` 70 px 居中。6 个平面的 uv 矩形是参考 `atlasPlane` 的原值（`0.234/0.915/0.316/0.008`、`0.266/0.477/0.469`、`520/1024 264/1024 504/1024 108/1024`） | 近景 `temp/b19-subTS-crop2.png`：栏杆绿条、楼梯踏步、牌底白字与细线、绿/奶白灯球都出；远看 `temp/nyc-b19a.png` |
| **热狗车（9 / 9）** | `CityBuilder.buildFoodCarts()` 照 `createFoodCartParts`（`street-props.js:131-221`）逐件建：钢车身 1.3×0.75×2.04（`0xabb7b8`）、台面 1.5×0.09×2.2 + 顶板 1.23×0.06×1.38（`0xe2e6df`）、4 柱 `0xc9d3d1`、4 只 `addWheelX`（r 0.22，长 0.12，`0x242a29`）、2 个食物盘 `0x4f5b59` + 盖 `0xced2c4`、红黄酱瓶（`addCyl`+`addCone`）、伞杆 r 0.027（y 1.29→2.91，`0xe0e1d4`）、8 瓣蓝黄伞面（`0x2361a4` / `0xf4bd33`，r 1.58、顶 2.91、沿 2.46、垂边 2.32，`addTri` 逐面法线）、3 张菜单（`CityTextures.cartMenu()` 512×256：`0xeee8d2` 底、`0xb62920` 顶栏 + `"HOT DOGS"`、`"HALAL • PRETZELS"` `0x41634b`、`_roundRect` 面包/香肠 + `0xefd551` 芥末波浪）、3 张玻璃（透明 0.25、`depthWrite=false`、`DoubleSide`、`0xb5dbd7`）。站点：参考 10 个 `cartLocations` 用 `fromOldFrame`（`OLD_AVE_X/OLD_ST_Z`）换到本坐标系，**9 个落在 fixture 窗口内**（Flatiron Plaza 映到 z 1280.6，出 950 m 窗）；`_propSite` 在 3.5 m 半宽内 16 向 × 2..40 m 螺旋找不压楼、不压地铁口、同一街块的位置 | 9 / 9 全落成；近景 `temp/nyc-cart.png` / `temp/b19-cart-crop.png` / `temp/b19-menu-crop.png`（菜单字、伞瓣、轮、玻璃都出）|
| **树池 + 篦子** | `buildTrees()` 给「不在公园、到街块环 ≤ 5.0 m」的树加池：大道树 = 路缘 1.7×0.22×2.6（`0x484642`，rough 0.88）+ 土 1.35×0.23×2.25（`0x241c14`，rough 0.96）+ `addRing(0.24, 0.82)`（`CityTextures.grate()` 64²，`createTreeGrateMaterial` 的同一条公式 `smoothstep(0.35,0.52,fract(r*11))` / `smoothstep(0.25,0.45,|sin(x*14)·cos(z*14)|)`，`0x141312`→`0x3b3936`，外径 1.64 m）；横街树只有旋转后的方池、没有篦子 | 3 个新网格 `tree-pit-curb / tree-pit-soil / tree-grate`；近景 `temp/b19-pit2-crop.png`（池沿、土面）|
| **消防栓规格** | 改成 `addCyl(px − tz, pz + tx, SIDEWALK_Y, SIDEWALK_Y + 0.85, 0.26, 0.22, 8)`（渐细 8 边筒）+ 材质 `0xb8241e` rough 0.5 / metal 0.4（旧 `0x9d2e26` / 0.75） | 与街面其它比色一致 |
| **文字贴图能力（新口径）** | `BitmapData.draw(TextField)` 在本渲染器上可用（Skia `MakeN32Premul` 光栅 → 直 ARGB），`TextFormat.align = "center"` 生效；两条踩过的坑见 R149 / R150 | `CityTextures._drawText()` 成为后续所有街牌/菜单/路名的公共工具 |
| **引擎侧：D3D12 常量区域预算 512 → 1024** | 本批把静态网格 57 → **86**、原生材质 58 → **79**，一帧（主 pass + 平面反射 + 阴影视锥各画一遍）的 `s3d_upload_constants` 次数超过 `S3D_DRAWS_PER_FRAME`（512，同时是每帧区域预算，顶点/片元各算一次）⇒ 日志出现 `stage3d_d3d: constant regions exhausted (512 uploads in one frame) -- reusing the first region`，此后每笔 draw 读区域 0 的旧常量。**在 as3compiler 根上修**：阶段五百零三（v0.4.485，`7a11fe6`）把宏提到 1024 并加单测 pin | `nyc-m36` 日志不再出现该行；`docs/zh-cn|en/native-shader.md` §6.26 |

两处「与参考的可见差异」（都保留原样或留到后续批次）：

1. **篦子环在参考里就是被土箱盖住的**：参考的土箱中心 y 0.20、高 0.23 ⇒ 顶面 0.315，而篦子环 y 0.225，
   从上方看永远在土面之下。我们保持同一个 y（`SIDEWALK_Y + 0.005`），所以近景也只看到池沿与土面。
2. **Bryant Park 里的 1 个入口站在草地上**：参考的 Bryant Park 草坪是从公园环内缩的（外圈是步道），
   我们的 `buildParks()` 把草坪铺到环边（y = `SIDEWALK_Y + 0.04`）⇒ 那个入口的楼梯井渐变平面
   （`SIDEWALK_Y − 0.22 + 0.235`）被草坪压住，其余部件（栏杆、牌、灯球）正常（`temp/b19-subC-crop.png`）。
   公园细节归 §3 的第 21 / 28 批。

回归：静态网格 57 → **86**、`42 → 63 materials mirrored`、`55 → 79 materials native`、阴影遮挡体
`27 → 45 casters（7 instanced）`；30 s `ASC_FRAME_STATS`（`temp/nyc-b19f2.log`）p50 17 / p95 18 / p99 20 ms、
over17ms **45–52 / 512**、gcmax 0.00、rss 601 MB；web 构建 11.81 MB、`verify-web --only nyc-m36 --shots`
PASS（19 行、0 error）、`temp/web-fps.cjs` **60.2 fps**（worst gap 16.9 ms）。设计记录在
`three-api-design.md` §53.10（D305–D309、R149–R151）。

### 第二十批：街面物件（二）—— 信号杆整套 / 行人信号与时钟 / cobra 与铸铁路灯 / god ray ×6（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 20。参考源码 `temp/refnew/slop/js/street-details.js` §1（信号/路名牌/行人信号）、
§2（cobra + 铸铁路灯）、§6（消防栓）、`js/city-config.js`（`SIGNAL_TIMING`、`OLD_AVE_X/OLD_ST_Z`、`fromOldFrame`）、
`js/tsl-materials.js`（`createGodRayMaterial`）。全部街面物件改成**实例化**（一组 unit 网格 + `iXform/iSize`，
建造时写一次，不进每帧 `DynMesh`）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **信号杆整套（§1）** | `CityBuilder.buildStreetFurniture()` 逐字移植：大道 × 街口的对角两根杆（NE `sx+1,sz−1,armDir −1` / SW 反向），`cornerOffsetX = aWidth/2+1.25`、`cornerOffsetZ = sWidth/2+1.25`；不在路缘岛（`_isOnCurbIsland`）则外推 0.85 m 再试，否则跳过；臂必须探到大道路面（`_blockAt(px+armDir*3.1,pz) < 0`）且 6.0 m 内无杆（`POLE_CELL 8 m` 网格）。每根：6.4 m 柱（0.14²）、6.5 m 悬臂（6.1 m）、**两个黄灯箱**（`0xe6a817` r .38 m .35 DoubleSide，0.4×1.12×0.28 + 吊耳 + 6 个半管遮阳罩，3.1 m 处朝 ±z / 5.5 m 处绕 Y 90°）、**路名牌** 1.38×0.34×0.08 @4.65 m（`CityTextures.streetBlade()` 256×64：`#0d6b3f` 底 + 5 px 白框 + 30 px 粗体 `5TH AVE · 42 ST`）、**WALK 盒** 0.34×0.4×0.24 @3.15 m + 双面 0.27×0.31 面板、角上 cobra 灯头（臂向 1.85 m @6.22 m） | **218 个路口 / 385 根杆（770 个灯箱）/ 385 个 WALK 盒与路名牌**（与移植前的 `temp/b20-count.cjs` 逐项相等）；近景 `temp/b20sig-crop.png`（双灯箱、红/绿镜片、遮阳罩）、`temp/b20sig-heads.png`、`temp/b20sig-walk.png`（WALK 白板）|
| **信号时序与时钟** | 新 `city/CitySignals.as`：`SIGNAL_TIMING {cycle 60, avenueAmber 26, avenueRed 30, streetAmber 56, walk 7}`、`signalPhase()` / `walkSignal()`（批 23 车流控制器用），以及 3 个时钟驱动的 `ShaderMaterial`：**镜片**两个焊接网格（大道头/横街头各一），片元按**镜片世界高度**（≥5.60 红 / 5.42 黄 / ≤5.24 绿）与 `uClock` 选色（参考 `createTrafficSignalLensMaterial` 的 `positionWorld.y` 判定，这里顶点阶段把 `aPos.y` 当 `vY` 传下来）；**WALK** 焊接双面面板：`t<7` 白 `0xf4f9ff`、7–26 s 以 `step(0.5, fract(t))` 闪橙手 `0xff5518`、26–60 s 常亮手。`NycM36` 每帧 `_signalTime += dt` → `City.setSignalClock()` 写 3 个 `uClock`（键在首帧前建好，只写值） | 白天/夜间近景 `temp/b20sig-heads.png` / `temp/b20n-heads.png`（同一时刻大道头红、横街头绿，与 `signalPhase` 一致）；`temp/b20sig-walk.png`；无 shader 编译错误 |
| **显示域配色（R152）** | 参考的镜片/WALK/灯球是 `MeshBasicNodeMaterial`，参考渲染器同样对它们跑 ACES；本渲染器 unlit 通道是显示域直出（`CityNative.UNLIT_FS`），所以常数改为 `sRGB(ACES(linear(hex)×k))` 离线烤好（off/red/amber/green ×1.35、hand/walk），cobra 镜片与铸铁灯球的 day/night 端点同样（`0x8f918c→0xfff1d6×2.1`、`0xd4d2c8→0xffe4b0×1.95`），`City.setNight` 按 `smoothstep(0.4, 1.1, 0.24 + night×1.31)` 用 `Color.setRGB` 插值 | 夜间 `temp/b20n-crop.png`：cobra 镜片冷白、铸铁灯球暖白、灯池回暖 |
| **cobra 头 + 铸铁路灯（§2）** | 沿**每个街块路缘多边形的每条边**布（`len ≥ 24`，先判内法线、再确认外侧是路面）：大道边（`|uz| > 0.65`）cobra 头两处（`inx>0` 取 `[0.26,0.72]` 否则 `[0.32,0.78]`，柱内移 1.08、灯头外移 2.6、臂 2.3、yaw `atan2(-outZ,outX)`）+ 铸铁道灯（`len≥48` 三处 `[0.16,0.50,0.84]` 否则两处 `[0.24,0.76]`，内移 1.42）；其余边 `len≥36`：`len≥115` 四处 `[0.20,0.40,0.60,0.80]` 否则三处 `[0.24,0.50,0.76]`，内移 1.22。柱间距 6.5 / 5.2 / 5.5 m，公园街块（质心在公园内）不布。几何照参考：cobra = 穹顶 `SphereGeometry(1,14,4,0,2PI,0,PI/2).scale(0.7,0.2,0.3)` + 下视椭圆镜片 0.6×0.24；铸铁路灯 = 底座/柱/帽三段锥柱 + 8×6 球 0.23（参考 y 0.18 站在 0.22 人行道上，本应用人行道 0.15 ⇒ 实例 y 0.11、灯球 3.95，D307 同口径）。旧的 352 盏灯笼球路灯整段删掉 | **1,358 cobra 头 + 3,879 铸铁道灯**（与 `b20-count.cjs` 相等）；旧垃圾桶/锥筒/无字路牌（参考没有）去掉；夜间 `temp/b20n-crop.png` |
| **消防栓（§6）** | 按参考：每大道每街行两只，`ave.x ± (w/2 + 0.8)`、`zMid ∓ 16`，`_isOnSidewalk(…, 0.45)` 才放；实例化 8 边锥柱（0.26→0.22，h 0.85，`0xb8241e` r .5 m .4） | **290 只** |
| **god ray ×6（§2B）** | 新 `city/CityGodRays.as`：6 片 54×92 m 双面加色平面，`Euler(0.12, rotY, rotZ)`；坐标是参考在旧压缩网格上的值经 `fromOldFrame`（`OLD_AVE_X/OLD_ST_Z`）换算写死：`(0,42,640.5)` / `(0,44,0.3)` / `(389,46,0.3)` / `(-310,42,-244.6)` / `(-582,40,-85.4)` / `(-155,48,-1290.1)`。片元：`radialMask = smoothstep(0.96,0.18,|(uv−0.5)·2|)`、`rays = vnoise(uv.x·7.5 + t·0.06, uv.y·1.8)·0.45+0.55`、`angleFade = smoothstep(0.15,0.65,|dot(viewDir,n)|)`、`sunActive = clamp(1.45 − interiorGlow·0.95, 0.08, 1)`，总 `opacity ≤ 0.065`，颜色 `mix(sun, horizon, 0.35)`。6 片烘成一个 24 顶点世界几何，`uTime` 与蒸汽羽流共用 FX 时钟 | 无 shader 错误、无可见破面；`temp/nyc-b20ray.png`（观景台俯视）|
| **实例化基础设施（新）** | `CityBuilder._addInstanced()`：unit 网格 + `iXform`(loc 3) / `iSize`(loc 4) 两条 divisor-1 流，建造时写一次；lit 走现成 `CityNative.VS_INSTANCED`，**unlit 新增 `CityNative.UNLIT_INST_VS`**，`CityNativeSet.mirrorBasic(basic, instanced)` 与 `CityNative.addTree()` 对基础材质也按 `iXform` 选阶段（cobra 镜片、铸铁灯球）；阴影侧无需改动（`CityShadow` 早已按同一属性选 `SOLID_INST_VS`） | `51 casters (13 instanced)`（原 45 / 7）；`calls=0` 证明仍在原生通道 |
| **碰到的两个真坑** | **R153 `active` 是 GLSL ES 3.00 保留字**：镜片片元里 `float active = …` 编译失败、该网格整帧缺画，改名 `litMask`；**R154 盒子侧面 uv 的 u 方向反了**：`CityGeo._boxFaces` 四侧面 u 从右往左（无贴图看不出），路名牌一贴就镜像，改成 three `BoxGeometry` 的「从外面看左→右」；连带再修 ±Z 面把 `hx/hz` 用反（非方形盒子 z 面嵌在盒内且横向凸出） | `temp/b20sig-crop.png` 路名牌文字正向可读 |
| **长椅 / 花池（未做，登记）** | 参考的 `addBench`/`addPlanter` 只被广场与公园系统调用（`pavedPlazaRects` 的 Times Square bowtie、Herald/Greeley Sq、`bryantParkLawn` 的 `lineBedEdges`、码头……），矩形/草坪数据来自 `city-grid.js` 广场铺装与 `landmarks.js buildLandmarks()`，本 fixture 没有；与广场几何一起归 §3 第 28 批（规格记在 `three-api-design.md` §53.11 D316） | 记入 `docs/threejs-gap.md` §4 |
| **其他说明** | 铸铁路灯**不投影**（参考用 16 三角影子代理；`CityShadow` 无代理通道，`visible=false` 的网格会被 `_drawCasters` 直接跳过）；只保留 cobra 头下的加色灯池贴片（参考是 36 聚光 + 48 点光）；参考的 `inPlaza()` 无对应物（本演示无广场矩形） | — |

回归：静态网格 86 → **89**、`63 → 60 materials mirrored`、`79 → 76 materials native`、阴影遮挡体
`45 → 51 casters（13 instanced）`；日志新增两行 `[CityBuilder] signals: 218 intersections, 385 masts (2 heads), 385 walk boxes + blades`
与 `[CityBuilder] lamps: 1358 cobra heads, 3879 pedestrian post-top globes; hydrants 290`；无
`constant regions exhausted`。30 s `ASC_FRAME_STATS`（`temp/nyc-b20b.log`）p50 17 / p95 18 / p99 18–19 ms、
over17ms **57–84 / 512**、gcmax 0.00、rss 624 MB；web 构建 11.87 MB、`verify-web --only nyc-m36 --shots`
PASS（21 行、0 error、1258×702、59.7 fps）。设计记录在 `three-api-design.md` §53.11（D310–D316、R152–R154）。

### 第二十一批：立面系统 —— 5 样式按年代 / 程序化立面 tile / 屋顶檐口・HVAC・脚手架（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 21。参考源码 `temp/refnew/slop/js/buildings.js`（`facades[]` 常数、
`buildings.js:338-346` 的样式选择、`addBuildingDetails` 的檐口 / HVAC / 脚手架规则、`MAX_CORNICES 7000` /
`MAX_HVAC 1600` / `MAX_SHEDS 300`）与 `js/tsl-materials.js`（`facadeCell`、`createPreWarBuildingMaterial`、
`createCurtainWallMaterial`）。样式选择与数量逐位复刻；像素级 TSL 立面烘焙成**每样式一张 256×512 位图 tile**
（本渲染器的立面材质只读贴图，没有逐像素的世界坐标 uv 分支）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **5 种立面样式**（§2.2） | `CityTextures.FACADE_STYLES = 5`，常数照参考 `facades[]`：0 石灰岩 `0xd8cdb8/0x9e937f`、1 红砖 `0xa45a45/0xcab9a0`、2 幕墙青 `0x1a3a52/0x3b4c5b`、3 幕墙深铜 `0x242220/0x3c3631`、4 幕墙银 `0x264664/0xb0bcc8`；层高 3.7/3.5/3.9/3.8/4.1，窗宽 2.6/2.4/2.7/2.5/2.9，亮窗概率 0.54/0.56/0.60/0.64/0.58，warmth 0.80/0.86/0.52/0.72/0.48。`CityBuilder.facadeStyle(cx, cz, year)` 逐位复刻 `mulberry32(Math.round(cx*31+cz*17))()` 的首个抽样与分支：`year<1945 → 0/1 (0.8)`、`<1980 → 0/3 (0.55)`、否则 `2/4 (0.6)`，`year=0`（未知）落现代分支。AS3 没有 `Math.imul`，用 16 位拆分的 `mulberryImul`（与 JS `Math.imul` 20 万随机样本 0 失配） | 计数 **2258 / 489 / 308 / 178 / 151**（共 3384），与独立 JS 复算 `temp/b21-count.cjs` 逐位相等；5 个材质桶，幕墙三套都命名 `"glass"` 以拿到反射探针；材质色改白（tile 自带参考原色），roughness 0.76 / 0.76 / 0.24 / 0.26 / 0.20 |
| **程序化立面 tile（砖石）** | 新 `CityTextures._masonryTile`：2 开间 × **6 层**（层高按样式；整张 tile 的 v 周期 `6×floorH`），跑马砖 `0.24×0.56 m`（整砖数取整，接缝隐形）逐砖色差 + 错缝头缝；**顶格 14 % 为每 6 层腰线**（trim 色 + 下缘阴影带，参考 `isCornice`）；窗洞 `50 % × 58 %`（参考 `windowRatioX/Y`），过梁（trim 条 + 阴影）、侧壁凹槽（0.08 开间左暗条）、窗台（顶亮/下影，腰线层无窗台）、双悬窗中梃（0.46 窗高）与中竖；玻璃基色为样式 `windowGlass`，上 30 % 混入 `0x7f9eb8` 天空反射；**约 12 % 窗下有窗式空调机**（`cellHash >= 0.88`，`0xf0eee8/0xcac6bc` 塑料 + 5 道百叶槽 + 下影，腰线层无） | 街面近景 `temp/b21a-crop.png`（左墙红砖 + 过梁 + 白窗台 + 窗下 AC 机）、`temp/b21a-top.png`；腰线层 / 砖缝在远景读作腰带 |
| **程序化立面 tile（幕墙）** | 新 `CityTextures._glassTile`：2 开间 × 4 层，`mullion 0.075`、`spandrel 0.20`（参考默认）；底框 `frameTint`，窗下 20 % 裙板 `frame × 0.52`；玻璃 `glassTint` + 顶部天空反射 `mix(glass,0xdcebf4,0.52)` → 中段 `0x9fc4e0` → 底部；**约 1/3 窗格带邻楼倒影**（下部深带 `mix(glass,0x0c1420,0.70)` + 顶边亮线 + 6 px 行格），高光短条与窗洞内阴影 | 近景 `temp/b21a-glass.png`（青/银幕墙的三段渐变与倒影带）；航拍 `temp/b21c-crop.png`（石灰岩 / 红砖 / 青 / 深铜 / 银五色并存） |
| **夜间 tile** | 砖石：`litProbability × 0.62`、幕墙 × 0.65（参考 `apartmentInteriorBehind` 的系数）；亮窗颜色按 warmth 取暖钨 `0xffd79a` / 冷荧光 `0xcfe0f4`（幕墙 `0xc9dcf2`），亮度 0.55–1.0 抖动，下半更亮（室内地面回光）+ 45 % 顶部窗帘暗带，双悬中梃/窗中竖画黑（参考 sash 不进发光掩码）；幕墙另加 30 % 竖向暗条（隔墙/窗帘） | 夜间街面 `temp/b21n2-crop.png`：红砖暖窗、幕墙冷暖混合、亮度参差 |
| **屋顶檐口（7000）** | `buildBuildings()` 尾部新增屋顶细节段：砖石楼每条 ≥4 m 的外环边（每栋最多 16 条）一个实例盒——中心沿法线内移 0.1 m、`w = len − 0.1`、`h 0.55`、`d 0.65`、y 为屋顶下 `0.33`（参考 `roofY − 0.6h`）、yaw `atan2(−nx, −nz)`、色 `0xc8bca6` r .78 m .08；上限 `7000` | **7000 个实例**（上限打满，未封顶 13709，`temp/b21-count.cjs`） |
| **屋顶 HVAC（1600）** | 每栋（`h ≥ 6`）用独立 `roofRng(seed)` 流抽 3 个数（w、d、roll 0.35）；`w/d = 2.4 + rand·2.6`、`h = 2.4`（砖石）/ `3.4`（幕墙），放在屋顶矩形内偏西北（避开水塔的 +0.18/−0.14），盒心 y = 屋顶 + h/2；色 `0x7c848c` r .52 m .45；上限 `1600` | **1149 个**（与 `b21-count.cjs` 相等） |
| **人行道脚手架（300）** | 每栋 `rand() < 0.06` 且在最长「街面边」（外法线 2.6 m 处 `_data.blocked(…,0.4)` 为假）处放一个实例盒：中心离墙 2.0 m、y 3.82（参考 `0.22 + 3.6`）、`3.8 × 0.85 × min(8.5, len − 0.5)`、yaw 同檐口；色 `0x214f37` r .6 m .25；上限 `300` | **196 个**（217 次抽取里 21 栋无街面边） |
| **消防梯** | `maybeFireEscape` 改收样式：`style ≥ 2` 不做（参考只给 1945 年前的砖石楼）；层高改用 `CityTextures.facadeFloorH(style)`；其余规则不变（高度 10–60 m、1/4 哈希选中、最长朝街边） | 无几何数量变化；砖石样式 2747 栋 |
| **明确不做 / 登记 §4** | **canyon 天空 AO**（参考 `aoNode = canyonSkyAONode()`，按世界高度 0–68 m 与中央公园掩码的 `smoothstep`）：本渲染器立面是 `MeshStandardMaterial` 位图贴图，没有 `aoNode`；**室内视差房间**（`evaluateApartmentInterior` 的逐像素视差映射）与**远景聚簇亮窗**（`distantWindowLight`）需要 TSL 片元；**转角石垛 1.2 m / 女儿墙 0.32 m 压顶 / 每墙段按米对齐开间**（`facadeCell` 的 `cornerPier`、地板对齐与顶层残余）是逐墙段而非逐 tile 的计算；**水塔三部件实例化**（腿架/桶/锥 12 边 + 桶板/铁箍纹理，MAX 1400）保留现有每 4 栋一个焊接六棱柱（约 500 个） | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.12（D317–D321） |

回归：静态网格 89 → **93**、`60 → 64 materials mirrored`、`76 → 80 materials native`、阴影遮挡体
`51 → 55 casters（16 instanced）`；日志新增 `[CityBuilder] roof details: 7000 cornices, 1149 HVAC, 196 scaffold sheds`
与 `[CityBuilder] facades: 2258/489/308/178/151 (limestone/brick/teal/bronze/silver)`；无
`constant regions exhausted`。30 s `ASC_FRAME_STATS`（`temp/nyc-b21b.log`）p50 17 / p95 18 / p99 18 ms、
over17ms **41–50 / 512**、gcmax 1.00、rss 632 MB；web 构建 11.90 MB（58.9 s）、`verify-web --only nyc-m36 --shots`
PASS（23 行、0 error、1258×702、59.5 fps）；`temp/regress-b17.cjs scene-m20 shadow-m13 instancing-m40` 3/3 ok。


### 第二十二批：光照预设与调色 —— 4 套 TIME_PRESETS · 2 s 过渡 · LOOK 映射（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 22。参考源码 `temp/refnew/slop/js/lighting.js`（`TIME_PRESETS`
第 47–128 行、`blendStates`、`AMOUNT_KEYS`、`skyDirection`）与 `js/post-processing.js`（`LOOKS` 表）。
**同一套常量、同一套混合规则**：`LightPresets` 逐字保存 4 套预设与 4 套 LOOK，`blendStates` 按参考
「颜色 / 标量线性插值、`skyExposure` 对数插值、方向 slerp、日月切换时直射光淡出淡入」跨 2 s
用 `t*t*(3-2t)` 缓动；映射到本渲染器（没有屏幕空间后期通道）的部分见下表。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **4 套预设**（§2.6） | 新 `city/LightPresets.as`：`PRESETS` = 参考 `TIME_PRESETS` 原值——**golden**（日 6°@299°、光 `0xffbb78` ×5.0、半球 `0x9abbe6/0xc88a62` 1.48、天 `0x2c568c/0xebd1b5`、雾 `0xdcc5ae`/0.00024、`interiorGlow 0.48`、wetness 0.28、env 0.54、canyonBounce 0.52、mie 0.03、云 0.36/0.38、skyExposure 0.25、LOOK 1.04/1.12/1.08/bal[1.045,1.00,0.955]/bloom .24/阈值 1.20）、**midday**（71°、`0xfff5e8` ×6.6、1.58、`0x225ea8/0xc8dff5`、`0xc6dcf2`/0.00018、0.24/0.08/0.58、0.02/0.32/0.35、0.07、LOOK 0.42/1.10/1.06/[1.015,1.00,0.985]/.18/1.35）、**twilight**（月 8°@125°、`0x8cb0e8` ×0.0、`0x4c6ca8/0x6e5048` 1.3、`0x102248/0xb86b6c`、`0x353c58`/0.00032、1.25/0.55/0.50、0.02/0.40/0.42、6.0、glow `0x22386e/0x2e3a5e`、LOOK 1.06/1.10/1.08/[1.025,0.995,1.015]/.28/1.05）、**midnight**（月 22°@165°、`0x8cb0e8` ×0.5、`0x3b3a44/0x382e36` 0.72、`0x10131a/0x3a3029`、`0x1a1816`/0.0002、1.55/0.62/0.30、0.025/0.22/0.25、0.022、glow `0x15171d/0x524840`、nightFactor 1、LOOK 1.04/1.08/1.06/[0.985,1.00,1.035]/.30/1.00） | 常量逐项对过 `lighting.js:47-128` 与 `post-processing.js:19-24`；`HOURS = [19.8333, 12.95, 20.9167, 23.0]` 是滑块位置 |
| **2 s 过渡** | `LightPresets.skyDirection(elevation, bearing)`（网格偏角 29.02°，北 = −Z）；`blendStates(a, b, t, out)`：3 元组 lerp、标量 lerp、`skyExposure` 对数 `exp(lerp(log))`、`sunDir`/`lightDir` slerp（夹角 < 1e-4 退化取端点）；**日月不同侧时直射光 `lightIntensity × |1 − 2t|`**、方向取近侧，`moon` 标记切到近侧；`NycM36` 每帧 `updateLightTransition(dt)` 以 2 s 推进 `t`（缓动 `t*t*(3-2t)`），终点跳变（首帧 / 首次选预设）直接落到目标 | 过渡中帧 `temp/b22f-crop.png`（暖天光已到、立面仍偏白昼）与四个落定帧 `temp/b22g2-crop.png` / `b22d2-crop.png` / `b22m-crop.png` / `b22m2-crop.png` |
| **光 / 半球光 / 天空** | `SkyRig.applyLightState(state)`：主光 = 参考 `lightColor` × `lightIntensity` × `SUN_K 0.47`；半球光拆成 Ambient（sky 色）+ fill（ground 色），总强度 `hemiIntensity × hemiK(night)`（`hemiK = 0.82 + (5.0−0.82)·nightFactor`，参考用夜间抬升的半球光替代 ~240 盏动态灯与 IBL）；天穹天顶/地平 = `skyTop/skyHorizon`，夜光层 = `glowZenith → glowHorizon` 按 `nightFactor` 混入；卷云量 × `cloudDensity / 0.38` | 4 张落定帧：golden 暖粉天光 + 低角度暖光，midday 晴蓝 + 短影，twilight 玫红地平 + 蓝紫天，midnight 暗灰天 + 亮窗 |
| **雾** | `fogColor` → `Fog` 颜色；`fogDensity` 按 `FOG_REF 0.00024 / fogDensity` 缩放线性雾 near/far（golden 1.0、midday 1.33、twilight 0.75、midnight 1.2）；24 h 时钟仍用 0.00024（dk = 1） | 天穹地平色 + 雾色随预设一致 |
| **亮窗 / 路灯 / god ray**（interiorGlow） | `City.setInteriorGlow(ig)`（新）：**窗**按参考 `uInteriorGlow` **线性**（`interior × max(ig, 0.62)`，`emissiveIntensity = ig / 1.55 × 1.3`，日光窗保留 15 %，golden 31 %，midnight 满）；**路灯颜色 / 灯池 / 店招 / 地面洗光 / god-ray 太阳强度**走 24 h 曲线（`v = (ig − 0.24)/1.31` 反解后调 `setNight`）；`glow` 滑杆在 ig 模式下重算同一线性值 | golden 亮窗微亮、twilight 约 80 %、midnight 满；`_glow` 关闭时传 0 |
| **湿路反射 / 探针** | `roadWetness × 2.14` → `CityNativeSet.reflectStrength`（golden 0.60、midday 0.17、twilight 1.18、midnight 1.33，夹 0.05..1.4）；`envIntensity / 0.54` → `probeStrength`（golden 1.0 → midnight 0.56） | midnight 路面反射最亮（`b22m2-crop.png`） |
| **UI / 键位** | `NycPanelState.lightPreset`（-1 = 24 h 滑杆；0..3 = 预设）；面板 CLOCK 行四个按钮（`19:50` / `12:57` / `20:55` / `23:00`）改设 `lightPreset`，滑杆任一拖动或 `[` `]` `N` 调时间即清回 -1；**`P` 键**循环四预设；`applyPanel()` 在预设变化时把滑杆移到该预设时刻并启动 2 s 过渡，HUD 显示 `light golden` 而不是 `time` | 键位注入 `P` → 日志 `NycM36 light preset golden  19:50 golden`（`temp/b22p-run.txt`、`b22m2-run.txt`）；`P` 后按 `N` 日志回到 `time 21.5h`（`temp/b22x-run.txt`） |
| **明确不做 / 登记 §4** | **屏幕空间 LOOK**：exposure / split-tone `balance` / contrast（绕 0.18）/ saturation / vignette 0.12 / bloom（0.35 分辨率 + 阈值 + 模糊）需要一条后期 RT 通道，本渲染器是直接呈现（无后期链）；exposure 通过 `SUN_K` / `hemiK` 的标定折进光常量，ACES 曝光保持 1.30；**Preetham `skyExposure` 对数窗**（twilight 6.0 / midnight 0.022 的物理天空亮度窗）用天穹渐变常量化；`canyonBounce` 已保存进状态但本渲染器无对应 consumer；FogExp2 + 高度雾 / HG 散射仍是线性 Fog | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.13（D322–D325） |
| **顺带修复** | `City.as` 里第 20 批留下的重复块（`godRays` 字段与 `setSunActive` 段各出现两次，随 21 批一起提交）删除第二份 | 编译无警告变化 |

回归：`NycM36 light preset …` 日志逐预设出现；窗口/灯池/反射随预设变化（四张街面帧 + 过渡中帧
`temp/b22{g2,d2,m,m2,f}-crop.png`）；无 `constant regions exhausted`；web 构建 **11.97 MB**（59.1 s）、
`verify-web --only nyc-m36 --shots` PASS（23 行、0 error、1258×702、3.6 s、223 KB 截图）；
`temp/regress-b17.cjs scene-m20 shadow-m13 instancing-m40` 3/3 ok。

### 第二十三批：车辆系统 —— 200 车 + 12 公交按参考 `traffic.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 23。参考源码 `temp/refnew/slop/js/traffic.js`（`createVehicle` 的
字段表、`CAR_DRIVER`/`BUS_DRIVER`、IDM、`mayEnter` 让行、MOBIL 变道、占位池、避让玩家、再生规则）、
`road-network.js`（车道组、跨距、move、贝塞尔连接线、`laneOffsets`、`CROSSWALK`）、`cars.js`
（`CAR_KINDS` / `BODY_SPECS` / `fleetStyles` / `FLEET_MIX`）、`bus.js` 与 `vehicle-lights.js`（灯色 / 涂装 /
频闪时序）。**常量与行为照参考**：`CAR_COUNT 200` / `BUS_COUNT 12`、`FLEET_MIX` 20 槽循环（40 出租 /
54 轿车 / 60 SUV / 18 面包 / 10 皮卡 / 18 厢货；NYPD 4 辆 `i%50==6 || i%100==56`、boro 绿出租 8 辆
`i%25==3`）、`v0 = 10 + (i%5)*0.9`（公交 `8 + (i%3)`）；idle 灯色 `0xff0c16` 等、警灯频闪公式、
`SIGNAL_TIMING {60,26,30,56,7}` 的相位走 `CitySignals.signalPhase`。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **逐实例颜色 `iColor`**（设计 D326） | `CityNative`：`VS`/`VS_INSTANCED`/`UNLIT_VS`/`UNLIT_INST_VS` 写 `vColor = 1`，新增 **`VS_INSTANCED_COLOR`**（`iColor` @5）与 **`UNLIT_INST_COLOR_VS`**；`FS` = `uColor * vColor.rgb * texel`，`UNLIT_FS` = `uColor * vColor.rgb`。`CityNativeSet.mirror(...color)` / `mirrorBasic(...color)` 选变体；`CityBuilder._addInstanced` 给所有旧批次补白色 `iColor` 流（零改动）；`DynMesh.colorAt(i,r,g,b)` + `commit` 的 `_cAttr.needsUpdate` | 原生通道 `64 materials mirrored` / `76 materials native (lit + unlit)`，日志无着色器 / 常量区错误 |
| **路网 `RoadNetwork.as`**（D327） | 节点 = 大道 × 横街交叉（fixture 277 个；**218 个有信号**，来自 `City.signalNodes`——`CityBuilder` 每 `intersections++` 推一项，日志 `signals: 218 intersections, 385 masts (2 heads)`）；收边 = `otherHalf + CROSSWALK 2.5`；边 = 大道逐段（双向取右半 `>0.5`；单向整张 `laneOffsets(half)`：≥10 → `[-7.2,-3.6,0,3.6,7.2]` / ≥8.5 → `[-5.4,-1.8,1.8,5.4]` / ≥6.8 → `[-3.6,0,3.6]` / ≥4.4 → `[-1.8,1.8]`）+ 横街逐段（单向 `[-1.8,1.8]`、双向 `[1.8]`、宽 ≥17 m `[1.8,5.4]`）；`len<=6` 丢边；每 (边, 出边) move（`turn = R/L/S`）+ 参考车道映射（左 0→0、右末→末、直行按 `-Σ|lateral| + 100·已用车道` 选 k）；连接线 = 三次贝塞尔（直行 `k=len/3`、转弯 `0.552·|t|`）+ 17 点弧长 LUT + 最大曲率；`isRoadClear` = `!CityData.blocked` | `Array.sort(callback)` 在 AS3 子集不可用 ⇒ 插入排序 `sortBy`/`sortMoves`；`TrafficTypes.as` 用类承住 `TVeh`/`TRoadEdge`/`TRoadNode`/`TRoadCurve`/… 让每帧循环是单态 C 结构访问 |
| **模拟 `Traffic.as`**（重写，~2100 行） | `CAR_DRIVER {a 2.0,b 3.0,T 1.2,s0 2.0,aLat 3.5,bMax 8,grip 8,lock 0.6,steerRate 0.3}` / `BUS_DRIVER {1.1,2.5,1.5,2.5,2.0,6,5,0.9,0.3}`、`LOOKAHEAD 70`、`AVOID_NOTICE 2.2`、`AVOID_MARGIN 0.5`、`AVOID_HOLD 1.0`、`AVOID_STEP 0.1`、`VEHICLE_RADIUS 380`、`NEAR_RADIUS 350`、`VEHICLE_SPAWN_DISTANCE 250`；IDM `freeAcc`/`brake`/`stopAt`/`follow`；`canStopBefore`/`signalAhead`/`bendSpeed`；占位池（每车道有序 `{v,s}` 表、`claim` 出口车道负相对位、节点 box[group] + crossing[side] 计数）；`mayEnter`（红/黄灯能停则停、箱内被横组占、前车让行、公交甩尾、两向道左转先入位 `yieldPoint`、左转对向直行/左转让行、无信号右让左、人行横道 stub）；MOBIL 变道（`laneTimer 0.4..0.7 s`，`dl>0.5` 跨线占位）；Stanley 转向 + 侧倾/俯仰弹簧（68 / 10.8）；玩家避让（2.2 s 0.1 s 步预测、`calm`/`spread`/`dodge`/`react`）；再生（每帧 4 次、12 试、最小 100 m、跳位 >140 m 归零、`laneClear(half+8)`、距玩家 25 m）；灯态（刹车 `acc<-0.8 \|\| speed<0.3`、0.8 s 50 % 转向灯、`shaken` 双闪、警灯 `fract(t*1.75 + phase*0.61803)` 的 `step(0.45, fract(t*6))`）；公交 4 涂装 | 长跑 70 s（`temp/b23-soak.cjs`，日志 `temp/nyc-b23soak2.log`）：`placed=212` 恒定、`nan=0`、`blk=0`（从不进楼面矩形）；`conn` 峰值 47、`dl` 20–45、`yield` 0–11；`wait` 随 60 s 信号周期 4→127→25→95 起伏（左转等待 + 红灯排队），无死锁 |
| **绘制 `TrafficRender.as`**（D328） | 7 条 `DynMesh`：`_body`（3 槽/车：车体盒、车顶盖、厢货货箱或公交裙边）、`_glass`（`SHAPE_TAPER`）、`_busGlass`、`_under`、`_wheels`（`SHAPE_CYL_X` ×4：FL/FR/RL/RR）、`_hubs`（×4）、`_lamps`（无光照 8 槽/车 + 出租车顶灯 + 公交目的地牌 + 警灯 2 槽）；`BODY_SPECS` 尺寸与位置取参考；灯色常量经 `display(hex, k)` 走参考同款 `ACES(exposure 1.30)` + sRGB（R152），`refreshLampColours()` 按夜间 0..1 调 18 个颜色 | 白天街面 `temp/b23f-crop.png`（近车车体 / 玻璃塔 / 车顶盖 / 前灯箱）、俯视 `temp/b23h-c2.png`（车身 + 座舱 + 车顶三段可读）、夜间正面 `temp/b23n-crop.png`（头灯亮）、夜间背面 `temp/b23r-crop.png`（尾灯红点） |
| **接入 `NycM36`** | `_traffic = new Traffic(d, _city.signalNodes)`；每帧 `setFocus(ct.x, ct.z)`（相机注视点）+ `setCamera(cp.x, cp.y, cp.z, ct.x, ct.y, ct.z, 55°, asp)`（`asp = stageWidth / stageHeight`，不读 `Camera.fov`——基类无该字段）；日志 `200 cars + 12 buses` | `NycM36 city: … 200 cars + 12 buses, 1260 pedestrians, …` |
| **驾驶模式仍可用** | `V`：`beginDrive` 从池中摘出最近在跑的车（日志 `drive mode on (car #2 at x=-3 z=241, W/S throttle, A/D steer, V releases)`），`endDrive` 放回最近车道（`drive mode off at x=-3 z=242 heading 0 deg, 34 km/h`），池恢复 212 | `temp/b23v-run.txt`；`hitTraffic` 有向盒重叠停住 |
| **明确不做 / 登记 §4** | **动态灯**（参考 96 盏头灯 SpotLight + 28 高速 + 6 警灯 PointLight）→ 只做自发光灯箱；**车-车 / 车-人 SAT 刚体接触**、推挤 / 打转 / 撞车双闪计时；**放样车身**（~45 截面）、livery 贴花、轮辐、座舱内饰、车牌 `7Y48`；**90 m proxy LOD**、接触阴影平面、火花；**高速车流**（滨河高速，本 fixture 没有）；行人钩子 `pedestrianOn`/`pedsOut` 暂 stub `false`（批次 24） | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.14（D326–D329） |

回归：原生构建 24.5 s（仅 2 条既有 `-Wreturn-type` 警告）→ `signals: 218 intersections, 385 masts`、
`64 materials mirrored`、`76 materials native`、`200 cars + 12 buses`、无着色器/常量错误；`calls=0 tris=0`
仍为 HUD 未填（既有）；web 构建 **12.16 MB**（61.5 s）、`verify-web --only nyc-m36 --shots` PASS
（23 行、0 error、1258×702、3.6 s、226 KB 截图，画面可见黄色出租车与灰色轿车）；
`temp/regress-b17.cjs scene-m20 shadow-m13 instancing-m40` 3/3 ok。

### 第二十四批：行人系统 —— 480 人按参考 `pedestrian-system.js` / `pedestrians.js` / `ragdoll.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 24。参考源码 `temp/refnew/slop/js/pedestrian-system.js`（全程）、
`pedestrians.js`（15 骨骼 / `personAppearance` / `PersonRig` 步态与起身）、`ragdoll.js`（17 点 PBD）、
`pedestrian-routes.js`（人行道折线路径 / 过街 / 让车）、`traffic.js`（`pedestrianOn` / `pedsOut` /
`fallenGap` / `gatherMovers` / `feelFallen`）。**常量与行为照参考**：`NUM_PEDS 480` / `PED_BASE 340` /
`PED_RADIUS 320` / `NEAR_RADIUS 350` / `PED_SPAWN_DISTANCE 150`、每帧 6 个生成预算、`HOTSPOTS`、
`GAIT_*` / `IDLE_*` 表逐字、`RAGDOLL_POINTS` 17 点（`MASS` / `RADIUS` / `RIGID` / `RANGE` / `JOINT_*`）、
`RISE_BLEND 0.4` / `PRONE_RISE 1.78 s` / `SUPINE_RISE 2.65 s`；过街信号走 `CitySignals.walkSignal`
（`side >= 2` 横过大道用横街相位，`side < 2` 用大道相位）。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **导航 `PedNav.as`**（设计 D330） | 把 fixture 栅格化成 **2 m 栅格**（`CELL 2`；`_bld` 建筑矩形 + `_blk` 街区序号 + 公园环，`pointInRing` 逐环）；高度 `sidewalkY 0.15` / `parkY 0.19` / `roadY 0.012`；API `blockAt/blockedAt/parkAt/onSidewalk/walkable/groundAt/blockRing` —— 参考直接查 `city-config` 多边形表，我们的 fixture 没有该表 | 栅格 = `windowX0..windowZ1` 外扩一列/一行：`901 × 1226` 格，两张 `Vector.<int>`（`_bld` / `_blk`）一次构建，点查询 O(1) |
| **人体 `PedRig.as`**（D332） | 2775 行 port：15 骨、`bindJoints`、`THIGH/SHIN 0.42` / `ANKLE_H 0.08` / `HIP_X 0.09` / `UPPER_ARM 0.3` / `FOREARM 0.255` / `PELVIS_Y 0.96` / `HIP_Y 0.92` / `STRIDE 34`；`GAIT_*` / `IDLE_*` 表逐字；足部 IK 两步循环、骨盆起伏 / 偏航 / 侧倾、摆臂、跑 / 冲刺、转身、待机重心转移；空中段（`airBlend` / 落地缓冲）全量移植；`ragdollPoints/ragdollBind/fromRagdoll/blendPose/rise`；`personAppearance` 把 8 个颜色按 `sqrt(linear)` 打包成 1 个 float + `hemY/bareBelow/code/flags` 写进 `pose[120..131]`（`STRIDE = 34`：30 vec4 骨 + 3 vec4 外观 + 1 vec4 种子） | 与 `Ragdoll.as` 的 17 点索引交叉核对一致；`PRONE_RISE` / `SUPINE_RISE` 以 Object 表给出 `duration/forward` |
| **绘制 `PedRender.as`**（D331） | 参考 `PersonCrowd` 是 TSL 蒙皮网格（WebGPU 存储缓冲 34 vec4/人），本通道无法跑节点图 ⇒ **每骨盒体 + 每实例四元数**：`CityNative` 新增 **`VS_INSTANCED_COLOR_ROT`**（`iColor` @5、**`iRot` @6**，`cross` 公式旋转点与法线），`CityNativeSet.mirror(..., rot)`、`CityNative.addTree` 按 `iRot` 属性自动选变体；`DynMesh` 新增 `iRot` 流与 `partAt(slot, c, s, q)`（`boxAt` 写恒等四元数）。**两级 LOD**：近 16 部件（髋 / 躯干 / 头 / 发 / 上臂×2 / 前臂×2 / 手×2 / 大腿×2 / 小腿×2 / 鞋×2），远 6 部件（躯干 / 头 / 整腿×2 / 整臂×2），30 m 切换；颜色按 `personAppearance` 的 `code` 解：TEE 前臂露肤、短裤小腿露肤、发色 / 鞋色独立 | 街景实拍 `temp/b24d-crop.png`（肤色 / 发色 / 上衣 / 长裤 / 鞋、迈步分腿、摆臂）；`temp/b24g-crop.png`（大道人行道两端行人 + 远处人流）；原生 `72 materials native (lit + unlit)`，无着色器错误 |
| **软体 `Ragdoll.as`**（D333） | 1134 行 port：`HIP_L 0 … TOE_R 16 / COUNT 17`；`MASS/RADIUS/RIGID/RANGE/JOINT_*` 表与限位逐字（脊柱 ±0.35/0.45、膝 2.0/0.85、肘 -2.27/-0.36、踝 -0.18/1.47/-0.3）；`SUBSTEP 1/120` / `ITERATIONS 4` / 摩擦 0.7・0.45 / 恢复 0.15 / 刚度 0.5 / 阻尼 2.5・9 / `TONE 14` / `SOFT_STIFFNESS 1600` / `SOFT_DAMPING 45` / `MAX_MUSCLE_TURN 0.2`；`start/kick/pelvisX/pelvisZ/prone/wake/step(dt, nav, movers)/touches/covered`；地面用 `nav.groundAt`（路缘台阶），车辆碰撞用 `PedMover` + `VehShape`；`contact` 是 `Vector.<int>`，代替 `.includes(2)` 走 17 元扫描 | 长跑日志 `temp/nyc-b24e.log`（临时 DBG：驾驶模式全油门撞人）：`fallen=0 → 1`（f=600 第一次撞倒）→ 原地躺 ~7 s（f=600–1020）→ f=1080 起身 `fallen=0`，随后再次被撞；期间车辆按 `fallenGap` 减速到 0（f=720 `spd=8`、f=750 `spd=0`） |
| **体型代理 `VehShape.as` / `PedMover.as`**（D333） | `VehShape` 用 `TrafficRender.MODELS`（`BODY_SPECS`）的 `zf/zr/hw/roof/wz/wx/wr` 建盒（`reach/zFront/zRear/xHalf/top` + `halfAt/frontAt/rearAt/topAt/bottomAt/normalAt/inside/underWheel`），替代参考的 8 cm 高度场采样；`PedMover` 是 `ragdoll.js` mover 记录 + `static` 自由函数（`local/world/velocity/pushOut`，面选 0 顶 / 1 前 / 2 后 / 3 +x / 4 −x，roll+pitch 先还原再重做）与 `static var wheelHit` | `TrafficRender.shapeFor(kind)` 按车型缓存 |
| **路径 `PedRoutes.as`** | 700 行 port：`along(edge)`（两侧内缩 1.7 / 2.8 m）、`across(node)`（仅信号路口；大道 `[sign·0.75]`、横街 `[-0.75, 0.75]`、长 `half·2 + 4`）、`links(track, dir)`（32 m 连接上限、0.2 横向阈值、20 m 弧长上限、路缘圆角）、`next(track, dir, goalX, goalZ)`（目标加权 + 随机 `0.7`、掉头惩罚 2）、`ports(n)`、`trailPush`、`clear/ringDist/cornerClear/detour`（直线偏移探针 0.6/±1.2 → 9 列 × 0.6 m DP 条带）、`twin/share` | `penaltyOwner` 可调用对象在 AS3 子集不可表示 ⇒ `next()` 只收 4 个参数；队列罚分由 `Crowd.nextPath()` 自己用 `routes.links()` 复算 |
| **行为 `Crowd.as`**（2078 行，重写） | 全程 port `pedestrian-system.js`：焦点圆 `pedRange`（340 基础 / 320 半径 / 350 近场）、每帧 6 个生成、`crowdDensity` + `HOTSPOTS` 权重表、每索引状态由 `Ped` 字段表派生、5 m 空间哈希（`gridHead/gridNext`）、人行道 `walkers` / 路缘 `curb` 队列、信号过街（`mayCross` + `walkDelay`）、避让车辆（`shift` 偏移 / `blocked` / `steerRoom` / `steerCap`）、避让玩家（`avoidPlayer` 的 0.12 s 预测步）、排队 / 换道 / 目标（`goalX/goalZ/goalTime` 120–300 s）、交谈（2 m 格 9 邻域、同街区、15 % 起 6–12 s、冷却 30–90 s）、被撞 `struck` → `knockDown` → `updateFall`（ragdoll `step` + `fromRagdoll`）→ `startRise`（`rise` 表 + `blendPose` 0.4 s）、`fallen` 列表、`PedRender.begin/add/end` | 原生 512 帧采样：`p50 17.0 p95 17.0 p99 18–20 over17ms 7–22 / 512`、`gcshare 0–0.2 %`、`rss 689–708 MB`；`NycM36 city: … 200 cars + 12 buses, 480 pedestrians` |
| **交通接线 `Traffic.as` / `TrafficTypes.as`**（D334） | `TRoadNode` 新增 `walkers` / `curb`（Crowd 构造时挂上）；`Traffic` 新增 `walkOn(side)`（`_aveWalk` / `_stWalk` 由 `CitySignals.walkSignal(_clock, ave/st)` 每帧写）、`mayCross(ped)`（信号 + `n.crossing[side]` + `approach[side]` 逐占位 `canStop(..., true)`）、**`pedestrianOn`**（`toGo + 2.6 / slow > t0 && toGo - 2.6 / fast < t1`，`avoidUntil` 判慢速）、**`pedsOut`**、**`fallenGap`**（`LOOKAHEAD` 内同向前方 1.1 m 宽的倒地行人 → `brake`）、`gatherMovers(dt)`（玩家出租车 + 80 m 内所有车 → `PedMover`）、`feelFallen()`（只把沿车向冲量 `along` 加到 `_driveV`）、`crowd` 字段与宿主访问器（`net/edgesNear/signalsNear/visibleAt/nearViewAt/focusX/focusZ/hasView/lastJump/player*` / `activeMode` / `_lastJump`）；`accelerate` 里接入 `fallenGap` 刹车 | 旧 `pedestrianOn` / `pedsOut` stub `false` 去掉；日志 `MOVER_RADIUS 80` |
| **接入 `NycM36`** | `_crowd = new Crowd(d, _traffic)`（构造时挂到 `Traffic.crowd`，`_crowd.root` 进 `_scene`）；宿主契约每帧读 `_traffic`，`_traffic.update(dt)` 先于 `_crowd.update(dt)`；`density` 滑块映射为 `pedTarget × density`（唯一行为改动） | 原生与 web 都能跑；web `verify-web --only nyc-m36 --shots` PASS（23 行、1258×702、3.8 s、226 KB，59.5 fps） |
| **明确不做 / 登记 §4** | 放样人体几何（`TORSO/LEG/ARM/HAND/HEAD` 环带 → 每骨盒体）、性别 / 发型 morph 与长发壳、手指 / 拇指、袖口与裤脚裁线、行人影子（`maskShadowNode` 无通道）、碰撞报告监听（参考用于火花，无 consumer）、驾驶撞击回弹只算沿车向（无侧向速度 / 悬挂）、建筑钢性碰撞体（本 app 无 collider） | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.15（D330–D334） |

回归：原生构建（2 条既有 `-Wreturn-type` 警告）→ `signals: 218 intersections, 385 masts (2 heads)`、
`64 materials mirrored`、`72 materials native (lit + unlit)`、`200 cars + 12 buses, 480 pedestrians`，
无着色器 / 常量错误；`ASC_FRAME_STATS=1` 512 帧：`p50 17 p95 17 p99 18–20 over17ms 7–22`；
web 构建 **12.74 MB**（66.7 s）、`verify-web --only nyc-m36 --shots` PASS（1258×702、3.8 s、226 KB）；
`temp/regress-b17.cjs scene-m20 shadow-m13 instancing-m40` 3/3 ok。

## 键位
第二十五批起是参考 `main.js` 的键位表。

| 键 | 作用 |
|---|---|
| `1` `2` `3` `4` | 玩家模式：行人 / 出租 / 单车 / 直升机 |
| `5` `6` `7` | 跟随相机：3rd-Person Chase / Low-Angle Action / First-Person Cockpit |
| `8` `9` `0` | 场景相机：5th Ave & Empire State / Times Square / 42nd St · Chrysler & GCT |
| `V`（`Shift+V`） | 轮换全部 11 个相机预设（反向） |
| `W A S D`（方向键） | 移动；`Space` / `E` 跳（直升机升），`Q` / `C` 降 |
| `Shift+1`..`9` | 传送到 9 个 `TELEPORT_LOCATIONS`（ESB / Times Sq / Chrysler / GCT / Bryant Park / Flatiron / Central Park / Manhattanhenge / 1 WTC） |
| `[` `]` | 时刻 −/+ 1 h（0–24） |
| `N` | 切合成环境声（与 `S` 同效） |
| `B` | 鸣笛（声音事件归 27 批，当前只写日志） |
| `P` | 循环 4 个光照预设（golden 19:50 → midday 12:57 → twilight 20:55 → midnight 23:00，2 s 过渡；与面板 CLOCK 行四个按钮等价，任一时间调整退出预设） |
| `G` | 切原生阴影（**默认开**，`NycPanelState.shadows = true`） |
| `R` | 切湿路平面反射（默认开） |
| `L` | 发光强度 |
| `H` | 隐藏 / 显示 HUD（只留右上角眼睛按钮；`NycHud.setHudShown`） |
| `S` / `N` | 城市音效系统（`CityAudio`，**默认关**；无声卡时日志写明并复位；`N` 与 `S` 同义） |
| `T` | 循环色调映射算子（ACES / AgX / Neutral / Reinhard / Cineon / Linear） |
| `M` | 全屏地图开 / 关（打开时地图接管键盘：A–Z / 0–9 / 空格 / 退格键入搜索框，`Esc` 或搜索框为空时 `M` 关闭；参考 `nyc-map.js:542-546`） |
| `B` | 鸣笛（当前玩家实体；0.6 s 冷却；全屏地图打开时 `B` 是搜索框字母，不鸣笛） |
| 鼠标拖拽 / 滚轮 | orbit（偏航 0.0065 rad/px、俯仰夹 −0.32..0.68）/ zoom 0.45..2.4（拖动后 4 s 自动回中）；指针在面板 / HUD 面板 / 小地图卡 / 全屏地图上时不转相机（`NycM36.pointerBlocked`） |
| 鼠标点击 HUD | 顶栏四个时间按钮 → 光照预设；Teleport → 9 处传送 popover；Map → 全屏地图；喇叭 → 环境声；眼睛 → 隐藏 HUD；下中模式块 4 键；右下 `‹ 相机名 ›` 轮换，点相机名弹 11 机位 popover；点小地图卡打开全屏地图；全屏地图内点击传送（并设 GPS 路线）、拖动平移、滚轮缩放、`+ - C F` 四键 |

### 第二十六批：HUD / 小地图 / 全屏地图 —— 按参考 `index.html` + `css/style.css` + `nyc-map.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 26。参考源码：`index.html`（HUD 元素清单）、`css/style.css:5-41`（设计令牌：
`--glass rgba(18,19,22,0.62)`、`--taxi #ffc21a`、`--sign-green #0b6a46`、`--text #f6f5f2`、圆角 6/12/16/18、
边 `rgba(255,255,255,0.09)`）、`nyc-map.js`（1277 行：`FONT`、`MIN_ZOOM 0.015`、`MAX_ZOOM 3.0`、
`RADAR_SCALE 0.32`、`GRID_BEARING 29.02`、`MAP` 调色板、288×184 小地图卡、全屏模态、比例尺、罗盘、搜索、
`getLocationLabel`）、`main.js` 的 HUD 行为（fps 0.25 s 窗口、传送 popover 9 项、按键提示随模式换、模式切换
滑动黄标、右下速度表 mph / 高度 ft / 速度条、相机 popover Follow 3 / Scenic 8）。旧的 6 行文本 HUD、
速度表 TextField、172 px fixture 平面图（`buildHud / hudString / updateSpeedo / buildMinimap / updateMinimap /
fillSpan / fillWorld`）以及 kit 的 `Stats` 角落小条整段退役（`NycM36.showStats() → false`，fps 归品牌面板）。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **`NycPlaces.as`**（339 行） | 地点索引：9 个地标锚点（`LM_NAMES/LM_SUBS/LM_X/LM_Z`，与 `TELEPORT_*` 同坐标）、`windowX0/Z0/X1/Z1`、`label(x,z)`（地标 < 80 m → `<地标> · <大道> & <街>`；Central Park → `Central Park · near <街>`；否则 160 m 内最近交叉口 `<大道> & <街>`，兜底 `New York City`）、`roads()` 47 条（15 大道 + 32 横街，含 `a/b/minX/maxX/minZ/maxZ`）、`matchRoads(q)`、`matchLandmark(q)`、`clampToMap`、`inCentralPark`、`streetLabel / nearestAvenue / nearestStreet / pointInRing` | HUD 街牌与地图搜索的唯一文本源 |
| **`NycMap.as`**（1711 行） | 小地图卡（底 20 左 20，288×184，圆角 18、`#0a1118`、N / M 药丸、`#1c2128` 街区、`#19301f` 公园、三档楼体 `#242a32/#2b323c/#343c48`、`#3a434f` 道路、路线、航点、9 个地标圆点、FOV 锥（预烤 128 px 楔形位图，alpha 0.3→0）、玩家箭头；缓存 `BitmapData 1152×736`，越界 12 % / 8 px 才重建）+ 全屏模态（缩放 0.015–3 px/m、拖动平移、点击传送 + GPS 路线、滚轮按指针锚定 ×1.18、`+ - C F` 四键、标题、搜索框（实时高亮匹配道路 + 框选地标）、`You are at …`、`47 streets · 354 blocks`、比例尺、罗盘 −29.02°） | `isOpen / waypoint / onTeleport / onOpenChange / hudVisible / blocksPointer / keyChar / hasQuery / playerLabel` |
| **`NycHud.as`**（2214 行） | 左上品牌（黄圆 `NY` + `Slop New York` + `asaot3d · native · <fps> fps`，fps 0.25 s 窗口，≥50 绿 / ≥30 黄 / 其余红）+ 右上工具条（Golden Hour / Midday / Blue Hour / Night 四键、活动项白药丸；Teleport + chevron 与 9 项 popover：名称 + 副题；Map `M`；喇叭；眼睛）+ 左下街牌（`places.label()` 0.25 s 采样，跟随相机取实体 x/z、场景相机取 `Cameras.currentX/Z`；`·` 前为大写地标行，后为绿色街名牌：圆角 6、`#0b6a46`、内描边 1.5 px、白字 15 px；`near ` 显示 `NEAR` 前缀；仅字符串变时重排）+ 下中按键提示（随 `ctl.activeMode` 4 套）+ 模式块（Walk/Drive/Cycle/Fly + `1`–`4`，黄色 `#ffc21a` 指示药丸 0.45 s `cubic-bezier(0.22,1,0.36,1)` 滑动）+ 右下速度表（模式大写标签、直升机 `Alt n ft`、42 px mph、4 px 速度条 0.25 s 线性平滑，顶速 人 18 / 车 81 / 单车 43 / 直升机 116 mph；分隔线；相机行 `‹ 名称 V ›` + Follow 3 / Scenic 8 popover，活动项白底深字） | 所有块 `blocksPointer`（街牌与按键提示透明，如参考 `pointer-events:none`）；`setHudShown` 只留眼睛；`setFullMapOpen(true)` 关 popover 并吞掉点击 |
| **`NycM36` 接线** | 在 `onCityData` 里 `new NycPlaces(d)` → `new NycHud(this, _places)` → `new NycMap(d, _places, this)`（NycMap 最后 → 模态盖住 HUD 与面板）；`onOpenChange` 把面板根 `_ui.rootDisplay().visible` 随模态隐藏/恢复（`UiApp.pickAt` 跳过不可见 backing，面板输入随之关闭）；8 个 HUD 回调 → `selectMode / stepCamera / pickCamera / pickLightPreset / toggleSound / toggleHud / toggleFullMap / teleportTo`；地图点击 → `mapTeleport(x,z)`（`teleportActiveTo(x,z,π)` + `resetForTeleport` + `chase` 吸附 + 关模态）；`pointerBlocked(x,y)` 合并面板 / HUD / 地图三处；`handleKeys` 在地图打开时把 A–Z / 0–9 / 空格 / 退格喂 `_mapUI.keyChar`，`Esc` 或（搜索为空时）`M` 关闭；`updateFrame` 调 `_mapUI.refresh(dt,_ctl,_cam)` + `_hudUI.refresh(dt,_elapsed,_ctl,_cam,_msAvg,lightPreset,soundOn)`；`onViewportResize` 地图用全 stage、HUD 用 `w − NycPanelView.PANEL_W` | HUD 右侧两组排在 268 px 面板左侧，不再被面板压住 |
| **引擎侧（阶段五百零四，v0.4.486）** | `Stage_dispatchMouse` 原来把 `MouseEvent.buttonDown` 硬写成只在 `rightMouseDown` 为真，普通 `mouseDown` / 拖动中的 `mouseMove` 一律 false ⇒ `NycMap` 的平移 / 点击传送分支（门在 `e.buttonDown`）永远不进；改为 `rightMouseDown || ASC_mouse_down != 0`（该标志在同函数先于建事件更新：mouseDown → 1、mouseUp → 0），加 `unit: emit/MouseButtonDown` 3 条 pin | 实鼠标点击地图：`NycM36 map teleport (-888,-96.2) (mode car)` 出现、模态关闭 |
| **性能** | HUD 每帧只更新变化文本 / 重画变化 Shape；地图缓存按移动阈值重建；`DynMesh` 空批门不变 | 512 帧 `p50 17.0 p95 18.0 p99 20.0 over17ms 43`、`gcmax 0.00 gcshare 0.0 %`、`rss 788 MB`（批 25 为 723–748 MB：地图两张缓存位图 + 文本场；过 17 ms 帧 71–77 → 43） |
| **明确不做 / 登记 §4** | 无数据的图层（海岸线 / 码头 / 外区 / 地标地块 / 区域水印 / 中央公园草坪）、街名沿路标注（参考 2846 项锚点表无对应数据）、全屏地图地标短名标签、`+ - C F` 用文字键帽代替 SVG 图标、FOV 锥位图代替径向渐变、小地图圆角用角盖近似、平移夹在窗口半幅、字体 Segoe UI 代替 Inter、无 `backdrop-filter` 模糊 / 噪点 / 入场动画 / 悬停过渡、文字 alpha 预混色、省略号截断、未激活时间按钮保留标签、无 tooltip / focus 环、无响应式断点（web 1258 px 宽时右下两列略挤）、品牌行无 GitHub 链接、高度无千分位 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.17（D340–D344） |

验证：原生构建成功 → 截图 `temp/b26a.png`（街面全景 HUD：品牌 / 工具条 / 街牌 / 小地图 / 按键提示 / 模式块 / 速度表）、`b26b.png`（`M` 全屏地图）、`b26c.png`（地图内键入 `empire` → 框到 ESB，标题 `You are at Empire State Building · 5th Ave & 37th St`、比例尺 `100 m`）、`b26d.png`（Teleport popover 9 项）、`b26g.png`（点 Times Square → 街牌 `TIMES SQUARE / 7th Ave / 46th St`）、`b26h.png`（地图点击传送并关闭）、`b26j.png`（`H` 只留眼睛按钮）、`b26k.png`（点 Walk → 模式换行人、黄标滑到位、按键提示与标签换套）；web 13.08 MB / 71.3 s，`verify-web --only nyc-m36 --shots` PASS（22 行、1258×702、4.1 s、296 KB，HUD 在 WebGL2 画布上同样呈现）；`regress-b17` 3/3 ok。

### 第二十七批：音频 —— 按参考 `audio-system.js` / `audio-synthesis.js` / `audio-sources.js` / `audio-events.js` / `audio-acoustics.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 27。参考是一张 Web Audio 图：一次性合成噪声 / 排气 / 机械 / 旋翼 / 涡轮 / 棘轮 / 链条 / 警笛缓冲，
再以 **10 Hz 控制率**把最近的声源装进池 `{motors 8, sirens 2, events 8}`，逐声源做距离淡出、声像、3 射线遮挡 / 包围度与多普勒，
事件侧有脚步（每只脚半周期落地）、交谈（成对交替）、信号 WALK / tick、AI 喇叭（警告上升沿 + 堵车耐心）、碰撞（body / metal / debris）与风床。
**本引擎没有 `playbackRate`、没有滤波节点、没有逐采样自动化**：`flash.media` 的 `Sound` 是定长 PCM，通道只接受 `SoundTransform(volume, pan)`。
因此新音效层把参考**会变调 / 被控制波扫频**的一切**预烤**成固定缓冲（排气按 rpm 档位表、警笛 wail / yelp 两版、阵风已调制风床），
而**保留参考的控制率、池大小、范围、优先级、冷却与增益曲线**；无法复刻的（逐采样滤波扫频、多普勒、遮挡射线、包围度）如实进 §4，不伪造。
旧的 `CitySound.as`（单条 4 s 循环）整文件退役删除。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **`AudioSynth.as`**（1462 行） | 纯代码 PCM 合成库，22050 Hz float32，`new Sound()` + `loadPCMFromByteArray`，逐条懒建并缓存（`stats()` 报 `buffers / samples`）：白噪 2 s（双遍 LP 7000、rms 0.30）、排气循环 3 机型 × rpm 档位表（sedan 13 档 780–6600 / suv 12 档 710–6000 / bus 9 档 620–2900，20 个工作循环、`cycles×cylinders` 发火脉冲、rms 0.30 / 上限 0.9；参考的 4/6/6 缸与种子逐字）、机械 1200 rpm 缓冲（clatter + valve，rms 0.22 柴油 / 0.18 汽油，上限 0.85）、旋翼（16 转 @ 5.2 rev/s × 4 叶，rms 0.29）、涡轮 2 s（1580/1593 Hz 拍 + 3160/790 分音 + 噪声）、棘轮 / 链条（120/48 齿）、警笛 wail 5 s（0.2 Hz 扫描 ±425 Hz，1125 Hz 9 分音，HP 480 → peaking 1750 +3.5 dB → LP 4200，rms 0.09）/ yelp 1 s（3 Hz）、脚步 8、人声 6 声线 × 4 音节（0.57 + r·0.28 s）、喇叭 3（0.22/0.37/0.55 s）、碰撞 body / metal / debris 各 3、信号 tick 0.09 s / walk 0.5 s、风床 2 条 8 s 立体声（HP 80 + LP 1550 空气 + LP 480 隆隆 × 阵风包络 `0.38 + 0.54·clamp`，峰 0.35） | 首启用 38 缓冲 1.47 M 帧；实测 54 缓冲 1.68 M 帧 |
| **`CityAudio.as`**（1010 行） | `attach(ctl, traffic, crowd, nodes)` 装碰撞监听（`Traffic.onCollision` / `Crowd.onCollision`）；`update(dt, elapsed, cx,cy,cz, fx,fz, night)` 每帧累加、10 Hz 出 tick；池 `{8, 2, 8}` + 风床 2 = 28 通道（引擎上限 32）；**motor 槽 = 2 通道**（排气 / 链环或旋翼 + 机械 / 棘轮或涡轮）；范围 `ENGINE 180 / SIREN 220 / HORN 140 / STEP 22 / TALK 30 / SIGNAL 35`、淡出 = 参考 `clamp((range−d)/(range·0.3))` smoothstep；候选 = 4 个玩家实体（当前模式 1.0、其余 0.55）+ 车流按 `d/(1+0.07v)` 插入排序；排气 rpm = 6 档齿比锯齿（换挡回落，10 Hz 平滑 0.5）→ 对齐最近档位缓冲，档位变才重起该通道；机械层常驻；警笛 = 最近 2 辆警车（每车 `(t + i·1.7) mod 24 ≥ 19` 切 yelp、否则 wail）；人流脚步 = `(phase+offset)%1` 中途沿 wrap 判定（offset = foot·0.5，`speed > 0.2`，强度 0.65 / 0.4，变体 `hash(rig.seed)`），交谈 = 只由 `conversation['a']` 调度、双方站定 `< 0.15 m/s`、`0.3` 强度、轮换双方声线、停顿 `0.35 + (sin(seed·53 + seq·17.13)·0.5 + 0.5)·0.75`；信号 = `CitySignals.walkSignal(t, true)` 边沿后 0.12 s 出 walk 音或 3 连 tick；AI 喇叭 = `warning` 上升沿（距上次 > 2 s、优先级 0.85）或 `wait > 4 s` 耐心喇叭（0.55、冷却 18 + 15·variation s、全局 3 s）；碰撞 = body / metal / debris（+ 车撞喇叭）按碰撞点距离 / 声像；`honk(x,z,mode)` = `B` 键（0.6 s 冷却） | 25 s 运行 `pool 8/2/7 ticks=267 fires=195 step:172 talk:10 horn:9 tick:3 honk:1`；45 s 运行 `horn:11`、`buffers=47`；探针 `onImpact({kind:'vehicle', speed:9})` → `crashBody:1 crashHorn:1`（+ metal / debris） |
| **`Traffic` / `Crowd` 钩子** | `Traffic.onCollision`（玩家车 `hitTraffic` 时 `{kind:"vehicle", x, z, speed:_driveV}`）+ `Traffic.vehicles()`（音频读每车 x / speed / bus / bodyType / isPolice / warning / wait / index）；`Crowd.onCollision`（`knockDown` 首帧 `{kind:"pedestrian", x, z, speed:‖mover.v‖}`） | 对应参考 `controllerManager.setCollisionListener` + `trafficSystem.setCollisionListener` 的消费方 |
| **`NycM36` 接线** | `_sound:CityAudio`；`onCityData` 在 `_cam` 之后 `_sound.attach(_ctl, _traffic, _crowd, _city.signalNodes)`；`updateFrame` 每帧 `_sound.update(dt, _elapsed, camPos, look−cam, _city.night)`，开启时每 2 s 日志 `NycM36 audio …`；`B` → `_sound.honk(he.x, he.z, he.mode)`（日志 `NycM36 honk (mode car)`）；`applyPanel` 开启后日志带 `stats()`；无声卡 → `ambience off -- no audio device` 并复位复选框 | 日志 `ambience on (55%) CityAudio pool 0/0/0 … ms(build 119, tick 0, max 0, synth 0) AudioSynth buffers=2 samples=352800` |
| **性能** | 首次 tick 懒建 31 个缓冲 + 装载共 **101 ms**（一次性；稳态 tick 0–7 ms）；每 tick 分配少量 `SoundTransform`（GC 均值 0.23 ms / s） | 512 帧开声音 `p50 17.0 p95 18.0 p99 32.0 over17ms 58 gcmax 20 gcshare 1.1 % rss 676 MB`；关声音对照 `p50 17.0 p95 18.0 p99 20.0 over17ms 33 gcmax 11 gcshare 0.1 % rss 756 MB`（max 1723 vs 1848 均来自启动帧） |
| **明确不做 / 登记 §4** | 无 `playbackRate` ⇒ rpm 档位表最近邻切换（非连续变调，档位间可能有音色跳变）、无多普勒、无滤波节点 ⇒ 逐采样滤波 / 空气吸收 / 遮挡截止频率（`airCutoff`）不做、无 3 射线遮挡与包围度（只剩距离淡出 + 声像）、无 HRTF 声像、无 **堵车/警告之外** 的引擎 `load`（档位由速度推）与换挡瞬态、无 `localStorage` 持久化（默认关）、小设备档 `{6,1,5}` 未检测（固定 `{8,2,8}`）、信号 panel 相位共用 `_time`（不是宿主的 `_signalTime`，边沿判定等价）、所有 218 个路口都按大道相位出 walk 音（无数据区分横街）、脚步用实体 x/z 而非左右脚点、人声 6 声线代替 24 合成样本 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.18（D345–D348） |

验证：原生构建 EXIT 0（2 条既有警告，`355/413 sources reachable`）→ `NycM36 ambience on (55%) … AudioSynth buffers=2`；25 s 实跑 `temp/nyc-b27e.log`（`ticks=267 fires=195 step:172 talk:10 horn:9 tick:3 honk:1`，池 `8/2/7`，`ms(build 119, tick 0, max 96)`）、45 s 实跑 `temp/nyc-b27f.log`（`horn:11`、`buffers=47 samples=1,620,218`）、`temp/nyc-b27c.log`（50 步 3.7 s）；临时探针（已撤回）`temp/nyc-b27g.log`：`NycM36 probe crash` → `crashBody:1 crashHorn:1`（随后 `tick:3 talk:2`）；截图 `temp/b27e.png`（面板 `Ambience (S)` 勾选、音量 55 %）；web 13.24 MB / 72.6 s，`verify-web --only nyc-m36 --shots` PASS（22 行 / 1258×702 / 4.0 s / 296 KB；web 无音频后端不发声，与批 9 同口径）；`regress-b17` 3/3 ok。

### 第二十八批：全岛数据管线 + 岛层 + 分块剔除（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 28。目标是把场景从「1.8 × 2.5 km 中城窗口」扩到完整纽约：同一个
`tools/gen-nyc.cjs` 增加 `--full`，把参考的 `building-geodata.bin` / `tree-geodata` /
`subway-geodata` / `nyc-geodata.js` 全量写成一个二进制 fixture；`CityIsland.as` 把它铺在
CityBuilder 的中城层**之下**（一切都 ≤ y 0.13，路面在 0.15），并新增分块距离 + 视锥剔除。窗口内仍由
`CityBuilder` 负责（其沥青地面已缩到窗口矩形，岛层的陆地/水面只在窗口之外可见，无需裁剪）。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **`tools/gen-nyc.cjs --full`**（LF） | 新增 `writeIsland()`，输出 `assets/nyc/island.bin`（默认 `island.json` 改名）：magic `NYI1`，窗口 `x0,z0,x1,z1`，建筑 `h/y/shells[outer,holes]`，树 xz 对，地铁 xz 对，landRings（Manhattan / upperManhattan / 6 岛 / 5 区），2,691 街区外环，170 公园环，Central Park outline / lawns / water，69 码头，36 地标（x/z/w/d/h + ring），4 桥（a/mid/dir） | 37,352 栋（276,215 环点，丢 1 个 sliver）/ 70,680 树 / 530 地铁 / 39 陆地环 / 2,691 街区 / 170 公园 / 69 码头 / 36 地标 / 4 桥；`island.bin` **3.70 MB**（3,875,364 B，head `NYI1 -900 -1500 900 950 37352`）；`city.json` 不变（370,761 B） |
| **`CityIsland.as`**（884 行） | 水面 40 km × 40 km（`0x1b2e3a` / rough 0.28，`island-water`，y −0.18）；陆地 `addFlatPoly`（`0x35383b`，−0.04）；街区 0.13（人行道贴图）；公园 0.165（170 环）；Central Park outline 0.16 / lawns 0.17（`0xd7e2b2`）/ water 0.18（`0x2a4a58`）；码头 0.02；外岛建筑 2 km 单元 × 5 立面桶 + 屋顶（复用 `CityBuilder.extrudeShell/ccw/facadeStyle` 与 `city.facades / city.roofs`，跳过与窗口相交的 bbox）；外侧树 1 km 单元 × 3 叶种（静态合并，复用 `city.treeLeaves`，跳过窗口内）；外岛地铁口 394（井口 + 3 面绿框）；`load()` 经 `FileLoader(arraybuffer)` + `ByteArray(Endian.BIG_ENDIAN)` 直读 | **JSON 29.0 s → 二进制 1.9 s**（`ms(load 2038, build 740)`，web 878 / 830）；`CityIsland cells 23 buildings 33969 trees 67045 meshes 319`；`native materials 87`（窗口 77 + 2 地铁 + 3 立面/屋顶共享 + …）|
| **剔除 / LOD 预算** | 每格记录 XZ 包围盒；距离判 AABB（不是格心：2 km 格半对角 1.4 km 会让全曼哈顿永远「可见」）→ 建筑 **3200 m** / 树 **700 m**；再用 `projection × view` 的 6 个 Gribb-Hartmann 平面做 AABB（y 0..520）视锥剔除（旧 centre forward-dot 在街面仍留 35 个建筑格）；阴影投射 `BLD_SHADOW 0`（岛层不进阴影 pass）；每帧 `NycM36.updateFrame` 调 `update(ip.x, ip.z, ifx, ifz, camera)` | 街面可见 **45/319 → 46/319**（建筑 ~35 + 树 ~6 格）；512 帧 `p50 23.0 / p95 26 / p99 30 ms`（约 42 fps；对无岛层 19 ms） |
| **引擎修正（as3compiler 阶段五百零五，v0.4.487）** | `S3D_DRAWS_PER_FRAME` 1024 → **2048**（三 pass × 每 draw 两次常量上传）；`S3D_MAX_PROGRAMS` 96 → **256**（90 个 ShaderMaterial + 内部程序越过 96 后 LRU 每帧驱逐重编译 ⇒ p50 37 ms；再 +3 叶材质直接 `0x887a0006 DEVICE_HUNG`）；`d3d_hardware_adapter` 改为选 `DedicatedVideoMemory` 最大的 D3D12 适配器并打印（本机已先枚举到 RTX 4090 D） | 程序池 256 后 p50 37 → 23–24 ms；复用 `city.facades / roofs / treeLeaves` 让岛层只新增 2 个地铁材质（93 材质时挂设备 → 87 稳定）；单测 `stage3d/program-pool` ≥256、`stage3d/d3d-glue` ≥2048 全绿 |
| **视觉验证** | 街景 `temp/b28fin.png`（42 fps）、Auto-Director Aerial `temp/b28ag.png`（中城之外无缝延展的 3.4 万栋楼）、Central Park Oasis `temp/b28ae.png`（公园绿面 / 湖 / 草坪 / 远处的 5th Ave 楼群）、East River `temp/b28af.png`（前景水面 + 岸线 + 天际线）、web `temp/web-shots/nyc-m36.png`（39 fps） | 无 `device lost` / `constant regions exhausted`；web 17.03 MB / 79.0 s，`verify-web --only nyc-m36 --shots` PASS（25 行 / 1258×702 / 5.0 s / 297 KB；island `load 878 build 830`）；`regress-b17` 3/3 |
| **明确不做 / 登记 §4** | 11 个手工地标模型与 4 桥已在第二十九批完成；其余：Central Park 园路 / drives / paths / sites / 长椅 / 花池；码头棚屋与建筑；borough 道路 / 高速 / 标线 / 外岛街具（信号杆、路灯、消防栓、地铁完整 7 件套）；外岛建筑 2 km 单 LOD（参考 1 km + 店面 + party wall + 屋顶细节）；外岛树静态合并无 3 级 LOD / 树干；外岛格不投阴影（`BLD_SHADOW 0`）；地图尚无岛层数据图层（仍用批 26 的窗口底图） | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.19（D349–D354） |

验证：原生构建 EXIT 0（2 条既有警告）→ `[CityIsland] buildings 33969 in 23 cells (116 meshes), trees 67045 in 195 cells, subway +394, park rings 170`、`NycM36 island: CityIsland cells 23 buildings 33969 trees 67045 meshes 319 native materials 87 ms(load 2038, build 740)`；512 帧 `ASC_FRAME_STATS=1` `p50 23 p95 26 p99 30 max 1726 rss 1953 MB gcmax 69 gcshare 0.5 %`；web 17.03 MB / 79.0 s，`verify-web` PASS；`temp/regress-b17.cjs` 3/3。引擎改动在 as3compiler 阶段五百零五（`f237e7d`）。

### 第二十九批：Midtown 地标 + East River 桥 —— 11 个手工模型与 4 座桥按参考 `landmarks.js` / `boroughs.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 29。参考源码 `temp/refnew/slop/js/landmarks.js`（1071 行：
`buildLandmarks` / `fitToSite` / `bryantParkLawn` / 11 个 part-list 模型）与 `js/boroughs.js`
（`EAST_RIVER_BRIDGES` / `createBeamSet` / `buildDeck` / `buildCables` / `buildAnchorage` /
`buildSuspensionBridge` / `buildBrooklynBridge` / `buildQueensboroBridge`）+ `js/city-config.js` 的桥常量、
`js/nyc-geodata.js` 的 `GEO.landmarks` / `GEO.bridges`。本批只做静态几何与材质，不改交通 / 行人系统。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **`tools/gen-nyc.cjs`**（LF） | 新增 `str(s)`（u16 BE 长度 + UTF-8），36 条地标记录与 4 条桥记录尾部追加名称；布局注释同步 | `assets/nyc/island.bin` **3,876,162 B**（+798 B 名称）；buildings 37,352 / trees 70,680 / subway 530 / land 39 / blocks 2,691 / parks 170 / piers 69 / landmarks 36 / bridges 4 |
| **`CityLandmarks.as`**（1159 行，新） | 12 个保留矩形 `RESERVES` + `isReserved(x0,z0,x1,z1)`；`build(city, geo)` 按 `landmarks` 名称建 11 个模型：Empire State（443 m）/ Chrysler（319 m，7 层王冠 + 针）/ One Vanderbilt（427 m，5 退台 + Summit 鳍）/ Grand Central + Park Ave Viaduct + MetLife（并集场地 246 m）/ Bryant Park & NYPL（stretch 到街区柜 283.8×141.8，草坪 / 喷泉 / 旋转木马 / 柱廊 / 狮子）/ One Times Square（LED 广告牌复用 `city.billboards` 5 种）/ 30 Rock / Citigroup / Flatiron / Seagram（偏移 −14,0）/ One WTC（水平 1.27 / 高 541）；part 原语 box / cyl / sph / discz / wedge / prism / torus / billboard quad；`_addParts` 等价 `fitToSite`（height / horizontal / stretch / offset） | `[CityLandmarks] models 11 parts 227 meshes 26`；18 个 `MeshStandardMaterial` + 1 个信标 `MeshBasicMaterial`；模型 casts/receives shadow；广告牌 5 个材质与 city 共享 |
| **`CityBridges.as`**（877 行，新） | 4 座东河桥：Queensboro（悬臂，4 塔，1720 m / deckY 41 / 塔 107 / 宽 27）/ Williamsburg（悬索，2040 m / sideSpan 182 / 102 / 36）/ Manhattan（悬索，1700 m / 220 / 98 / 37）/ Brooklyn（哥特，1480 m / 284 / 84 / 26）；`shoreCrossing` 沿曼哈顿岸环求塔位；`createBeamSet.beam` 基向量（X 沿杆、Y a、Z b）逐字复现 `_beamX`（6 quad/杆）；`block` 走 `addBox`；桥面 `makeDeckProfile` 坡比 0.95/0.86/0.84 + 桁架 + 吊索 5 m + 项链灯 9 m + 四塔型 + 锚碇 + Brooklyn 斜拉索 / 中央步道 | `[CityBridges] east river bridges 4 parts 18303 meshes 13`；9 个材质（deck / pier / granite / lamp / necklace + 4 桥钢色）；`castShadow=false` |
| **`CityGeo.as`** | 新增 `addBeam(ax,ay,az,bx,by,bz,w,h)`：两点间定向盒（right = cross(+Y, dir)，h 沿 cross(dir, right)），退化长度跳过 | 858 行（+38） |
| **保留地隐藏与接线** | `CityBuilder` 五路（立面 / 屋顶细节 / 接触阴影 / 广告牌 / 冠顶）跳过 `isReserved` 的 17 栋调查楼壳；`CityIsland` `_buildBuildings` 跳过保留地（外区 2 栋）；`CityIsland.build` 在 `_buildSubway` 之后加 `CityLandmarks` + `CityBridges` 组 | 建筑三角形 55,860 → **55,477**；`CityIsland` buildings 33,969 → **33,967**；native materials 87 → **114**（+ 地标 18 + 桥 9）；碰撞仍走调查楼壳数据 |
| **`Cameras.as`** | Bryant Park 机位常量改用 NYPL 模型草坪实界（minX −277.5 / maxX −134.2 / minZ 26.8 / maxZ 140.2 / top 1.47），去掉批 25 的城市公园环 fallback；原 `0,V,V` 机位在公园小亭子里被近墙挡住，现在视线正常 | 570 行；参考公式 `(minX+18, top+1.7, lz+sway)` / `(maxX+260, 70, lz−60)` 不变 |
| **性能** | 静态合并（非实例化）：地标 26 meshes + 桥 13 meshes + 114 材质；`ASC_FRAME_STATS=1` 512 帧 | `p50 28 p95 29 p99 71 max 1675 rss 2183 MB gcmax 78 gcshare 0.5 %`（批 28 为 p50 23 / p99 30）；街景 36 fps、俯瞰 34 fps、河岸 42 fps；增量主要来自 18,303 根桥杆（无 LOD / 实例化） |
| **视觉验证** | 街景 `temp/b29fin.png`、5th Ave `temp/b29fa2.png`（NYPL 柱廊）、42nd St `temp/b29cg.png`、Bryant Park `temp/b29bp3.png`、Auto-Director Aerial `temp/b29dr2.png`（ESB / Chrysler / One Vanderbilt）、临时验证机位 `temp/b29qb2.png`（Queensboro）、`temp/b29lb2.png`（Manhattan / Brooklyn / Williamsburg + OWTC）、`temp/b29mid2.png`（Chrysler 王冠 / One Vanderbilt） | 临时机位改动已还原；web 17.23 MB / 77.4 s，`verify-web --only nyc-m36 --shots` PASS（27 行 / 1258×702 / 5.5 s / 297 KB）；`regress-b17` 14/15（`compute-m43` /Error/ 正则假红，exit 0） |
| **明确不做 / 登记 §4** | 外桥 GWB / Verrazzano、桥上交通 / 行人 / collider、地标专属 TSL 材质（纯色近似）、桥锚碇真实拱券 / 雕饰 / 灯柱实灯、桥与地标 LOD / 实例化；Central Park 园路、码头棚屋、borough 道路 / 高速 / 街具、外岛阴影 / 地图岛层仍留后续 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.20（D355–D360） |

验证：原生构建 EXIT 0（2 条既有警告）→ `[CityLandmarks] models 11 parts 227 meshes 26`、`[CityBridges] east river bridges 4 parts 18303 meshes 13`、`CityIsland … buildings 33967 … meshes 319 native materials 114 ms(load 2054, build 940)`；`ASC_FRAME_STATS=1` 512 帧 `p50 28 p95 29 p99 71 max 1675 rss 2183 MB`；web 17.23 MB / 77.4 s，`verify-web` PASS；`temp/regress-b17.cjs` 14/15（唯一红为 `compute-m43` 正则假红）。

### 第三十批：Central Park 细节 —— 园墙 / 草坪・水体 / 水库环道 / 园路 / 拱桥 / Mall・Bethesda / 岩石 / Belvedere / 广场（2026-12-29）

按 `docs/threejs-gap.md` §3/§4 的 Central Park 遗留项。参考源码 `temp/refnew/slop/js/city-grid.js`
（§7：CP 围栏 / 草坪 / 水体 / drives / Gapstow & Bow 桥 / Mall / Bethesda / 岩石 / Belvedere / Pulitzer & Columbus
Circle）与 `js/nyc-geodata.js` 的 `GEO.centralPark`。本批只做中央公园静态细节与地形高度，不改交通 / 行人系统。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **数据（`tools/gen-nyc.cjs` / `island.bin`）** | `centralPark` 段在 water 之后追加：`driveCount i32` + 每条 `{w f32, transverse i32, pts ring}`、`siteCount i32` + 每个 `{x,z,w,d,ang f32, name u16str}`；`CityIsland.load` 同步读取 | 217 条 drives（含 4 条 transverse）/ 15 个 sites；`island.bin` 3,876,162 → **3,887,095 B**（+10,933 B） |
| **新 `CityPark.as`**（564 行） | 10 个材质（wall 0x6e6a63 / base+meadow 复用 `CityTextures.park()` / path 0xb8afa0 / drive 0x2f333a / water 0x2a4a58 / marble 0xd2cbbd / statue 0x5c7a68 / gold 0xffc938 / rock 0x4c4e52）；地形：CP 轮廓抬高到 **1.05 m** 做 schist 台地（侧面墙 0.05..1.05），内缩 0.6 m 的 `base` 草坪顶 1.19，9 片 lawn 顶 1.21，一般水体 1.24；水库抬高（外扩 6 m 环道顶 1.56 + 侧壁，水面 1.58）；217 条 drives 铺平面四边形（普通 1.242 / transverse 1.257）；Gapstow（24 m, 5.2 m, archRise 2.25, wall）与 Bow（30 m, 4.8, 2.1, marble）用 9 段斜置石拱 + 桥面 + 栏杆 + 桥墩；Mall（18×0.16×390）+ Bethesda Terrace（48×2.2×16）/ 水池 / Angel 像；5 组 Manhattan Schist 半椭球岩 + 侧岩；Belvedere Castle（12×11×10 + 直径 6.4 塔）；Pulitzer 圆盘 + Sherman 金像；Columbus Circle 圆盘 + 柱 | `[CityPark] parts 985 meshes 10`；native materials 114 → **121**（CityIsland 旧 CP 3 材质移除 + CityPark 10 材质）；`CityIsland` 其余统计不变（buildings 33,967 / trees 67,045 / meshes 319） |
| **修正 / 实现要点** | `_offsetRing` 用 miter 内/外扩（CCW 规范化）；水库环道发现首版把 CW 水体环与 CCW 外扩环按索引配对 ⇒ 跨水库的巨型三角面 z-fight，改为同向环 + 环带四边形（`_trackStrip`）后消失；斜桥段用 `CityGeo.addBeam` 表示任意 Z 旋转箱体；CP 高度按参考层叠：台地 1.05 / 内草坪 1.19 / meadow 1.21 / drives 1.24 / 水 1.24 / 水库 1.56–1.58 | 水库 / 河岸 / Bethesda 实拍无 z-fight；`native materials` 仍在 256 程序池内，无设备丢失 |
| **视觉验证** | `temp/b30fin.png`（Central Park Oasis，新增 Gapstow 拱桥、园路、围栏台地、Pond）、`temp/b30m.png`（The Mall 轴线 → Bethesda Terrace）、`temp/b30be.png`（Bethesda 水池 / Angel 像 / Lake）、`temp/b30r3.png`（水库 + 6 m 环道 + loop drives）、`temp/b30bel.png`（Belvedere Castle / Vista Rock / 周边城市） | 临时验证机位（timesSquare / chryslerGCT / observatory / waterfront 四机位）已还原；CP 视点 37 fps |
| **性能** | 985 parts 合并为 10 个静态 mesh；512 帧 `ASC_FRAME_STATS=1` | `p50 28 p95 30 p99 74 max 1706 rss 2187 MB gcmax 83 gcshare 0.5 %`（批 29 p50 28 / p99 71）；`island ms(load 2093, build 952)` |
| **明确不做 / 登记 §4** | CP 长椅 / 路灯（`addBench/addLamp` / `lineBedEdges`）、Central Park woodland 树（street-details §7B1–B4 密集林）、岩石的十二面体雕刻 / 旋转细节、perimeter wall 纹理 / reservoir 内壁 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.21（D361–D366） |

验证：原生构建 EXIT 0（2 条既有警告）→ `[CityPark] parts 985 meshes 10`、`NycM36 island: CityIsland cells 23 buildings 33967 trees 67045 meshes 319 native materials 121 ms(load 2093, build 952)`；`ASC_FRAME_STATS=1` 512 帧 `p50 28 p95 30 p99 74 max 1706 rss 2187 MB`；web 17.28 MB / 73.5 s，`verify-web --only nyc-m36 --shots` PASS（28 行 / 1258×702 / 5.5 s / 298 KB）；`temp/regress-b17.cjs` 14/15（唯一红为 `compute-m43` 正则假红）。

### 第三十一批：外岛道路与街具 + 内容贴图（2026-12-29）

按 `docs/threejs-gap.md` §3/§4 的「外岛道路 / 街具」与「内容贴图」遗留项。参考源码
`temp/refnew/slop/js/boroughs.js`（`ZONE_LIST` 12 区程序化街网）、`city-grid.js`、`street-details.js`、
`traffic.js`、`controllers.js`（出租门贴 / NY 车牌）、`helicopter.js`、`bicycle.js`。先用
`temp/measure-outer.cjs` 实测 `boroughs.js` 的程序化街网：24 m 步进采样 **7,337 条 run / 5,248,820 点**（70 s），
按 250 m 建筑桶过滤后仍 16 run / 203 点且与真实楼群错位 ⇒ 外区程序化网格不搬，登记 §4。本批只移植
**真实曼哈顿大道 / 横街网格**（22 avenues / 132 streets，来自 `GEO.avenues / GEO.streets`），并为行人 / 车 /
自行车 / 直升机补上程序化内容贴图。

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **数据（`tools/gen-nyc.cjs` / `island.bin`）** | `writeIsland()` 在 bridges 段之后追加 `avenues`（`count i32`，每条 `x f32` + `segCount i32` + `{z0,z1,w f32, lanes,dir i32}`）与 `streets`（`count i32`，每条 `n i32` + `z f32` + `runCount i32` + `{x0,x1 f32, dir i32, w f32}`）；头部布局注释同步 | 22 条大道 / 132 条街；`assets/nyc/island.bin` 3,887,095 → **3,894,275 B**（+7,180 B）；已复制进 `apps/nyc-m36/assets/nyc/` |
| **`CityOuter.as`（525 行，新）** | **标线**：`addOuterStatic` 的 2 个静态 mesh（`outer-paint` 0xc8c2ad / `outer-paint-yellow` 0xc9a42e）——大道每 `b=1..lanes-1` 一条 0.14×3 m 白虚线每 9 m（偏移 `(b/lanes−0.5)·w·0.78`，距交叉 11 m / 窗口内跳过），双黄线 x±0.13..0.27 每 3.3 m，每街×大道路口 2 组人行横道（`ax±(1.4..5.5)`、`sz±2.2`）；y `PAINT_Y −0.018` / `YELLOW_Y −0.015`。**街具**：8 条 `DynMesh` 实例化批次装在一个 `Group` `outer-street`（`addOuterGroup`）——信号杆（对角 NE+SW 每路口 2 根，6.4 m 杆 / 路名牌 1.38×0.34 / WALK 盒 / 6.5 m 悬臂 / 6.22 m 转角 cobra / 大道灯箱 0.40×1.12×0.28 + 横街灯箱旋转 90° × 3 灯，`CAP_MASTS 3200`）、cobra 路灯（沿大道 38 m 交替，8.4 m 杆 + 2.3 m 臂 + 灯头 + 0.55×0.035×0.26 灯泡，`CAP_COBRAS 4000`）、铸铁球灯柱（沿横街 54 m 交替，3.7 m 柱 + 柱头 + 0.40³ 盒球，`CAP_POSTS 6000`）、消防栓（0.44×0.85×0.44 + 帽，`CAP_HYDRANTS 4000`）、USPS 邮箱（0.65×1.25×0.65，`CAP_MAILBOXES 2000`） | 日志 `[CityOuter] signals 1068 (2136 masts), cobras 2713, posts 4827, hydrants 2567, mailboxes 1287, paint quads 29362`；5 个街具材质 + 2 个标线材质；`CityIsland meshes 319`；`castShadow=receiveShadow=false` |
| **材质共享与夜景** | 灯泡 / 球灯共享 `City.lampBulb` / `City.pedGlobe` ⇒ `City.setNight` 一并点亮外层；信号镜片共享 `bulb` 材质 + 每实例 `colorAt`（大道绿 `(0.10,0.85,0.25)`、横街红 `(0.95,0.13,0.08)`、灭 `(0.03,0.04,0.05)`）；灯头黄 `0xe6a817`、杆 `0x3b4046`、消防栓 `0xb8241e`、邮箱 `0x183c7a`、路名牌 `CityTextures.streetBlade()` | 首版把街具合并进静态 `CityGeo`（`CELL 1500 / LIMIT 3400`）：**1,847,872 顶点 / 913,668 三角**、`CityIsland meshes 542`、p50 36 ms、rss 3102 MB；改实例化 + `LIMIT 1800` 后 319 mesh / p50 30–31 / rss 2304 MB |
| **`DynMesh.as`（429 行）** | 修根因：`emitGeometry` 的 `uv` 缓冲此前一直全 0，任何带 `map` 的 `DynMesh` 都只采一个纹素（门贴 / 车牌 / 涂装 / 公交牌 / 路名牌全平色）。现按每 quad 填 0..1 UV：u 沿 q0→q1、v 沿 q0→q3（投影，兼容 tapered / cylinder）；±X 面交换为 `u=1−v_old, v=u_old`，让外侧读者看到正向文字 | 路名牌 / 门贴 / 车牌 / 公交牌 / 机身字全部显示；未改任何 `DynMesh` 调用形态 |
| **`CityTextures.as`（1510 行）** | 8 个新程序化贴图：`pedCloth()`（64² 细布纹，近白 + 2 px 织格）、`carPaint()`（64² 金属微粒 + 清漆亮带，±1.5 %）、`carGlass()`（64² 斜向天空反光条）、`tireTread()`（64² 胎纹条）、`taxiDoor()`（256×128 黄底 + T&LC 圆徽 + NYC TAXI / 7Y48 MEDALLION / $3.00 INITIAL FARE）、`nyPlate()`（256×128 NY 黄底蓝头 + 7Y48）、`busDest()`（256×64 黑底琥珀 LED M15 CITY HALL）、`heliDecal()`（256×64 深蓝 + 金条 + 白 N360NY） | 首版 `carPaint` ±10 % 棋盘在 4.5 m 车侧出现横向罗纹、`pedCloth` ±12 % 4 px 织纹出现灯芯绒横条；降到 ±1.5 % / 2 px 后消失（`b31texheli2.png`） |
| **渲染接线** | `PedRender`：`ped-cloth` 材质加 `pedCloth()`；`TrafficRender`：`car-paint` / `car-glass-mat` / `car-wheel-mat` 加 `carPaint()` / `carGlass()` / `tireTread()`，新增 `_busSign`（12 槽 `MeshBasicMaterial` + `busDest()`，从 `_lamps` 拆出）；`PlayerRender`：`player-body-mat` / `player-glass-mat` / `player-wheel-mat` 加三张贴图，新增 `_door`（2 槽 `taxiDoor()`，门中心 `(T_HW+0.003, 0.30+slabH·0.5, 0.22)`、0.006×0.28×0.72，±X 各一）、`_plate`（2 槽 `nyPlate()`，前 y 0.485 / 后 y 0.772，0.34×0.15×0.012）、`_heliDecal`（2 槽 `heliDecal()`，客舱两侧 x±1.166、0.012×0.34×1.45） | native materials 121 → **132**（+ CityOuter 7 + 内容贴图 4）；`PedRender` / `TrafficRender` / `PlayerRender` 均在同一批次内提交，空批仍隐藏 |
| **性能** | 512 帧 `ASC_FRAME_STATS=1`；new textures 每张 64²–256×128，CPU 生成一次 | `p50 30–31 p95 32 p99 34–76 max 120–1747 rss 2285–2304 MB gcmax 1–80 gcshare 0–0.4 %`（批 30 p50 28 / rss 2187；增量 ≈ +2–3 ms / +100 MB）；`island ms(load 2145, build 996)`；街景 33 fps |
| **视觉验证** | `temp/b31final.png`（默认追尾：后牌 7Y48 在 HUD 下可见）、`temp/b31texact2.png`（Low-Angle Action：车门 T&LC 贴花正向完整）、`temp/b31texheli2.png`（Fly + Action：客舱两侧 N360NY 涂装带）、`temp/b31texwalk2.png`（Walk + Action：行人外观，已按最终布纹降噪版复核）、`temp/b31a.png` / `temp/b31h2–h4.png`（外岛标线 / 信号 / 路灯俯瞰） | 临时改 `Cameras.as` 机位的调试改动已 `git checkout` 还原；web 17.35 MB / 81.6 s，`verify-web --only nyc-m36 --shots` PASS（28 行 / 1258×702 / 7.7 s / 318 KB）；`regress-b17` 14/15（`compute-m43` 正则假红，exit 0） |
| **明确不做 / 登记 §4** | 外区程序化街网（`boroughs.js ZONE_LIST` 12 区 5.25 M 采样点）、FDR / West Side Hwy 高速、桥上交通 / 行人；外岛信号镜片静态（大道恒绿 / 横街恒红，时钟 `ShaderMaterial` 无实例化顶点阶段）、铸铁球灯用盒代替 `addDome`、`outer-street` 组无距离 / 视锥剔除、标线 `addOuterStatic` 不剔除、外岛路灯无灯池；公交目的地牌统一 `M15 CITY HALL`（非分线路 / 分 livery 图集）、贴花仍是平面薄盒（无放样曲面贴合）、nozzle / AI 车未加车牌 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.22（D367–D371） |

验证：原生构建 EXIT 0（2 条既有警告）→ `[CityOuter] signals 1068 (2136 masts), cobras 2713, posts 4827, hydrants 2567, mailboxes 1287, paint quads 29362`、`NycM36 island: CityIsland cells 23 buildings 33967 trees 67045 meshes 319 native materials 132 ms(load 2145, build 996)`；`ASC_FRAME_STATS=1` 512 帧 `p50 30–31 p95 32 p99 34–76 rss 2285–2304 MB`；web 17.35 MB / 81.6 s，`verify-web` PASS；`temp/regress-b17.cjs` 14/15（唯一红为 `compute-m43` 正则假红）。

### 第三十二批：性能修复 —— D3D12 热路径 + 反射镜面预算（2026-12-29）

用户反馈 `nyc-m36`（native D3D12）帧率无法稳定 60：基线 512 帧 `p50 30–31 / 27–29 fps`。先分段剖分：
`s3d_wait_slot` 等待 0 ms（非 GPU 背压）；AS3 帧内 update base 1.4 / shadow 7.9 / probe 0 / sync 0.4 /
refl 5.5 ms，主 pass 4.8 ms；C 侧 `drain 1947 ms / vb 4567` ⇒ 每帧 7.6 个动态顶点流上传缓冲被新建 +
延迟释放。引擎与本 app 两侧修根因（全部临时插桩已清除）：

| 项 | 内容 | 实测 / 结果 |
|---|---|---|
| **D3D12 动态上传环槽** | `stage3d_d3d.cc` 的 `S3DVBEntry` / `S3DIBEntry` 记 `unsigned slot`；serial 变化且本槽条目属于当前 `c->slot` 时原地复用同一 UPLOAD buffer；首次 bind 在 `Context3D_submit_ex`、batch 打开之前 ⇒ 命中路径无条件 `pending = 1`。**DEVICE_HUNG 根因**：复用前必须等那一次提交的精确 fence（`SetEventOnCompletion(e->fence, c->fenceEvent)`），只等槽位最新 fence / 不等会让 CPU 覆写 GPU 仍在读的映射内存 ⇒ `0x887a0006` | `s3d_stats` 每帧动态 buffer 新建 / 延迟释放归位；28 s 运行无 `device lost`；永久修复见 `patch-perf-exactwait` 口径（引擎阶段五百零六） |
| **uniform / 流缓存** | `S3DNativeProg.varIdx[2][S3D_MAX_NRV]` O(1) 槽位查找；生成 C 的 `AsShaderUCacheEntry` open-addressed 表（`NativeProgram3D.uTag` 单调 id + 程序指针 + 名称，8192 槽）；`S3D_VBC_SLOTS` 2048→16384、`S3D_IBC_SLOTS` 512→4096；连续流 `memcpy` 去交错快径；`words == NULL` 解绑；seam `NativeShaderRenderer._boundMask` 解绑上一 mesh 实例流残留 | `p50 31 → 22 ms`（uniform / 查找热路径），然后叠加反射预算与流缓存稳定到 60 fps 门槛 |
| **反射镜面预算（`CityReflection._skipInReflection`）** | 镜像 walk 保留天空 / 建筑（城市 + 岛层楼群・屋顶・地标・陆海）/ 底商 / 雨棚 / 水塔 / 消防梯 / 广告牌 / 建筑冠 / 车流 / 人群 / 玩家；隐藏地面层与街道小件（标线 / 人行道 / 路缘 / 井盖 / 接触阴影 / 信号 / 灯池 / cobra / 球灯 / 地铁口 / 热狗车 / 邮箱 / 蒸汽筒 / 树池・篦子 / 树干 / 叶簇 / 地面 / god ray）、整组 `bridges` / `outer-street` / `park`、岛层 `island-trees*` / `island-piers*` / `island-subway-*` / `island-parks*` / `island-sidewalks*` / `outer-paint*`；渲染后立即恢复。**不是静默降级**：主 pass 完整绘制全部对象，登记于 `threejs-gap.md` §4 | 反射 pass `~13 ms → ~1 ms`；draws 309,194 → 188,438 / 600 帧（轮一）→ 239,064 / 600 帧（恢复建筑 / 车流 / 人群 / 玩家 / 岛层楼群后）；1/4 与 1/2 镜像 RT 分辨率实测无收益（非填充率受限），不采用降分辨率 |
| **收尾验证** | 原生重建 `EXIT 0`（清除全部临时插桩后）；28 s 运行第二窗口 `ASC_FRAME_STATS=1`；web 重编 + `verify-web --only nyc-m36 --shots` | 原生：`FRAME n=512 p50=17.00 p95=17.00 p99=18.00 max=107.00 over17ms=8 | gcmax=0.00 gcavg=0.00 | rss=2314MB`，HUD `60 fps`，`s3d_stats(d3d): 23.0s 1200 frames (52.2 fps，含 3 s 加载) 495864 draws 213 pso 139 compiles`，无 `device lost`；web：17.35 MB / 78.3 s，`verify-web` PASS（28 行 / 1258×702 / 6.0 s / 317 KB）；引擎阶段五百零六全量单元 423/425（2 个既有环境红）、示例 368 pass / 0 fail；截图 `temp/b32final.png` |
| **登记 §4** | 反射剪裁清单与理由；外岛街具 / 岛层树 / 桥 / Central Park 的镜像省略属于 60 fps 预算取舍；其余批 31 遗留不变 | 设计记录 `three-api-design.md` §53.23（D372–D375） |

验证：原生 `EXIT 0` → 28 s 第二窗口 `p50 17.00 p95 17.00 p99 18.00 over17ms=8`、HUD 60 fps、无 `device lost`；web `17.35 MB / 78.3 s` + `verify-web` PASS；引擎 `node test.ts` 示例 368 pass / 0 fail、单元 423/425。

### 第二十五批：控制与相机 —— 4 玩家模式 + 11 相机预设按参考 `controllers.js` / `cameras.js` 重建（2026-12-29）

按 `docs/threejs-gap.md` §3 的批次 25。参考源码 `temp/refnew/slop/js/controllers.js`（1456 行：4 实体 +
`ThirdPersonControllerManager` + `CAR_DRIVE` / `BICYCLE_DRIVE`）、`cameras.js`（378 行：11 个
`CAMERA_PRESETS`、3 跟随 / 8 场景、orbit 与自动回中、速度 FOV）、`colliders.js`（48 m 栅格 AABB）、
`main.js` 的键位 / `selectMode` / `selectCamera` / `cycleCamera` / `teleportTo` / `TELEPORT_LOCATIONS`。
**常量与行为照参考**：`CAMERA_PRESETS` 11 条（chase 56 / action 60 / pov 68 / centralPark 52 / fifthAve 48 /
timesSquare 58 / chryslerGCT 50 / observatory 52 / bryantPark 52 / waterfront 46 / drone 50）、`SPEED_FOV 0.35`
/ `SPEED_FOV_MAX 14`、orbit 偏航 `0.0065` rad/px、俯仰夹 `−0.32..0.68`、zoom `0.45..2.4`、拖动后 4 s 自动回中、
`CAR_DRIVE {speed:36, reverseSpeed:10.5, acceleration:4.5, powerSpeed:14.5, rolling:0.18, drag:0.0012,
coast:0.6, brake:9, wheelbase:2.76, grip:9.5, cornering:10.5}`、`BICYCLE_DRIVE {speed:19, reverseSpeed:4.5,
acceleration:6.5, powerSpeed:10.5, rolling:0.1, drag:0.004, coast:0.45, brake:10.5}`、直升机偏航 1.45、
高度夹 `0.25..380 m`、`renderBobY = sin(elapsed * 2.6) * 0.18`、出生点 `streetZ(37) = 398.6`。旧的
`OrbitControls` + `F` 步行 / `C` 跟车 / `V` 驾驶 / `1`–`6` 六机位整段退役。

| 项 | 改了什么 | 实测 / 结果 |
|---|---|---|
| **实体 `PlayerEntity.as` / `ModeInput.as`** | 每个玩家实体一条记录：`mode / label / x / y / z / prevX / prevZ / heading / speed / vx / vz / angularVel / verticalVel / pitch / roll / pitchVel / rollVel / heaveY / heaveVel / steerAngle / wheelSpin / leanAngle / pedalPhase / jumping / jumpPrep / air / lastGroundY / brakeHold / braking / reversing / chaseDistance / chaseHeight / cameraTargetY / visible` + `resetState()` | `Controllers.getActiveEntity()` 返回当前模式那条 |
| **碰撞 `Colliders.as`** | 参考的 48 m 栅格 AABB 集合：`near(x, z, r)`、`buildingContact`、`groundHeight`、`resolve`（推出 + 滑墙）、`lastSparkVn`、`static collisionBody`；来源 = 3,384 栋建筑矩形 + 街区路缘（fixture 数据，无参考的碰撞网格） | 建筑碰撞走 AABB（参考的细网格与锥体通道本 fixture 没有） |
| **控制器 `Controllers.as`**（880 行） | 构造 4 实体（人 / 出租 / 单车 / 直升机）与两人体 rig（`personRig = new PedRig(4.2, 1.0, false, 1.02, 0.18, 1.0, 1)`、`riderRig = new PedRig(12.8, 1.0, false, 0.97, 0.1, 1.0, 1)`）；`CAR_DRIVE` / `BICYCLE_DRIVE` 驱动模型 `driveSpeed(speed, throttle, dt, drive)`；`update(dt, elapsed)` → `updatePerson / updateCar / updateCyclist / updateHelicopter`（起跳 0.085 s 下蹲、空中段、落地缓冲；出租车身俯仰 / 侧倾 / 起伏弹簧；单车踏频 / 倾斜；直升机偏航 / 升降 / 倾斜 + `renderBobY`）；`getActiveEntity / setMode / getGroundHeight / resetInput / resetRigs / teleportActiveTo / findTeleportPosition` | 生成点 = 5th Ave × 街 37（`398.6`）；`NycM36` 每帧写 `ModeInput`（W/↑、S/↓、A/←、D/→、Space/E、Q/C） |
| **相机 `Cameras.as`**（574 行） | `PRESETS` 11 条（id / name / category / fov）、`COUNT 11`、`activePreset 'chase'`、`orbitYawOffset 0`、`orbitPitchOffset 0.09`、`zoomMultiplier 1`、`currentX/Y/Z`、`lookX/Y/Z`；`setPreset(id, snap)` / `cycle(step)` / `resetOrbit` / `resetForTeleport` / `onResize` / `beginDrag` / `drag` / `pinch` / `endDrag` / `wheel` / `update(dt, elapsed)`（跟随弹簧、速度 FOV、场景机位 sway / 巡游、4 s 自动回中、`drone` 自动导播） | Bryant Park 机的草坪盒从 fixture 公园环推导（x −292.9..−10.6、z 15.3..153.7、顶 0.19）；无 DOM 监听 / 无手柄（输入由 `NycM36` 转发） |
| **绘制 `PlayerRender.as`**（839 行） | `new PlayerRender(root)` 建 `player` 组 + 4 条 `DynMesh`（`body` 41 槽 / `glass` 1 槽 `SHAPE_TAPER` / `cyl` 12 槽 `SHAPE_CYL_X` / `lamps` 14 槽基础材质）+ 一个 4 槽 `PedRender`（玩家行人 + 骑手）；`draw(ctl, dt, elapsed)` 只画当前模式实体：出租（车身 / 玻璃舱 / 顶盖 / 车顶灯 / 4 轮 + 毂 / 头尾灯 + 转向灯 / 俯仰侧倾起伏）、单车（车架 / 前叉 / 车把 / 座管 / 两轮 / 座垫 / 前后灯）+ `PedRig.ride` 骑手 + 头盔、直升机（机身 / 客舱上下段 / 整流罩 / 风挡 / 尾梁 / 垂尾 / 平尾 + 端板 / 滑橇 / 横管 / 双发排气 / 主旋翼 4 片（2 交叉盒）/ 尾旋翼 + 航行灯 / 频闪）、行人（`personRig`） | 日志 `77 materials native (lit + unlit)`（批 24 为 72：+ `player-body` / `player-glass` / `player-wheel` / `player-lamps` / `ped-cloth`） |
| **`PedRig.ride()`** | 移植 `pedestrians.js:2609-2656`：车架坐标系 `qY(heading) * qZ(lean)`，参考单车常量（座 (0, 0.98, −0.28)、把 (0, 0.98, 0.4)、握把半宽 0.22、中轴 (0, 0.34, −0.145)、曲柄 0.17），导出 `headPosition` / `headQuaternion` 给头盔盒 | 文件 2775 → 2878 行 |
| **`NycM36` 接线** | 新键位（参考 `main.js:590-636`）：`1`–`4` 模式、`5 6 7 8 9 0` 相机（chase / action / pov / fifthAve / timesSquare / chryslerGCT）、`V` 轮换 11 机位（Shift+V 反向）、`N` 环境声、`B` 鸣笛（声音事件归 27 批）、`H` HUD、`M` 迷你地图、`Shift+1..9` 传送（9 个 `TELEPORT_LOCATIONS`），保留 `[ ]` 时刻、`P` 光照预设、`L` 发光、`G` 阴影、`R` 反射、`T` 算子、`S` 环境声别名；`stage` 的 `MOUSE_DOWN/MOVE/UP/WHEEL` 经面板 `blocksPointer` 过滤后调 `Cameras.beginDrag/drag/endDrag/wheel`；每帧 `_ctl.update` → `_cam.update` → `_pview.draw` → `_traffic.setPlayerEntity(active, …)` / `setFocus(玩家)` / `setCamera` → `traffic` / `crowd`；`_camera.fov` 取 `presetFov`（`onResize` → `_cam.onResize`）；速度表只在跟随相机显示（km/h + 直升机高度 ft）；面板 CAMERA 选择 6 项 → 11 项（`NycPanelState.VIEWS`）；`applyPreset / pickView / beginChase / chaseCamera / fly / walkMove / updateSpeedo` 旧实现删除 | 日志：`NycM36 player: mode car, camera chase`、`NycM36 camera 5/11: 5th Ave & Empire State`、`NycM36 mode helicopter (Sightseeing Helicopter)` |
| **`Traffic` 接入** | `setPlayerEntity(active, x, z, fx, fz, vx, vz, yawRate, halfW, halfL)`：外部玩家实体（半宽 / 半长按模式：出租 0.86 / 2.18、人 0.48 / 0.48、单车 0.65 / 0.65、直升机 2.4 / 3.5）替代驾驶模式车队车；`gatherMovers` 的玩家 mover 与 `updatePlayerEntity` 的 `_extPlayer` 开关 | `feelFallen()` 对离散玩家仍不写回（§4） |
| **性能（`DynMesh.usedCount()` / `PedRender(root, cap)`）** | 玩家初版每帧固定 18 ms：`PedRender` 22 条 × `CAP 512` 的整批上传 × 2（Crowd + 玩家）；改为 `DynMesh.usedCount()` + `PedRender.end()` / `PlayerRender` 对空批不提交且 `mesh.visible = false`，玩家 `PedRender` 用 `cap 4`；`PedRender.commitPart` 只在有实例或上一帧可见时提交 | 512 帧：跟随相机 `p50 17 p95 21 p99 22 over17ms 71–77`、`gcshare 0–0.2 %`、`rss 723–748 MB`（批 24 为 7–22；增量 = 玩家实体 1 个 rig + 8 次 draw） |
| **明确不做 / 登记 §4** | 放样出租 / 单车 / 直升机车身（参考 `createLoftedCarMaterial`、`helicopter.js` 轮廓放样、圆环轮对与轮辐、旋翼扫掠模糊与运动 uniform、头盔曲面）、Bryant Park / 观景点场景相机用 fixture 公园环代 `bryantParkLawn`、传送 popover 与全屏地图（归 26 批）、`localStorage` 玩家状态、手柄 / 触屏、web 键盘输入 | 记入 `docs/threejs-gap.md` §4；设计记录 `three-api-design.md` §53.16（D335–D339） |

回归：原生构建成功（2 条既有 `-Wreturn-type` 警告）→ `64 materials mirrored`、`77 materials native (lit + unlit)`、
`NycM36 player: mode car, camera chase`、`200 cars + 12 buses, 480 pedestrians`、无着色器 / 常量错误；
实拍 `temp/b25a.png`（第三人称出租）、`temp/b25b.png`（行人模式）、`temp/b25c.png`（单车）、`temp/b25d.png`
（直升机 + `ALT 315 ft`）、`temp/b25k.png`（`5/11 5th Ave & Empire State`）、`temp/b25l.png`（按住 W 5 s →
`52 km/h D`，镜头跟车）、`temp/b25m.png`（`3/11 First-Person / Cockpit`）；web 构建 **12.83 MB**（73.0 s）、
`verify-web --only nyc-m36 --shots` PASS（23 行、1258×702、3.9 s、219 KB，59.3 fps，画面可见追尾出租与速度表）；
`temp/regress-b17.cjs scene-m20 shadow-m13 instancing-m40` 3/3 ok。

## 四个实测缺陷（都已结案，记录留在代码注释里）

1. **AGAL 阴影图在 D3D12 后端整张读成全遮挡（已绕过，缺陷仍在 AGAL 臂）。** 同一份构建、
   同样的像素，`castShadow=true` 时沥青读 `(19,29,42)`，`false` 时读 `(96,98,102)`——5 倍差，
   其他什么都没改。把阴影图的清屏色从 0 改成 1（`AGALRenderer` 的 `clear(1,1,1,1,...)`）画面
   **逐字节不变**，说明既不是清屏也不是阴影 pass 的绘制落到了主 pass 采样的那张纹理里。
   这是 asaot3d TODO 里那条 Metal「空投影体视锥压黑」的 D3D12 兄弟。**结案方式**：
   `sun.castShadow` 永久 `false`（关掉 AGAL 那条坏 pass），阴影改由原生 `CityShadow`
   R32F pass 承担（§7.13），**默认开**，`G` / 面板开关驱动的是原生 pass。
2. **GeoJSON 外环的绕向是负的。** `addRoofCap` / `addFlatRing` 原先固定发
   `(base, base+i+1, base+i)`：fixture 的街区/公园环来自 GeoJSON 外环，在 +x 东 / +z 南 的
   坐标系里**有向面积为负**，整个面被背面剔除 ⇒ 所有人行道和公园草地都看不见，街面读成
   一整片沥青（实测人行道像素 `(99,102,104)` 对路面 `(93,96,98)`）。`CityGeo._fan()` 改成
   先算鞋带面积再选绕向（街区 0 面积 `-85166.9`、公园 0 `-38935.5`、建筑 0 外环 `+1178.4`）。
3. **加法混合在本后端不产生任何像素，且预乘 alpha 要求 RGB 非零。** 路灯下的光斑先按
   3D 常规做法写成 `AdditiveBlending` 的贴图四边形：**一个像素都不出**（同位置同几何换成
   `NoBlending` + 纯红立刻可见，说明不是剔除、不是深度）。换成 `NormalBlending` + 不透明
   贴图仍只在把四边形放大到 40 m 半边长时才看得见，7.5 m 时不可见——这一条没查到头，
   光斑功能因此**直接删掉**，不留半死代码。同族的另一条查清并修好了：**Stage3D 纹理是
   预乘的**，`(0,0,0,alpha)` 的接触阴影贴图完全不可见，必须把 RGB 或上 `0x181818` 才显影。
4. **近景那块「深色楔形」查清了，是车从镜头里穿过。** 时代广场夜色里画面下方那一大片
   近黑斜块，逐个排除过地面平面（染红不变）、路面标线（只有斑马线变）、行人（拆掉不变）、
   天穹（染洋红不变）；最后把**交通系统整体降到 0**，斜块立刻消失——相机原本站在大道
   正中线上，一辆车从距离镜头 0.5 m 处驶过，它的深色车顶就占满下三分之一画面。修法不是
   遮，而是把三个街面观景点**挪到人行道上**（路缘 + 2.6 m：离最外侧车道 1.0 m 以上、离
   建筑立面 5 m 以上、也绕开了 1.7 m 处的行人走线），这才是「人站在街上」的位置。挪完
   近景干净，同时也把 `City.blocked()` 的碰撞测试接进了 `F` 步行模式。

## 光照与雾的一次返工（对着观景台截图调的）

上一版的近白立面（`0xe0bfa4` 一类，反照率 0.85+）配上 `sun.intensity = 3.4` 与
`ambient = 0.6`，在帝国大厦观景台上把整座城压成一片浅灰白：没有阴影项时**直射光是唯一
区分面的东西**，一饱和就全平。三处一起改：

- 世代桶色调降到 ~0.72×（`0xa8876a` / `0xbdb6a8` / `0xb0a897` / `0xa8b6c2`），保留
  「战前暖砖 / 幕墙冷蓝」的色相，但给高光留出余量；
- `sun.intensity` 3.40 → 2.35，`fill` 0.67 → 0.55（日光项；夜间项不动）；
- 观景台的 `PRESET_EXTENT` 700 → 1500。它决定雾距，**也决定原生阴影视锥**
  （`SkyRig.setFocus` 同时写阴影相机 `cam.left = -extent` 等）：700 意味着
  fog 从 385 m 起雾、5950 m 到底，而站在 330 m 高能看 4 km ⇒ 半座城糊进天空色。

## 双后端对拍（历史：AGAL 时代，现已不可复现）

> **现状**：`NycM36` 在拿不到原生通道时直接抛错（`NycM36.as` 的 `onCityData`），而
> `build-demo.sh` 只在 AOT 侧读 `features` ⇒ **AIR 臂现在必然抛错，这是设计不是缺陷**。
> 下面的对拍读数属于「AGAL 单通道 + 可回退」时代，保留作记录；当时抓出的两条
> mxmlc/AIR 写法教训（R102/R103）仍然有效。

当时同一个 `AGALRenderer`、同一份源码，AIR 与 AOT 的读数**逐位相同**（口径：不给 `native-shader` 特性，
AIR 侧永远走这条 AGAL 路径）：

```
AIR : Stage3DApp ready: 1386x823 frameRate=60   NycM36 frame 120: calls=50 tris=365933
AOT : Stage3DApp ready: 1386x823 frameRate=60   NycM36 frame 120: calls=50 tris=365933
```

面板也在这条路径上验证过：同一份 `NycPanelView`（`class-paths` 里的 `../asaotui/kit`）
在 `adl` 下渲染出与 AOT 同款的右侧面板，没有一条运行时异常。

但把这份源码送进 `mxmlc` 时露出了两个**只有 AIR 会炸**的写法（as-aot 前端都放行）：

1. **局部变量不能与所在包同名。** `CityBuilder` 里 `var city:City = new City();` 在
   `package city` 下被 mxmlc 判为「名称与从另一个包导入的同名定义冲突」（AS3 禁止用局部名
   遮蔽包名）。改成 `out`。
2. **不能内联全限定名。** `new flash.geom.Rectangle(...)` 编译通过，但在 AIR 上**运行时**
   抛 `#1065 Variable flash is not defined`——全限定名被编成对运行时对象 `flash` 的 multiname
   查找，而 `flash` 不是变量。必须 `import flash.geom.Rectangle;` 后用短名。as-aot 是静态
   解析，所以这条在本仓库里第一次翻车。

两条都写进 `three-api-design.md` §40 的规则（R102/R103）。

## 原生着色器通道（M5，`features` = `native-shader`）

这个 demo 是原生通道的**第一个真实客户端**。默认构建就带 `features`，且现在
**没有它就直接抛错**（不再有 AGAL 回退）。下面两组读数是**第一批接入时的历史读数**
（当时交通/人群/天穹等仍走 AGAL）；第二批把 unlit 也接入后 `calls=0`（见上节），
「删掉 features 回到 AGAL」的 A/B 已随回退删除而失效：

```
calls=19  tris=142720     # 历史·第一批：城市 31 个网格走 D3D12/HLSL，其余仍走 AGAL
calls=50  tris=365933     # 历史·A/B：当时删掉 features 整个世界回到 AGAL，与 AIR 一致
```

做法是**镜像而非重写**：`CityNativeSet` 握住每个 `MeshStandardMaterial` 原件，`mirror()` 建一个同名字段的
`ShaderMaterial`（字段一一对应 `CityNative.FS` 的松散 uniform），`sync()` 每帧把原件抄进 uniform。
`City.setNight()`、面板、时刻滑杆继续改原件，镜像只消费结果——**一个真值来源，两条绘制路径**。

**为什么必须上原生通道**（AGAL 的天花板，逐条都是这次实测撞到的）：方向光 2 盏、阴影光 1 盏、PCF 3×3、
8 个采样器槽位已排满、无 MRT、无逐像素雾/SSAO/bloom、无 InstancedMesh、无 compute、无 TSL。
城市这边要的是「方向光 + 补光 + 半球环境光 + 雾 + 反照率/自发光双贴图 + sRGB 编码」——原生通道一条
`ShaderMaterial` 全给。

**取证方式**（都在 `NativeShaderRenderer._drawShaderMaterial` 与 `stage3d_d3d.cc` 里，环境变量开关）：

- `ASC_S3D_DUMP=1`：`S3DDRAW`（`nat=` 是否原生）、`S3DNATUP`（常量块字节）、`S3DV`（流布局）、
  `S3DM`（索引规模）、`mip-drop`（掉档条数）。
- 逐网格隔离：按 `mesh.name` 前缀在 `_drawShaderMaterial` 里滤掉别的网格；或给每个网格一个常量色。
- **截图必须确认是本轮启动的进程**：残留窗口会让「逐位相同」变成假结论。

**一个根因串起三个症状，已修**：1.5 fps（同场景纯 AGAL 59.9 fps）、街面近景里紧邻相机的那栋楼不出现、
屋顶偶发巨大黑色楔形。三者都指向 `S3D_MAX_PROGRAMS` 只有 **16**，而本 demo 一帧里活着的程序是 **35**
个 —— LRU 每帧把整个池驱逐一遍，于是每帧重跑 35 次 `D3DCompile` + 重建 PSO（1.5 fps），且槽位在
**一帧之内**被回收再用时，正在绘制的程序其 blob/PSO 被释放（那一条 draw 从画面上消失）。判据是
`S3DDRAW` 里的 `comp=`（编译计数）**每帧增长正好 35**；上限提到 96 后 `comp` 停在 35，**59 fps**，
近景楼与屋顶楔形同时消失。

（历史）第一批之后 AGAL 剩下的 9 条绘制是 `MeshBasicMaterial`（天穹、广告牌、灯头、地铁口、冠顶）——
unlit，本来就不该走 PBR。`calls=` 只统计 AGAL 绘制，所以 50 → 19 → 9 → **0** 是**下降**；
最后一步（unlit 第二批）见上文「连非 PBR 一起」。

顺带修掉两处（接交通/人群时暴露）：`CityNative.install()` 原来只遍历 `_city.root`，`Traffic`/`Crowd`
的 mesh 同帧稍后才建 ⇒ 它们的 `MeshStandardMaterial` 一直留在 AGAL（19 条里的大头），现在由
`CityNative.addTree()` 补进去；动态几何原来「version 变了就新建 `VertexBuffer3D`」，而车与人的顶点
每帧都变 ⇒ 改成同尺寸原地重传。

## 文件

```
src/NycM36.as          宿主：玩家模式 / 相机预设 / 传送 / 时刻 / HUD 接线（NycHud + NycMap）/ 键盘 / 帧循环
src/city/CityData.as   fixture 解析（平铺 Number 数组，逐栋 min/max 包围盒）
src/city/CityIsland.as  全岛层（NYI1 二进制 / 水陆地公园码头 / 外岛楼树地铁 / AABB 距离 + 视锥剔除 / 地标 + 桥构建）
src/city/CityPark.as   Central Park 细节（1.05 m 台地 / 草坪 / 水体 / 水库环道 / 217 条园路 / 拱桥 / Mall / Bethesda / 岩石 / Belvedere / 广场）
src/city/CityLandmarks.as 11 个手工 Midtown 地标模型（参考 landmarks.js 的 part-list + fitToSite 等价；12 保留地）
src/city/CityBridges.as 4 座 East River 桥（Queensboro 悬臂 / Williamsburg + Manhattan 悬索 / Brooklyn 哥特；beam 基向量逐字）
src/city/CityGeo.as    分块顶点累加器 + 鞋带面积定绕向
src/city/CityTextures.as  立面（4 种 x 昼夜，256×512）/ 底商（昼夜）/ 沥青 / 人行道 / 草地 / 广告牌 / 天穹 / 树叶 / 接触阴影
src/city/CityBuilder.as   地面 / 街区 / 路缘石 / 接触阴影 / 公园 / 标线 / 建筑挤出 / 底商条带 / 屋顶水塔 / 消防梯 / 树 / 路灯 / 信号灯+消防栓+垃圾桶 / 地铁口 / 广告牌 / 冠顶 / 蒸汽筒+路障 / 邮箱
src/city/Steam.as      ConEd 蒸汽筒站点解析 + 实例化蒸汽羽流（504 片广告牌、自带 GLSL ES 3.00 与 uTime）
src/city/CityNative.as   原生通道的 GLSL ES 3.00（VS/FS）+ 材质镜像工厂（install/mirror）
src/city/CityNativeSet.as  原件 ↔ 镜像的逐帧同步（字段 → uniform，原地 put3 不分配）
src/city/CityShadow.as   原生阴影 pass：R32F 2048 深度 RT，solid / cutout / instanced 三个深度材质
src/city/NycAo.as       批 39 GTAO（0.375 分辨率、DIRECTIONS=3、16 样本）+ 空间 Denoise（prep + stride 1/3 à-trous）
src/city/NycStreetLight.as 批 39 街谷天光可见度/阳光反弹体（8 m 格 128×128 环绕体、16 非线性分层，2048×256 RGBA16F 图集）
src/city/NycScreenLight.as 批 39 Times Sq 屏幕光体（64×20×124、12 通道、SCREEN_GAIN=4，192×2480 RGBA16F 体光图集）
src/city/NycReflections.as  批 40 反射体系（ReprojectedBeauty + traceLinear SSR + mip 0..5 粗糙度模糊 + 4 m 高度图建筑反射合成，内部 0.75 分辨率）
src/city/NycFacadeMaterials.as  批 41/42/43 共享 G-buffer 材质模板缓存（MAX_PROGRAMS=24）：屋顶/檐口/水塔/HVAC/facadeBase + 五种立面与 boxLocal + 批 43 地面/橱窗/雨篷/侧招模板与前向 LED 模板
src/city/NycGroundShaders.as  批 43 地面/湿路积水/混凝土铺装/草地园路/视差橱窗内景/雨篷/侧招/LED 的 GLSL ES 3.00 片段库与 LED 前向着色器
src/city/NycGroundTex.as  批 43 离线纹理包加载上传（b43-ground-storefront.binz 9 项带完整 mip 链贴图，RGBA→BGRA 原地转换 + mip RT 拷贝）
src/city/NycRoofDetails.as  批 41 屋顶细节底座（参考 addBuildingDetails 放置、128m reserve 网格、3 件式 12 边水塔/石材檐口/HVAC 实例池；批 44 激活精确参考细节时退役）
src/city/CityB44.as     批 44 参考城市几何离线包加载/构建/流式总控（b44-city.binz + b44-tex.bin，串行挂载与退役协调，水波 uTime 与相机基向量）
src/city/NycB44Shaders.as 批 44 自定义 G-buffer 材质库（PBR uniform 签名共享、陆域/岸壁/王冠/标牌/水波/外区实例/消防梯/屋顶设备，GbCustom_b44_ 缓存）
src/city/NycB44Tex.as    批 44 B44TEX1 四纹理包上传（bLandUse/bZone/bMetLife/bWaterWave，native R↔B 原地交换 + mip RT 拷贝）
src/city/CityTowers.as   批 44 参考立面/屋顶/贴地楼体块解析与几何构建（mode 0–4：PBR 签名 uniform 几何只带 p/n/i；立面 aBox/aWall、店铺 UV 补齐）
src/city/FireEscapes.as  批 44 消防梯 18 桶流式实例化（62,744 放置、560m 半径、18m 焦点移动阈值）
src/city/NycRoofEquip.as 批 44 屋顶/沿街设备六池流式实例化（水塔/檐口/HVAC/施工棚，560m 半径、18m 阈值）
src/city/CameraPlanes.as 批 44 相机视锥六平面提取（Gribb-Hartmann，供 B44 流式与块可见性）
src/city/CityTrees.as    批 45 树木总控（b45-trees.binz 解码、18 固定容量 LOD 实例桶 + 4m 阈值重算、外区 BoroughIslandTrees/Trunks、树池三池、impostor 距离切换）
src/city/NycTreeShaders.as 批 45 树木 forward 材质（树皮/叶风摆与透光 GGX/PMREM/CSM、6 组多视角 impostor 混合、独立精简 alpha-test 树影 FS）
src/city/NycTreeTex.as   批 45 B45TEXZ1 14 纹理解压上传与 mip 1..10 RT 链（上传前显式重置 scissor/colorMask/blend/depth 状态；native R↔B 交换、Web 不交换）
src/city/CityReflection.as  旧湿路平面镜（批 40 起默认退役，仅 planarMirror A/B 对照或 SSR 未就绪兜底）
 src/city/CityProbe.as       幕墙反射探针：4 个 90° 水平面 256×256 → 玻璃按 reflect(-V,N) 取
src/city/AudioSynth.as PCM 合成库（噪声 / 排气 rpm 档位表 / 机械 / 旋翼 / 涡轮 / 棘轮 / 链条 / 警笛 wail+yelp / 脚步 8 / 人声 24 / 喇叭 3 / 碰撞 3×3 / 信号 / 风床；loadPCMFromByteArray）
src/city/CityAudio.as  城市音效系统（10 Hz tick / 池 {8,2,8} + 风床 / 距离淡出 + 声像 / 碰撞·脚步·交谈·信号·喇叭事件 / 无声卡如实报；替代 CitySound）
src/city/City.as       材质与夜景状态机 / blocked() 碰撞查询
src/city/SkyRig.as     真实太阳位置 → 光/雾/夜色；天穹球
src/city/Traffic.as    200 车 + 12 公交：IDM 跟驰 / 路网占位 / 信号与让行 / MOBIL 变道 / 避让玩家 / 再生 / 行人钩子 + movers
src/city/TrafficTypes.as  交通模拟的数据类型（TVeh / TRoadEdge / TRoadNode / TRoadCurve / TRoadMove / TOcc …）
src/city/RoadNetwork.as   路网：277 交叉（218 信号）/ 边-车道 / move / 三次贝塞尔连接线 + 弧长 LUT + 曲率
src/city/TrafficRender.as 车队绘制：7 条 DynMesh（车体 / 玻璃 / 公交窗 / 底条 / 轮 / 毂 / 灯箱）逐实例颜色
src/city/Crowd.as      480 行人系统：生成/热点、5 m 哈希、避让、过街、交谈、撞倒→起身（参考 pedestrian-system.js）
src/city/Ped.as       单个行人的状态记录（路线 / 过街 / 步态 / 避让 / 倒地）
src/city/PedNav.as    2 m 导航栅格（blockAt/onSidewalk/walkable/groundAt），建筑矩形 + 街区环 + 公园环栅格化
src/city/PedRoutes.as 人行道折线路径 / 过街 / 连接线 / canDodge（参考 pedestrian-routes.js）
src/city/PedRig.as    15 骨人体：步态表 + 足部 IK + 外观打包 + 起身（参考 pedestrians.js PersonRig）
src/city/PedRender.as 行人绘制：每骨盒体 + 每实例四元数（iRot @6），近 16 / 远 6 部件两级 LOD
src/city/Ragdoll.as   17 点 PBD 布娃娃：段长 / 限位 / 关节阻尼 / 车体碰撞 / 唤醒与睡眠（参考 ragdoll.js）
src/city/PedMover.as  车辆 mover 记录 + 局部↔世界 / 冲量 / 推出（参考 createMover / pushOutOfMover）
src/city/VehShape.as  车辆碰撞盒（BODY_SPECS 尺寸；替代参考的 8 cm 高度场）
src/city/PlayerEntity.as 玩家实体记录（4 模式共用的位置 / 速度 / 姿态 / 悬挂字段）
src/city/ModeInput.as 六通道输入（forward/backward/left/right/up/down）
src/city/Colliders.as 48 m 栅格 AABB 碰撞与地面高度（参考 colliders.js）
src/city/Controllers.as 4 模式控制器 + 两 rig + CAR_DRIVE / BICYCLE_DRIVE（参考 controllers.js）
src/city/Cameras.as   11 相机预设 + orbit / zoom / 自动回中 / 速度 FOV（参考 cameras.js）
src/city/PlayerRender.as 玩家绘制：4 条 DynMesh（出租 / 单车 / 直升机）+ 4 槽 PedRender（行人 / 骑手）
src/city/NycPlaces.as  地点索引：9 地标锚点 / label(x,z) / 47 道路 / 搜索匹配 / clampToMap（参考 nyc-map.js getLocationLabel）
src/city/NycMap.as     288×184 小地图卡（缓存位图 / FOV 锥 / 玩家箭头 / 地标点）+ 全屏地图模态（缩放 / 平移 / 点击传送 / 搜索 / 比例尺 / 罗盘）
src/city/NycHud.as     HUD 全套：品牌 + fps / 工具条 + 传送 popover / 街牌 / 按键提示 / 模式切换黄标 / 速度表 + 相机切换 popover
src/city/NycPanelState.as 面板模型（作者单位：小时 / 米 / 0..1），面板与键盘的唯一真值
src/city/NycPanelView.as  asaotui 面板描述（render() 返回新 Node 树，靠 key 复用控件）
src/city/DynMesh.as    定容每帧重写 mesh（单位盒 / 锥台 / 圆柱 + 逐实例颜色 iColor + 每实例四元数 iRot；车体 / 玻璃 / 轮 / 灯 / 人身）
```