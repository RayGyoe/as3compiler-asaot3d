# 上海 · 一江两岸（Shanghai）

写实电影感上海滨江与街区体验，基于 **asaot3d 纯原生着色器通道**（`native-shader` → `NativeShaderRenderer`，原生 D3D12 HLSL 与浏览器 WebGL2 GLSL 直通，无 AGAL 回退），结合 **Blender 5.2 纯代码建模地标** 与 **真实 OSM 城市底盘**。

![陆家嘴灯光秀与 500 无人机编队](shots/lujiazui-show-drones.jpg)

## 1. 场景范围与三大招牌体验

### 空间范围
- **核心滨江两岸**：外滩万国建筑群（海关钟楼、汇丰银行绿穹顶、和平饭店铜绿顶等）、陆家嘴三件套（上海中心 632 m 扭转幕墙、环球金融中心开瓶器风洞、金茂大厦宝塔退台）与东方明珠、豫园湖心亭与九曲桥、外白渡桥与苏州河口、北外滩白玉兰广场、南浦大桥。
- **西核「武康路—静安寺梧桐区」高细节区**（约 2.4×3.2 km 街区底盘）：武康大楼、静安寺金顶大殿与钟鼓楼（真实比例、闹市高楼环抱），与一江两岸通过真实 OSM 路网贯通。
- **OSM 底盘规模**：**49,167 栋建筑**（含屋顶类型与立面材质桶）、**10,768 条道路**、黄浦江与苏州河闭合水面、陆域与公园面片、15 个 Blender 手工地标模型（`models.bin` 合计 38,092 三角形 / 114,276 顶点，运行期合并为 **20 个原生材质桶 / 20 draw calls**；静态城市+地标材质桶为 42，叠加车/人/船/机、程序化贴图与停止线/斑马线独立材质后全场景 `nativeMaterials=85`，仍在 `≤90` 预算内）。

### 三大招牌
1. **两岸灯光秀 + 500 架无人机编队**
   - 三件套幕墙与东方明珠 LED 主题色波带在 **ACES 色调映射后的 sRGB 显示空间**混色（避免线性高光经 ACES 漂成粉白、避免幕墙探针后期混白）；窗灯在灯秀期间自动压暗凸显轮廓，陆家嘴泛蓝、外滩暖金对比鲜明。
   - 500 架无人机（`DynMesh` 单 draw call 实例化，相机朝向 `glowOrb` 径向光晕精灵 + 四元数 `iRot` 朝向相机；编队点集补齐至整 500 点并加取模保护）每 15 秒自动轮换 **4 种编队**：双螺旋光柱 → 白玉兰五瓣花开 → 东方明珠幻影 → 陆家嘴天际线与五角星。光晕采用 3.8 m 紧凑尺寸、近相机 22–67 m 平滑淡出且跳过镜面反射通道，避免近处大加法精灵叠白与片元过载。`J` 联动开关灯光秀与无人机，`K` 单独开关无人机编队（关闭时立即隐藏，绝不留一江彩色悬停方块）。
2. **游船 / 轮渡夜游 + 船笛**
   - 10 艘观光游轮（含 0 号玩家船「黄浦江游览1号」）沿黄浦江中心线偏置右航道往返（端点减速掉头），`2 × nF`（6 艘）轮渡沿 3 条真实轮渡航线双向往返、到岸平滑停靠。船体有暖金舱窗灯带、红白桅灯与红绿舷灯，江面实时平面反射倒映船灯与两岸灯秀。
   - `B` 触发最近船只船笛（「长—短」低频 82.4 Hz / 123.5 Hz 和弦 + 泛音，`loadPCMFromByteArray` 合成 PCM，无需外部音频文件）并闪烁该船舷窗灯。原生无音频设备或 Web 端 `Sound.play` 返回 null 时自动置 `available=false` 优雅关闭声音，绝不抛错或刷异常。
3. **平流雾穿云 + 黄梅雨夜**
   - 平流雾为程序化团块云隙噪声层（非整屏死白）：高空机位俯瞰云海、陆家嘴三件套刺破云层（`P` 切到「平流雾穿云」，时刻 06:39）；也可 `F` 单独开关雾层。
   - 黄梅雨夜（预设 3）：相机跟随圆柱内壁斜雨幕（`Material.DoubleSide` 双面条形雨丝贴图，Park–Miller 伪随机无周期条纹）+ 低层深色薄雾 + 外滩万国建筑暖金泛光与江面金色倒影。雨声同为 PCM 合成循环环境音。

### 车 · 人 · 船 · 机全细节与程序化贴图（精修版）

全部贴图均为 `CityTextures` **运行期程序化绘制的 POT（宽高均为 2 的幂）`BitmapData`**（无 AI 生图、无外部下载图片素材、无 `Error #3682` 非 POT 风险），并严格通过 `CityNativeSet` 原生镜像通道同步 `map` / `emissiveMap` / `alphaTest` / `side` / `blending`；动态材质统一以 `shdyn-` 命名前缀，避免被立面 LED 灯秀和景观泛光整体染色。

- **底层几何与批次（`DynMesh`）**：除 `SHAPE_BOX` 外新增 `SHAPE_TAPER`（梯形收腰舱体）、`SHAPE_CYL_Y`（16 边立圆柱）、`SHAPE_CYL_X`（12 边横置滚轮，侧面环形 UV）、`SHAPE_HULL`（尖头外飘船体，叉积校验外法线）、`SHAPE_CONE`（雨伞伞面）、`SHAPE_QUAD`（2 三角贴字面片/广告字牌/轮毂盖/辐条车轮，杜绝薄盒顶面字拉伸）与 `SHAPE_PLANE_XZ`；支持每实例四元数旋转 `iRot` 与 `iColor` 染色（原生 D3D12 HLSL 与 WebGL2 GLSL 共用同一 `CityNative` 着色器源），空批次自动隐藏不占 draw call。所有文字/标牌一律走 `SHAPE_QUAD` 面片。
- **车（`ShTraffic`）**：3000 辆容量（含公交与双层巴士 142 辆），按相机焦点 105–540 m 环带流式重刷 + 热车道加权 + 三级 LOD（<265 m 全细节 / <580 m 标准 / <960 m 简化），远离焦点 880 m 外无缝重刷回相机周边道路。车型含轿车、上海出租（薄荷绿/强生黄）、城市公交与红色双层观光巴士：梯形玻璃舱、带高光金属漆感车漆贴图、镀铬前后格栅与灯组面片、蓝牌/新能源绿牌、出租门标（`shTaxiDoor`）、立体顶灯壳+前后 TAXI 字牌（或公交 LED 线路牌）、alpha 镂空 5 双辐合金轮毂盖（`hubAlloyDisc`）随轮滚动、公交发光窗带（`busWindowBand` / `busWindowGlow` 含乘客剪影）、车头夜间光池、刹车灯增亮与软接地阴影。配套 `ShRoadPaint` 静态合并主干车道标线（白虚线 + 双黄中心线，2 个静态网格仅 2 draw calls，路口前 5.5–7 m 提前收笔，隧道与步行街自动跳过）。

  - **红绿灯停走与车际跟车刹车（本轮新增）**：在 OSM 有向车道图上自动推导信号控制实体路口——核心与武康西核范围内 26 m 节点聚合 + 末段航向主轴二分（对向同相位）选出最多 **170 个信号路口 / 约 596 个进口方向臂**；配时为错峰两相位（绿 25 s / 黄 3 s / 全红 1.5 s，周期 59 s）。每个进口在停止线前铺设白色停止线与 9 道斑马线（合并为 1 个静态网格 `sh-paint-stop-zebra`），路口右侧 9.2 m 处立灯杆并伸出 17.5 m 悬臂横臂、正对各车道上方挂 3 组竖排红/黄/绿高亮灯盘（实例化绘制，仅焦点 420 m 内生成）。**红灯**在停止线前平滑刹停并有硬限位绝不越线；**黄灯**按舒适制动距离 `v²/8.8 + 3 m` 决定刹停还是冲过；车头越过停止线后不在路口内急停。**车际跟车采用 IDM**（自由流加速度项 + 净间距/接近速度交互项，期望静止净距 1.5 m、期望时间头距约 1.1 s）并叠加 0.4 m 硬防追尾钳制、弯道减速、跨路口下一条车道入口前车预判与「路口内禁停」（下游车道入口拥堵时在停止线前刹停，不压斑马线、不往前瞬移；同子车道每帧最多 1 辆车并入新边）。宽路按车速划分 4 条横向子车道（步距 2.75 m / 次宽 1.85 m / 窄路 0），车辆平滑横移归位并只跟随同横向子车道的前车，红灯前自然排成多列并排车队；刹车或低速停车时尾灯自动增亮（含巴士），里程表只按真实位移计轮滚。玩家出租/单车在模式 2/3 下作为移动障碍物被 NPC 跟随刹停避让（玩家空踩油门或不转向时若停在车道内，同横向车道的后车会排队跟随）。

- **人（`ShCrowd`）**：2000 人池、900 上限段配额改为**分区保底配额**（外滩核心 380 / 其他滨江 280 / 南京路步行街 180 / 武康—淮海路 140，合计上限 1120 段），同屏活跃绘制实测 170–650 人。近景 17 部件关节小人共用 `pedCloth` 织物纹理：头发/帽檐、颈、衣袖、躯干、手掌、裤腿与鞋子，走路摆臂/摆腿/屈膝动画；约 36% 站立观景者面朝黄浦江观景；黄梅雨天 72% 行人撑彩色伞（`SHAPE_CONE` DoubleSide + 伞杆）并带接地软阴影。玩家 1 号模式直接复用同一高精度关节行人绘制，不再出现两套简化小人重叠。
- **船（`ShBoats`）**：10 艘观光游轮 + 6 艘轮渡全部采用尖头外飘船体贴图（`shipHull` 钢板肌理 + 红水线）、柚木甲板纹理（`woodDeck`）、3 层客舱贴图（`shipCabinWall` 金属框玻璃窗 + `shipCabinGlow` 发光窗含乘客剪影，船笛触发时 `emissiveIntensity` 联动闪烁）、玻璃驾驶室、栏杆、救生圈、立圆柱烟囱与桅杆、五星红旗（DoubleSide）与船名铭牌（`shipNameCruise`/`shipNameFerry`）、LED 甲板轮廓灯带、红绿航行灯与桅灯；船尾拖出乳白泡沫尾迹（`wakeFoam` 法线混合，船尾入流与两侧 22% 宽度及远端均做 smoothstep 宽余弦渐变，水面无硬边亮矩形）。
- **飞机与直升机（`ShPlayer` / `ShAirFleet`）**：
  - 玩家模式 4 直升机：整体梯形玻璃座舱罩 + 圆润前锥 + 单段锥形尾梁（取代多段阶梯方盒拼接）、红尾翼/平尾、4 叶主旋翼 + 半透明模糊盘、绕 X 轴尾桨、滑橇起落架、`heliLiverySh`「上海通航」机号贴花面片、航行灯/防撞灯/机腹探照灯与随速度俯仰。
  - 背景机群（`ShAirFleet`）：5 架同规格观光直升机沿黄浦江河道走廊 178–230 m 往返巡航；3 架上单翼塞斯纳式观光固定翼飞机（16 边圆筒机身 + 尾锥、22 m 翼展红翼尖、舷窗带+风挡、`heliLiverySh` 拉花、螺旋桨+模糊盘、固定起落架与翼尖红绿航行灯）在陆家嘴西侧安全空域 372–420 m 绕环飞行（不穿越超高层塔楼）。
  - 玩家模式 2 薄荷绿上海出租拥有全套车漆/玻璃/前后格栅/车牌/门标/顶灯/四轮轮毂/倒车白灯细节；模式 3 哈啰青共享单车采用 alpha 镂空 12 辐条轮圈（`bikeWheel`）、分列前轮两侧不穿插轮辐的双腿前叉、三角管式车架、挡泥板/链罩、车筐与车灯，骑手配俯身骑行姿态、头盔及 **2 骨骼解析 IK 双腿踩踏板**（双脚始终贴踏板不滑步）。
- **碰撞与运动模型说明**：几何造型为高精度多部件硬表面拼接（非外部 glTF 骨骼蒙皮模型），地面物理仍为平面贴地 + OSM 建筑多边形碰撞滑动。

## 2. 五种玩家模式、相机与中文界面

| 按键 | 功能 |
|---|---|
| `0`（无 Shift） | 返回自由观景相机（恢复当前机位自由环绕） |
| `1` | **行人漫步**：外滩观景平台滨江步道（出生点自动避开行道树冠与建筑轮廓），WASD 相对视角移动，`Shift` 快走，有摆腿摆臂动画与追逐相机 |
| `2` | **外滩驾车**：薄荷绿上海出租车，自动吸附到中山东一路公交干道且避开树木，油门/刹车/倒车与速度相关转向，车头灯/红色尾灯/顶灯，建筑多边形碰撞滑动，追逐相机遇树冠自动抬升防遮挡 |
| `3` | **武康单车**：青蓝共享单车 + 骑行者，出生在武康大楼旁机动车可通行街道，建筑多边形碰撞 |
| `4` | **低空直升机**：三维飞行（W/S 前进后退、A/D 转向、空格/E 上升、Q/C 下降、Shift 加速），旋翼高速旋转动画 + 红绿白航行灯，30 m 至 1150 m 高度限制与追逐相机 |
| `5` | **浦江游船**：驾驶 0 号「黄浦江游览1号」（W/S 加减速倒车、A/D 转向，河道可航行宽度约束在中心线 ±74% 半宽内防搁浅），初始位于外滩弯道正对东方明珠与陆家嘴天际线 |
| `W/A/S/D`、方向键 | 自由相机平移（在玩家模式为玩家移动输入） |
| 鼠标拖拽 / 滚轮 | 环绕相机（玩家模式为绕玩家环绕） / 推拉视距 |
| `V` / `Shift+V` | 下一个 / 上一个机位（10 个预设机位） |
| `Shift+0..9` | 直接跳到第 `0..9` 号机位 |
| `P` | 循环切换 5 个招牌预设：晴好黄昏（18:24 金橙晚霞）/ 璀璨灯秀 / 平流雾穿云 / 黄梅雨夜 / 正午晴空 |
| `[` / `]` | 时钟 −1 小时 / +1 小时 |
| `J` / `K` | 灯光秀+无人机联动开关 / 无人机编队单独开关 |
| `B` / `N` | 船笛（首次按 `B` 自动尝试开启声音）/ 船笛与雨声总开关（默认关） |
| `L` / `F` / `R` / `G` / `T` | 景观暖金泛光 / 平流雾层 / 江面平面反射 / 阳光与 CSM 阴影（近中景代理 + 远景高度图遮荫） / 后处理调色风格或 tone 模式 |
| `M` / `H` | 左下角实时小地图开关 / 隐藏或显示中文面板与小地图（纯显示切换） |
| `Z` | 循环镜头风格：标准跟随 → 第一人称 POV（步行/驾驶舱/机头视角，带速度 FOV）→ 低角度动感；在非玩家模式按下自动进入模式 2 |
| `U` | 黄浦江航拍自动导演：绕外滩—陆家嘴江面平滑巡航（任意 WASD/鼠标操作自动接管退出） |
| `Tab`（或工具栏「地图 Tab」） | 打开/关闭全屏上海城市地图；滚轮以光标为中心缩放、拖拽平移、点左侧地标或地图空白处平滑飞行传送，`Esc` / `Tab` / 关闭按钮退出（模态期间屏蔽移动与机位快捷键） |
| `O` / `F8` / `F9` | 环境光遮蔽 GTAO 开关 / 线性 HDR 后处理总开关（关闭时回退旧直出路径） / 纯观景 HUD 显隐 |

### 中文 asaotui 面板与小地图
- 右侧紧凑固定行高面板（约 600 px 高，无 `ScrollViewWidget`，不需要 `aboveContent` 滚动 chrome）：时刻滑杆、5 个预设一键直达、8 个开关按钮、5 种玩家模式 + 自由观景、10 大机位一键切换、鸣笛按钮，实时用 `＞` 标记当前选中项。
- 面板按钮显式固定 `23 px` 高度、`fontSize: 11` 且激活标记使用**全角 `＞`（U+FF1E）**：ASCII `>` 会触发 SkParagraph 切换到西文回退字体导致整行 line-height 跳高、把底部按钮挤出屏幕，使用 CJK 内部字形彻底消除这一问题。
- 左下角小地图（`ShMinimap`）一次性把 `city.bin` 水面、公园、分级道路、金色地标烘焙成 `BitmapData` 底图，每帧仅重绘轻量 overlay（黄色相机视向扇形、青色船只实时位置、无人机编队锚点圆环），**点击小地图任意位置自由相机直接传送至该处**。

- 屏幕 HUD（`shcity/ShHud.as`，纯显示层不拦截拖拽，仅顶部 5 个胶囊按钮可点）：顶部品牌 + 按帧率分色 FPS 角标、可点击顶部工具栏（镜头/航拍/地图/环境光/HDR）、右下速度/海拔仪表卡（10 Hz 节流）、底部随模式切换的上下文按键提示条、左上地标/位置徽标与顶部 2 秒淡出的操作 toast。
- 全屏城市地图（`shcity/ShCityMap.as`，`Tab` 打开）：首次打开时一次性烘焙 2048×2048 底图（公园、18 m 以上建筑体块、黄浦江/苏州河水系、三档分级道路），平移缩放只对 `Bitmap` 做矩阵变换、绝不重绘位图；金色地标标签带 4 向候选避让防重叠，叠加相机视向扇形、比例尺与视口裁剪；点击传送走平滑相机飞行（`startFlyTo`）。

## 3. 数据、Blender 模型与许可

- **地理数据**：© **OpenStreetMap contributors**，数据遵循 **ODbL 1.0**（Open Data Commons Open Database License）。所有坐标在离线生成阶段统一转为 WGS-84 米制平面投影（局部东/北坐标映射到世界 `(x, -z)`，Y 向上，单位均为米），再烘焙进 `assets/shanghai/city.bin`（`SHC1` 大端 v1）。
- **地标建模**：15 件地标全部由 `apps/shanghai/blender/build_landmarks.py` 纯 Python 脚本在 Blender 5.2.3 中程序化建模并导出 glTF `.glb`，**未下载任何现成模型、未使用 AI 生图贴图**；经自研 `tools/pack-sh-models.cjs` 离线烘焙成预分块、非索引顺序绘制的 `SHM1` 网格包（`assets/shanghai/models.bin`）。不依赖运行时 `GLTFLoader`（后者会走 AGAL 材质管线）。每个地标的精确世界锚点、yaw、canon 尺寸、面数与坐标/UV 契约见 [`docs/dimensions.md`](docs/dimensions.md)。
- **字体**：Web 端中文面板使用 MiSans 子集字体 `assets/shanghai/fonts/Shanghai-UI.ttf`（仅 **76 KB**，含上海源码出现的全部 321 个码点），由 `apps/shanghai/tools/subset_ui_font.py` 从仓库内已有的 `as3compiler/examples/air-native/fonts/MiSans-Regular.ttf` 用 `fontTools` 生成；MiSans 遵循小米官方免费商用字体许可。Latin HUD 仍使用画廊自带的 `Arial.ttf`。

## 4. 复现构建与测试命令

> 本机 bash 若精简 PATH，先执行：
> `export PATH="/d/Program Files/Git/usr/bin:/d/Program Files/Git/bin:/c/Program Files/nodejs:$PATH"`
> 以下命令除特别注明外，默认从 `asaot3d/` 根目录运行。

### ① OSM 城市底盘 `city.bin`
```bash
node tools/gen-shanghai.cjs        # 从 OSM PBF 生成 assets/shanghai/city.bin 与 meta.json
```

### ② Blender 地标建模与 `models.bin` 打包
```bash
"D:/Program Files/blender-5.2.3-windows-x64/blender.exe" -b -P apps/shanghai/blender/build_landmarks.py
node tools/pack-sh-models.cjs     # 产出 assets/shanghai/models.bin（15 件、38,092 三角形）
```

### ③ Cycles 概念图渲染（可选，用于与引擎同机位对拍）
```bash
"D:/Program Files/blender-5.2.3-windows-x64/blender.exe" -b -P apps/shanghai/blender/render_concepts.py
# 输出 docs/concept/concept-1..5-*.png（AgX Medium High Contrast，相机与引擎 5 个机位 1:1 对齐）
```

### ④ 原生构建与确定性回读截图
```bash
bash apps/shanghai/build.sh aot
# 原生 exe 通过 NTFS junction apps/shanghai/assets -> <asaot3d>/assets 读取真实资产，无额外拷贝

# 截图回读（run-dump.cjs 自动写 boot.txt、截指定帧、结束清理 boot.txt 并杀掉进程树）
# --view 0..9  --preset 0..4  --ui 显示面板与小地图  --mode 0..5 指定玩家模式  --frame 指定回读帧
node apps/shanghai/tools/run-dump.cjs --out ../temp/sh-demo.bmp --view 0 --preset 1 --frame 120
```
`Shanghai.exe` 正常启动时（`assets/shanghai/boot.txt` 不存在）默认进入 `view 0 + preset 1 + 显示中文面板与小地图`。

shade.bin（8 m 城市高度网格，`ShSunShadow` 远景日照遮荫用，`city.bin` 就绪后可离线重生成，默认参数直接读 `assets/shanghai/city.bin` 并写 `assets/shanghai/shade.bin`）：

```bash
node apps/shanghai/tools/gen-shade-height.cjs
```

### ⑤ Web 打包、官方 verify 与真 Chrome 键盘验收
```bash
# 生成约 91 KB 子集字体（自动扫描 src 下所有 .as 的中文字符，依赖 Python fontTools）
python apps/shanghai/tools/subset_ui_font.py

# 包装构建（内部调用 build-web.cjs --only shanghai，随后把子集字体追加进 FONT_URLS，不改动 build-web.cjs）
node apps/shanghai/tools/build-sh-web.cjs

# 官方 Web 验收（headless Chrome + WebGL2 启动检查与截图）
node tools/verify-web.cjs --only shanghai --shots

# 真 Chrome（默认 headed 有头模式，--headless 可切无头）CDP 真键盘事件验收：
# 覆盖 J/K/V/L/B/N/1..5/0/Shift+5/P/[、M/H 像素差断言，以及 Tab/Esc 全屏地图、Z/U 镜头与航拍、O GTAO、shade.bin 加载与零异常断言（29 项）
node apps/shanghai/tools/verify-web-input.cjs
```

## 5. 实测验收记录

### 5.1 最新实测（2027-01-03：对标 `nyc-m36` 的线性 HDR 与体验层对齐）

- **线性 HDR 主链**：场景先渲到 `rgbaHalfFloat` 线性 RT（默认 `renderScale = 0.85` 内部解析度，末端经 FSR1 EASU/RCA 上采样到背缓冲），物理天空 `ShSky`（大气散射、太阳盘与程序化云层、按时刻曝光自适应）、深度预 pass 驱动 `ShAo`（GTAO 屏幕空间环境光遮蔽）、`ShPost`（Bloom + AgX/ACES 类色调映射 + 5 种预设 LOOK + 暗角/锐化）。
- **双级联 CSM + 远景城市高度图阴影（`ShSunShadow`）**：近中景 PCSS 代理几何级联（`G` 键开关），远景与全城静态遮荫由离线生成的 `assets/shanghai/shade.bin`（`SHH1`，2213×2019，8 m 网格）提供，原生与 Web 均自动加载（Web 打包进 `index.data` 并解压成高度纹理）。
- **为什么单独做纯 native 深度预 pass**：城市场景混用了 `CityNative`/`ShaderMaterial`（native 通道）与少量 `MeshStandardMaterial` 地面/江面（agal 非 native 通道）。后端 `setRenderTargets(..., nativeDepth)` 下两类 draw 使用的 DSV 不同会导致深度错配；因此管线用纯 native 预 pass 写 `_sceneDepth` 供天空/ GTAO 采样，主 `RenderTarget` 色彩 pass 用 `setRenderToTexture` 统一 `rtDepth` 供两类材质做深度测试。平面镜反射改为持久 sRGB RT + 30 Hz 隔帧更新，主材质在线性 HDR 尾段按 `srgbToLinear` 转回后线性混合。
- `nativeMaterials` 仍保持 **85**（预算 ≤90），`CityNative` 片元 sampler 数 **13**（≤16 WebGL2 上限）。

**原生 D3D12 实测（`Shanghai.exe` AOT 编译，`build.sh aot` 通过）**
- 70 秒跨预设连续长测（`ASC_GPU_DUMP` 回读分辨率 2139×1295，`renderScale=0.85` + FSR1 上采样，中文 asaotui 面板 + 新 HUD + 小地图全开）：从璀璨灯秀夜景出发，运行中四次按 `P` 依次切换至平流雾晨光/黄梅雨夜/正午晴空/晴好黄昏预设，`msAvg` 稳定在 **17.31–19.19 ms（52.1–57.8 FPS）**；3600 帧窗口内活跃车辆最高 2945 辆 + 公交 166 辆，全程 `redCross=0`、**0 shader 编译失败、0 `Stage3DApp frame error`、0 device-lost**。
- 真 Win32 窗口发键实测：`Tab` 打开全屏地图（`Shanghai city map open` 日志与回读画面确认）、`Esc` 关闭（`Shanghai city map closed`）、`Z` 切至驾驶舱第一人称 POV（`Shanghai camera style 1`）、`U` 开启航拍导演（`Shanghai aerial director on`）、`F8` 关闭并重新开启 HDR 后处理（`Shanghai HDR post off` → `on`），回切画面完整恢复。
- `nativeMaterials` 仍为 **85**（预算 ≤90），未改动 NYC、`kit`、`seam` 或编译器共享后端代码。

**Web（WASM + WebGL2，真 Chrome 默认 headed 实测）**
- `node apps/shanghai/tools/build-sh-web.cjs` 构建通过（输出目录约 27.76 MB 未压缩口径，含新增后处理模块与 `shade.bin` 预加载数据包）；子集中文字体 `Shanghai-UI.ttf` 约 **90.7 KB（395 码点）** 自动扫描全部 `src/**/*.as` 中文字符串，新 HUD、toast 与全屏地图中文标注在 Web 上正常显示。
- 扩展后的 `apps/shanghai/tools/verify-web-input.cjs`（原 23 项全部保留 + 新增 6 项）**29/29 PASS**：新增断言覆盖 `Tab` 打开全屏地图（日志 + 前后截图平均像素差 74.36 > 20）、`Esc` 关闭地图日志、`Z` 切 POV 镜头日志、`U` 航拍开/关日志、`O` GTAO 关/开日志、以及 `shadeGrid loaded 2213x2019`（`shade.bin` 在 Web 端成功解压并绑定）；全程 **0 帧错误、0 shader 编译失败、0 未捕获异常**，实测帧耗时 `msAvg≈18.4–19.8 ms`（约 50–54 FPS，HUD 计数显示 55 FPS）。

### 5.2 历史验收记录（2026-12-31，含贴图与细节精修轮）

- **原生 D3D12**：`build.sh aot` 编译通过；多机位/预设/玩家模式截图回读全部满足 `failed to compile = 0`、`Stage3DApp frame error = 0`、`#3682` = 0。初始化日志：`buildings=49167 roads=10768 landmarksDraws=20 landmarkTris=38092 drawMeshes=647 nativeMaterials=85 parseMs≈22 postBuildMs≈210`（`nativeMaterials=85` 仍低于 `≤90` 预算；信号控制器加载后 `postBuildMs` 约 210 ms）。车流池 3000 辆（公交/双层 142 辆），行人同屏活跃 170–650 人；模式 1 行人（黄昏滨江）、模式 4 直升机（日间陆家嘴上空）、模式 5 游船（夜景江面）与日间主干道路标、雨夜滨江雨伞、武康路人群等多个机位在 `2139×1295` 回读分辨率下 `frame=300` 实测 `msAvg=16.57–16.66 ms`（**稳定 60 FPS**）。
  - **GPU TDR 边界如实记录**：本机 GPU 偶发 D3D12 `DEVICE_HUNG (0x887a0006)` TDR（与特定高空视线方向/提交时序相关，普通玩法机位实测发生率低但非零）；发生后后端在 250 ms 自动重建 GPU 设备并恢复渲染，进程**不会崩溃退出**（前序已在 `as3compiler/vendor/stage3d_d3d.cc` 落地 `+21/-2` 的最小防崩补丁：NULL `device` 解引用防护 + 描述符缓存按批重置，已通过 `as3compiler` 43/43 单测与 NYC 对照验证）。TDR 刚重建后的极短窗口内阴影图/反射探针尚未重画，画面可能短暂偏暗，随后恢复。测试中还实测确认「近距离 8.2 m 大尺寸加法无人机光晕叠加」会放大片元负载并造成近处白茫茫叠加过曝，收敛为 3.8 m + 近距淡出后明显改善。
- **Web（WASM + WebGL2）**：
  - 包体积：`index.wasm` 12.23 MB（12,227,026 B）+ `index.data` 15.52 MB（15,519,962 B，仅含 `city.bin` 11.86 MB + `models.bin` 3.66 MB；所有贴图运行期程序化生成，`boot.txt` 打包前删除，已校验不含 `boot.txt`）+ `index.js`（192,963 B）+ `index.html`（4,558 B），目录合计 **26.65 MiB（27.94 MB 十进制）原始未压缩**，较上轮精修后仅增 **0.06 MiB**；全目录 `gzip -9` 合计 **10.80 MiB（11.32 MB 十进制）**（wasm 3,965,465 B + data 7,306,223 B + js 45,809 B + html 2,379 B）。按线传输口径远低于 24 MB 预算；未压缩口径超 24 MB 主要来自 `float32` 坐标 `city.bin` 与 Skia/ICU 固定 wasm 底包。浏览器 `boot.txt` 404 走 `loadBootConfig` 默认回调以 `view 0 / preset 1 / mode 0` 干净启动。
  - 真 Chrome（headed）CDP 真键盘验收 `apps/shanghai/tools/verify-web-input.cjs` 最新一轮 **23/23 PASS**：`J/K/B/N`、`V`、`L`、`1..5` 与 `0`、`Shift+5`、`P`、`[` 与 `W` 持续移动语义日志全部命中；`M` 小地图隐藏/恢复像素差 `69.6 / 0.2`、`H` 面板隐藏/恢复像素差 `140.1 / 0.0`；全程 0 帧错误、0 着色器编译失败、0 未捕获异常。
  - Web 实机渲染与特写截图（`temp/sh-web-input/`）验证：夜景灯秀 + 彩色无人机螺旋光环 + 发光客舱游船与柔和白尾迹、日间外滩多车道密集出租车（TAXI 顶灯、蓝/绿车牌、车标贴图、玻璃舱）+ 白虚线双黄线、日间玩家游船柚木甲板与乘客剪影舷窗均正确渲染；Web HUD 实测 **59–60 FPS**，中文面板与小地图正常，所有按钮保持在面板内不溢出。

## 6. 五组概念图 ↔ 引擎同机位对拍

相机参数与引擎 `VIEWS` 严格 1:1（FOV 55°，垂直适配）。下图左列为 Blender Cycles 概念设定图，右列为引擎 `ASC_GPU_DUMP` 实测回读：

![五组 A/B 对照总览](docs/concept/ab-compare-sheet.jpg)

| 场景 | 左（Cycles 概念图） | 右（引擎同机位截图） |
|---|---|---|
| 陆家嘴灯光秀 | `docs/concept/concept-1-lujiazui-show.png` | `docs/concept/engine-1-lujiazui-show.png`（view 0 / preset 1） |
| 外滩万国泛光 | `docs/concept/concept-2-bund-heritage.png` | `docs/concept/engine-2-bund-heritage.png`（view 1 / preset 1） |
| 外白渡桥河口 | `docs/concept/concept-3-waibaidu-bluehour.png` | `docs/concept/engine-3-waibaidu-bluehour.png`（view 3 / preset 1） |
| 豫园湖心亭 | `docs/concept/concept-4-huxinting-lanterns.png` | `docs/concept/engine-4-huxinting-lanterns.png`（view 5 / preset 1） |
| 静安寺金顶 | `docs/concept/concept-5-jingan-goldroof.png` | `docs/concept/engine-5-jingan-goldroof.png`（view 7 / preset 0） |

`docs/concept/ab-1..5-*.png` 为逐组左右并排大图。

## 7. 与初版 PLAN 相比的已知边界（如实说明）

- 已完整落地：15 件 Blender 地标、49k 建筑 OSM 底盘与交通、10 游轮+6 轮渡与船笛雨声、4 组 500 机无人机编队、三件套灯秀 sRGB 混色、平流雾团块云隙与黄梅雨夜雨丝、5 种玩家模式与建筑多边形碰撞、中文 asaotui 面板与小地图点击传送、Web 打包与真键盘全绿。
- **未做/简化项**：已具备红色双层观光巴士、上海出租（含门标/顶灯/车牌/轮毂）与详细关节行人/共享单车 IK 骑行模型；仍未做外卖骑手独立制服、海关钟声与人群江风（声音为船笛+雨声两种）、无人机汉字拼字编队（4 组几何编队轮换）。动态载具/人物为高精度多部件硬表面拼接而非外部骨骼蒙皮网格；地面运动贴地高度固定、建筑多边形防穿墙，未做桥墩级精细物理。**交通信号与跟车已实装**（见 §2 车条目）：实测 3600 帧（60 s）连续运行 `redCross=0`（0 闯红灯）、最小净间距统计 14 个窗口全部为正（`0.8–6.4 m`，0 叠车）、红灯候驶车辆数呈清晰蓄车/绿灯消散周期（峰值约 784 辆后降至 339 辆），主体 `msAvg≈16.6 ms`（满 60 FPS），满流高峰段 17.0–17.2 ms（约 58–60 FPS）；Web 真 Chrome 信号初始化 `signals=170` 正常加载、23/23 键盘与渲染验收通过、模式 2 下 HUD 54–60 FPS。交通信号仍有的如实边界：布点为算法推导的 170 处主要路口（非全路网每个交叉口都有灯）、不含左转箭头专用相位、行人横道灯联动未接入、玩家手动驾车不强制受灯约束（NPC 会把玩家当障碍刹车，玩家闯红灯不会被系统处罚）；偶发 GPU TDR 边界见 §5（本机自定义高亮日间视角第 60–120 帧有概率 `DEVICE_HUNG`，设备重建后偶发落到 Microsoft Basic Render Driver 软光栅导致低帧率，均为后端/本机边界）。Web 端 `Sound.loadPCMFromByteArray` 当前运行时不产出可用 `SoundChannel`，故 Web 船笛表现为视觉舷窗灯闪烁 + 静默降级（原生桌面端为实际 PCM 声音）。
- **性能预算说明**：场景 `nativeMaterials=85` 仍低于 P2/P3 设定的 `≤ 90 / ≤ 120` 上限；帧率在高分辨率回读下稳定在 60 FPS 左右（首次切新预设或首次真 Chrome 冷启动时会编译少量 GLSL/HLSL 变体，随后缓存）。
