# nyc-m36 · 中城街道复刻（slop-newyork）

`mrdoob/slop-newyork`（three.js r18x + WebGPU/TSL 的纽约中城街道模拟）的 asaot3d 复刻。
区别只有一条：这里**没有 WebGPU、没有 TSL、没有实例化、没有 compute**，材质全部走
**原生 shader 通道**（GLSL ES 3.00 由 `stage3d` 编成 HLSL/Metal），由 as-aot 编成原生可执行文件。
AGAL 回退**已删除**：拿不到原生通道时 `NycM36` 直接抛错——同一份画面不允许有第二套渲染器冒充。

```bash
./build.sh            # AOT（默认）：.as → C → NycM36.exe，只编不跑
./build.sh aot --run  # 构建后直接运行
```

**AIR 臂已退役**：`build-demo.sh` 只在 AOT 侧读 `features`，AIR 构建拿不到原生通道，
`NycM36` 会按设计直接抛错（见下「双后端对拍（历史）」）。旧的 `calls=50 tris=365933`
对拍读数属于 AGAL 时代，不再可复现。

3384 栋真实建筑、2100 辆车、1260 个行人、1213 棵行道树、约 500 座屋顶水塔 + 全城底商，
加路缘石 / 接触阴影 / 红绿灯 / 消防栓 / 垃圾桶，原生 R32F 阴影 + 湿路平面反射。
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

## 引擎约束怎么绕

| 约束 | 复刻做法 |
|---|---|
| 没有 `InstancedMesh` | **焊死**：一个世代桶一个 `CityGeo`，静态 mesh 按顶点上限分块（一桶多 chunk） |
| 索引缓冲是 16 位（<65535 顶点） | `CityGeo` 默认 `vertexCap = 60000` 顶点处分块，`addChunks` 一桶多 mesh |
| `MeshStandardMaterial` 没有顶点色 | 按「建造年代 × 高度」分 **4 个材质桶**，同桶共用一张立面图 |
| `MeshStandardMaterial` 没有顶点色（续） | 底商条带同理：**一瓦两店**（亮店 / 卷帘门）让 8 m 一瓦的贴图自身就有交替，而不是靠材质数量 | 
| 没有 IBL 烘焙 | **拿天穹贴图当环境探针**：`CityNative.FS` 做等距柱状采样，只取镜面半边（`native-shader.md` §7.12） |
| `metalness` 仍是 0 | 单次无 mip 采样补不回 `albedo * (1-metalness)` 拿走的漫反射（实测整帧 46→31），玻璃靠 `roughness` 拿光泽 |
| 阴影图（AGAL 的 fs4 在 D3D12 上绑不上） | **原生 R32F shadow pass**：`CityShadow` 每帧把遮挡体渲进一张浮点 RT，`CityNative.FS` 按名采样 + 3×3 PCF（`native-shader.md` §7.13）。`sun.castShadow` 保持 false 以关掉 AGAL 那条坏 pass；`G` / 面板开关驱动原生 pass |
| AGAL 的 8 个采样器槽（fs0–fs7） | 原生通道按反射绑定、不受 8 槽限：立面 / 自发光 / 环境探针 / 阴影图 / 反射图各占一个 sampler |
| 环境探针里没有楼、没有白线 | **真镜面 pass**：`CityReflection` 用一台右手镜像相机把场景渲进半分辨率 RT，`CityNative.FS` 按屏幕 uv 取回（`native-shader.md` §7.14）。路面同时吃探针和平面反射等于把同一份天空算两遍，所以 `uHasReflection != 0` 时探针项关闭；湿斑用 `world.xz` 值噪声、粗糙用沿 `uv.y` 的 4 tap 拉糊。`R` 键开关 |
| 没有 compute | 车/人/灯全是 CPU 每帧重写顶点（`DynMesh`），不是 GPU 蒙皮 |
| 车会「浮」（缺接地影） | 车现在自己投影（`DynMesh.castShadow = true`）；车底深色底裙 + 车尾一条自发光灯条（夜里 `0.25 + v*2.35`）仍在 |
| 面积光照代价 | 树冠做成两层交叉 billboard（每树 14 三角形）：单层四片共用一个法线，轮廓没有肩线 |
| TSL 不可用 | 天空/立面/沥青/人行道全部**生成 `BitmapData`**，地面图 repeat 400 |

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

## 键位

| 键 | 作用 |
|---|---|
| `1`–`6` | 观景点：第五大道街面 / 时代广场 / 帝国大厦观景台 / Bryant Park / 航拍 / 中央公园南 |
| `[` `]` | 时刻 −/+ 0.5 h（0–24） |
| `N` | 21.5 时（夜景） |
| `G` | 切原生阴影（**默认开**，`NycPanelState.shadows = true`） |
| `R` | 切湿路平面反射（默认开） |
| `L` | 发光强度 |
| `H` | HUD |
| `F` | 步行模式（1.7 m 视高、4.2 m/s、按建筑轮廓做碰撞与贴墙滑） |
| 鼠标拖拽 / 滚轮 | 轨道 / 推拉 |
| `WASD` `Q` `E` `Shift` | 自由飞行 / 升降 / 加速 |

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
src/NycM36.as          宿主：观景点 / 时刻 / HUD / 键盘 / 帧循环
src/city/CityData.as   fixture 解析（平铺 Number 数组，逐栋 min/max 包围盒）
src/city/CityGeo.as    分块顶点累加器 + 鞋带面积定绕向
src/city/CityTextures.as  立面（4 种 x 昼夜，256×512）/ 底商（昼夜）/ 沥青 / 人行道 / 草地 / 广告牌 / 天穹 / 树叶 / 接触阴影
src/city/CityBuilder.as   地面 / 街区 / 路缘石 / 接触阴影 / 公园 / 标线 / 建筑挤出 / 底商条带 / 屋顶水塔 / 树 / 路灯 / 信号灯+消防栓+垃圾桶 / 地铁口 / 广告牌 / 冠顶
src/city/CityNative.as   原生通道的 GLSL ES 3.00（VS/FS）+ 材质镜像工厂（install/mirror）
src/city/CityNativeSet.as  原件 ↔ 镜像的逐帧同步（字段 → uniform，原地 put3 不分配）
src/city/CityShadow.as   原生阴影 pass：R32F 2048 深度 RT，solid/cutout 两个深度材质
src/city/CityReflection.as  湿路平面反射：右手镜像相机 → 半分辨率 RGBA8 RT
src/city/City.as       材质与夜景状态机 / blocked() 碰撞查询
src/city/SkyRig.as     真实太阳位置 → 光/雾/夜色；天穹球
src/city/Traffic.as    2100 辆 × 8–14 m/s，按车道总长等距撒点 + 车底暗带
src/city/Crowd.as      1260 个行人 × 摆臂，沿人行道走
src/city/NycPanelState.as 面板模型（作者单位：小时 / 米 / 0..1），面板与键盘的唯一真值
src/city/NycPanelView.as  asaotui 面板描述（render() 返回新 Node 树，靠 key 复用控件）
src/city/DynMesh.as    定容每帧重写 mesh（车体 / 车窗 / 人身 / 人头）
```