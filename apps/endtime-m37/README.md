# endtime-m37 · 时间的尽头（THE END OF TIME）

单文件 three.js 参考 `temp/index.html`（《时间的尽头 · THE END OF TIME》——一个吞噬时间本身的
黑洞）的 asaot3d 移植。参考用 WebGL2 + `GL_POINTS` + 实例化 + 生成式 WebAudio；这里**没有点图元、
没有 `gl_PointSize`、没有实例化、没有 `normalMatrix`、没有音频 API**，全部走**原生 shader 通道**
（GLSL ES 3.00 由 `stage3d` 编成 HLSL/Metal），as-aot 直出原生可执行文件。

AGAL 回退**不存在**：`features = native-shader` 必需，`EndTimeM37.createScene()` 拿不到原生通道
直接抛错并指明 `--features native-shader`——同一份画面不允许第二套渲染器冒充。

```bash
./build.sh            # AOT（默认）：.as → C → EndTimeM37.exe，只编不跑
./build.sh aot --run  # 构建后直接运行
```

黑洞（事件视界 + 光子环）+ 开普勒剪切吸积盘（多普勒增亮）+ 相对论喷流；环绕的时钟环
（7 段 torus 弧、60 刻度、12 罗马数字 billboard、冻结秒针、130 翻滚四面体碎片）；30000 沙粒 +
900 尘埃 billboard 粒子；HDR bloom 后期（bright → 4 级高斯金字塔 → composite：色差 / bloom /
flash / 暗角 / 颗粒 / ACES / gamma / 淡入）。1280×800 窗口，Windows / D3D12 后端约 60 fps。

## 文件

| 文件 | 职责 |
|---|---|
| `src/EndTimeM37.as` | 场景装配、HDR RT 链、轨道相机、鼠标力场、坍缩终局、倒计时 HUD、五项自检 |
| `src/EndShaders.as` | 全部 GLSL ES 3.00 着色器（背景 / 黑洞 / 光晕 / 盘 / 喷流 / 沙 / 尘 / 数字 / 后期） |
| `src/EndClock.as` | 时钟环：弧 + 刻度合并网格 + 罗马数字 billboard + 冻结秒针 + 碎片 swarm |

## 引擎约束怎么绕

| 约束 | 移植做法 |
|---|---|
| 没有点图元 / `gl_PointSize` | **视空间展开四边形**：`mv.xy += corner * halfWorld`，`halfWorld = pixelSize * (-mv.z) * uPointScale * 0.5`，`uPointScale = 2/(proj[5]*viewportH)`。种子打包进 `position.xyz`（seed.xyz）+ `uv.x`（seed.w），角点序号 `uv.y` ∈ 0..3 |
| 没有实例化 | 刻度（60）与碎片（130）各焊成一个**合并网格**，CPU 每帧重写顶点（nyc `DynMesh` 模式） |
| 没有 `normalMatrix`（也无 mat3 上传） | 旋转**烘进法线**（CPU 侧），只把 uniform scale 留在 `modelMatrix`；AUTO uniform 只有 `projectionMatrix/modelViewMatrix/modelMatrix/viewMatrix/cameraPosition` |
| 索引缓冲 16 位（≤60000 顶点） | 30000 沙粒四边形 = 120000 顶点 ⇒ 分 **2 块各 15000**（60000 顶点/块） |
| 自定义属性读零 | 只有 `position/normal/uv/color` 能绑（`ALIASES` + 按位置回退）；种子/角点全部塞进这四个槽 |
| additive 混合口径 | additive pass 输出**预乘 rgb、alpha=1**，使 three.js `AdditiveBlending`（sourceAlpha, one）与手工 `setBlendFactors("one","one")` 等价 |
| 采样器 wrap/filter | 住在**材质**上（`samplers: { name: 'repeat' }`），不在纹理上 |
| 深度语义 | `setDepthTest(mask, compare)` 第一参是**写掩码**；additive 透明用 `setDepthTest(false,"lessEqual")`（测开/写关），后期 pass 用 `setDepthTest(false,"always")` |

主场景走场景图 + `_nr.render(_scene,_camera)`（`AGALRenderer._applyMaterialState` 逐材质应用
culling/depth/blend）；只有后期 pass 用显式状态 + `drawNative(_quad, material)`。

## 交互

| 输入 | 行为 |
|---|---|
| 左键拖动 | 轨道旋转（damping 0.08，极角 0.30–1.48） |
| 滚轮 | 推拉（距离 26–140） |
| 鼠标移动 | 沙粒斥力场（y=0 反投影，r≤70 夹取） |
| 点击 | 涟漪 |
| `C` | 14 s 坍缩终局（熵增字幕 → flash 白屏 → 倒计时归零 → 复位） |
| `R` | 复位视角 |
| `M` | 声音（**未移植**，仅打一次日志，见下） |

闲置 4 s 后相机自转（`autoRotateSpeed 0.5`）。

## 自检（`afterFrame`，淡入完成后读回后台缓冲一次）

1. 场景非黑（mean luma > 1）
2. 中心光子环 / 吸积盘亮（center > 200）
3. 粒子 + bloom 覆盖 > 2% 像素（lum > 40）
4. 普朗克倒计时递减
5. 零 AGAL 回退（`RendererFactory.hasNativeChannel()`）

实测 **5/5 PASS**（mean 57.2、覆盖 66.3%、`calls=10`）。自检推迟到 frame 180（2.5 s 淡入完成、
`uFade=1`）才跑——淡入期间 composite 输出被 `uFade` 乘暗，过早读回会假红。

## 未移植（如实报明，不静默丢弃）

- **生成式 WebAudio**：as-aot 无音频 API。`M` 键只打一次日志说明本后端不支持，不假装播放。
- **中文 DOM HUD**：web 臂只注入 Arial，CJK 会渲染成豆腐块，故 HUD 文案用英文。
- **罗马数字**保留语言无关的 I/V/X 笔画（`BitmapData.fillRect` 光栅化，不依赖字体）。

## 本轮挖出并修掉的三个 D3D12 后端缺陷

移植首跑在 `makeTargets()` 崩（`Error #3684` / `DXGI_ERROR_DEVICE_REMOVED`），逐层定位到三个
**真缺陷**，均按 AGENTS §0 在根部修（`as3compiler/vendor/`），详见
`as3compiler/docs/zh-cn/native-shader.md` §7.15：

1. **深度纹理建了 RTV**：`createDepthTexture` 传 `renderable=1` → `isRT=1` → 对 D32_FLOAT 资源调
   `CreateRenderTargetView`（深度格式不能做 RTV）→ INVALID_CALL 移除设备。修：深度格式不建 RTV。
2. **PSO `DSVFormat` 硬编码 D24**：与离屏 D32/D16 深度附件不匹配 → `CreateGraphicsPipelineState`
   E_INVALIDARG。修：DSVFormat 随绑定的深度格式动态选择并纳入 PSO key（与 RTVFormat 同理）。
3. **HLSL VS↔PS varying 寄存器错位**：SPIRV-Cross 把 FS 输入结构从 reg0 紧凑排列，FS 只读 VS
   varying **子集**时同一 TEXCOORD 在两阶段寄存器不同 → linkage 失败。修：`align_hlsl_fs_inputs`
   把 FS 输入补齐到 VS 输出的寄存器序（同类型）。Metal 按 location 链接不受影响；nyc 的 FS 读全部
   varying 故此前未触发。

另：罗马数字 billboard 纹理**垂直翻转**（BitmapData row0=顶 vs GL v=0=底），`NUMERAL_FS` 采
`vec2(vUV.x, 1.0-vUV.y)`，否则 V 字形看起来像 Λ（I/X 上下对称故无恙）。

分歧 D236–D241、规则 R119–R123 见 `../../three-api-design.md` §40.7。