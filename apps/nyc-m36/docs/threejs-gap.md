# nyc-m36 ← slop-newyork（three.js 原版）差距分析与复刻计划

> 参考源码：`asaot3d/temp/refnew/slop`（`git clone --depth 1 https://github.com/mrdoob/slop-newyork`，
> 2026-12-28，HEAD `c6426ce`）。方法：对参考的 JS 模块按八组通读（UI/控制/相机/地图、世界几何、
> 建筑、TSL 材质、车辆、行人、街面物件与树、光照/后期/音频/剔除），与本应用 `apps/nyc-m36`
> 的现有实现逐项比对。参考是 **three.js WebGPU + TSL** 的完整城市模拟；我们的载体是 asaot3d
> （原生 GLSL ES 3.00 → HLSL/MSL/WebGL2，**无 WebGPU / 无 TSL**）。
>
> 口径：**100% 原样复刻** = 同一份数据、同一套常量、同一种行为；TSL 节点图用 GLSL 重写语义。实在做
> 不了的进 §4「遗留」，不静默降级。

---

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
| 窗格算法 | `facadeCell()` 按米对齐开间（`bays=round(w/窗宽)`）、`filteredPulse` 抗锯齿、转角石垛 1.2 m、顶层残余做女儿墙 + 0.32 m 压顶 | tile 按 2 开间 × 6 层（砖石）/ 4 层（幕墙）平铺，窗宽层高按样式；逐墙段石垛 / 压顶 / 按米对齐未做（§4） | 贴图近似 |
| 砖缝/腰线 | 砖 0.24×0.56 m 凸面 bump、每 6 层腰线带、窗台/过梁、约 12 % 窗下有 AC 机 | 21 批已对齐（平面）：tile 里跑马砖 0.24×0.56 + 顶格 14 % 腰线带、窗 50 %×58 %、过梁/窗台/中梃、`cellHash ≥ 0.88` 的 AC 机；无 bump 法线 | 近似（无法线） |
| 夜间 | 室内视差房间（`evaluateApartmentInterior`）+ 亮窗概率 + `distantWindowLight` 远景聚簇 | 21 批：emissive tile 按样式 `litProbability × 0.62`（砖石）/ `× 0.65`（幕墙）+ warmth 冷暖混合 + 窗帘/隔墙暗带 + 黑中梃；无视差室内、无远景聚簇（§4） | 近似 |
| 幕墙反射 | 假想邻楼天际线 + 天空渐变 + 太阳高光 + 内透 | `CityProbe` 真反射 4 面 | 我们更强 |
| 屋顶 | 女儿墙压顶 + 水塔（3 InstancedMesh：腿/桶/锥，1400）+ HVAC（1600）+ 脚手架（300，绿 0x214f37）+ 檐口（7000 实例，0.55 高挑 0.65） | 21 批：檐口 7000 实例（砖石、≤16 边/栋、0.55×0.65 屋顶下 0.33、`0xc8bca6`）、HVAC 1149 实例（w/d 2.4–5.0、h 2.4/3.4、`0x7c848c`）、脚手架 196 实例（3.8×0.85×≤8.5、y 3.82、`0x214f37`）；水塔仍为每 4 栋一个焊接六棱柱（约 500，§4） | 三类已对齐（水塔三部件见 §4） |
| 消防梯 | 预制 6 面片 + 平台/踏步，按年代 ≤30 m、≥3 层、每栋 ≤4 座、朝街面，近 512 + 远 16 格；程序化栏杆镂空 | 简单 2.4 m 挑台 + 栏杆 + 斜梯，1/4 楼 | 近似 |
| 底商 | 程序化店面着色器（门/橱窗/气窗/卷帘门 25 % 常闭 + 夜间按店关门、招牌字 16 家、遮阳篷 8 色带条纹/刀旗/28 盏聚光） | 位图 tile 一瓦两店、单一色调遮阳篷（0xa6402e）、无招牌字/卷帘门/刀旗/聚光 | 近似 |
| 时代广场 | 蝴蝶结区域 LED 屏 6 主题 canvas（≤26 m 宽、7.5–62 m 高），动画扫描线 | 有广告牌（`buildBillboards`） | 近似 |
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
| 真实屏幕空间反射（SSR） | 我们有平面反射 + 4 面探针；SSR 作为可选增强可另排 |
| 精确两级联阴影（2×2048） | 当前单张 2048 R32F；级联需第二张 RT 与 FS 选择逻辑，另排 |
| 广场长椅 / 花池（`addBench`/`addPlanter`） | 29 批已落 `landmarks.js` 的 Bryant Park 草坪盒与 11 地标，但 `city-grid.js` 的 `pavedPlazaRects` 仍未写进 fixture；长椅 / 花池尚无可调用矩形表，留待广场数据批次 |
| 铸铁路灯的影子代理（`shadowStandIn`） | `CityShadow._drawCasters` 先判 `visible`，没有代理网格通道；铸铁路灯改为不投影 |
| canyon 天空 AO（`aoNode = canyonSkyAONode()`） | 立面是位图贴图 `MeshStandardMaterial`，没有 `aoNode` 通道；按世界高度 0–68 m 与中央公园掩码的 `smoothstep` 需逐像素世界坐标（批 21 登记） |
| 立面逐像素细节（室内视差 `evaluateApartmentInterior`、远景聚簇亮窗 `distantWindowLight`、转角石垛 1.2 m / 女儿墙 0.32 m 压顶 / 按米对齐开间） | TSL 片元计算；本渲染器立面只读两张 256×512 位图，按 2 开间 × 6/4 层平铺（批 21 登记） |
| 水塔三部件实例化（腿架/桶/锥 12 边，桶板/铁箍纹理，MAX 1400） | 保留每 4 栋一个焊接六棱柱水塔（约 500 个）；三部件几何与纹理未做（批 21 登记） |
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
| 地标专属 TSL 材质与细节（`createPreWarBuildingMaterial` / `createCurtainWallMaterial` / `createChryslerCrownMaterial` / `createBillboardMaterial` 的地标变体、钟面 / 雕饰 / 玻璃幕墙区分） | 29 批的 11 个模型按参考 part 几何逐件重建，但材质用纯色 `MeshStandardMaterial`（18 种）+ 1 个信标 `MeshBasicMaterial`，没有 TSL 立面窗格 / 金属渐变着色器；Chrysler 王冠 / 建筑玻璃只是颜色 + 金属度近似（批 29 登记） |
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
