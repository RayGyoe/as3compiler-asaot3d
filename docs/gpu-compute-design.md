# GPU 通用计算（compute channel）· 设计文档

> 状态：**M0–M5 已实施**（设计 2026-12-27；实现 2026-12-28，见 §10 与 `three-api-design.md` §50）。
> 本文保留设计当时的原貌（「提议」字样是历史记录），落地后的实际形状、与提议的差异、实测与坑都在 §10。
>
> 依据：[`asaot3d/three-api-design.md`](../three-api-design.md) §45.1（引擎侧零基础设施的盘点）、
> `as3compiler/docs/zh-cn/native-shader.md`（原生着色器直通的设计）与
> `as3compiler/docs/zh-cn/native-shader-plan.md`（同一条链的施工图，体例对标对象）。

---

## 0. 一句话结论

给引擎补的是一条**最小可用的 compute 通道**：一个 `glCompute` 阶段（GLSL ES 3.00 /
`#version 310 es` 语义）经现成的 glslang → SPIRV-Cross 链翻到 HLSL `cs_5_0`（D3D12）与 MSL
`kernel`（Metal），在 AS3 侧以 `Context3DNative.uploadComputeProgram + bindStorageTexture +
dispatch` 三个调用驱动，**只做 storage texture 读写**（一进一出两张 `rgba32f` 足以覆盖 FFT 海面）
外加最小 storage buffer（只读）。**不给 WebGL2 假实现**（WebGL2 没有 compute shader）——
能力查询如实返回 false，seam 端报明缺能力。

---

## 1. 现状基线（活树证据，2026-12-27 核对）

| 层 | 事实 | 位置 |
|---|---|---|
| 交叉编译 | 只有顶点/片元两个 `TShader`：`glslang::TShader vshader(EShLangVertex)` / `fshader(EShLangFragment)`，产物是 VS+FS 一对（`spv` → SPIRV-Cross） | `as3compiler/vendor/shader_compiler.cc:160-190` |
| 交叉编译 | MSL 侧有 `normalize_msl_param_refs`（把参数改写成 `[[buffer(N)]]` 风格）、HLSL 侧有矩阵 `row_major` 补丁——两者都按「VS+FS 一对」写 | `shader_compiler.cc:290`、`:374` |
| 交叉编译 | `s3d_compile(ctx, key, vs, fs, err)` 与 D3D12 的 `s3d_compile_stage(ctx, src, entry, profile, …)`（PSO 期间缓存 32 条，key 含 `vs_main`/`ps_main` 与 `dv%02x`） | `vendor/stage3d_glue.mm:2021`；`vendor/stage3d_d3d.cc:2859`、`:433` |
| AS3 面 | `Context3DNative`（`--features native-shader`，`#if ASC_HAS_NATIVE_SHADER`）只有 `uploadProgram(vs, fs)` + `useProgram` + `setUniform*` + `setUniformBlock` + `bindTexture` + `setSamplerStateAtStage` + `setRenderTargets` + `setBackBuffer` + `drawTriangles(Instanced)` | `as3compiler/src/emit.ts:29734` 起（`uploadProgram`:29821、`bindTexture`:30135、`createTexture`:30250、`createDepthTexture`:30286、`setRenderTargets`:30336） |
| AS3 面 | 资源载体是编译期内建的 `Texture`（带 `gpu` 指针、`format` 字符串 `"rgba32f" | "rg16f" | … | "r16f"`），由 `as_s3d_create_texture_fmt(gpu, w, h, fid, renderable, mipmapped)` 建 | `emit.ts:29756-29770`（格式表）、`:30265` |
| C 缝 | `as_s3d_native_use / uniform / block / bind_texture / set_sampler_state / set_targets / layout` 七个助手；三臂各自导出同名符号（D3D12 `stage3d_d3d.cc`、Metal `stage3d_glue.mm`、WebGL2 `stage3d_webgl.cc`） | `as3compiler/src/runtime.ts:21868-21932` |
| D3D12 臂 | 只有图形 PSO 路径（`pd.pRootSignature = c->rootSig`，`:1527` → `CreateGraphicsPipelineState`，`:1651`）；单个命令列表（`c->list`，`D3D12_COMMAND_LIST_TYPE_DIRECT`，`:1833`）；有 `ResourceBarrier` 工具（`:800` 等）；**没有** `Dispatch`、compute root signature、UAV 状态转换（§45.1 已核） |
| Metal 臂 | `newRenderPipelineStateWithDescriptor`（`:1800`）、`setFragmentTexture:atIndex:`（`:2661`）……**没有** `newComputePipelineState` / `computeCommandEncoder` | `vendor/stage3d_glue.mm` |
| WebGL2 臂 | 原生着色器直通正常（`s3d_native_use/reflect/layout…`，`stage3d_webgl.cc:1746-2020`），**没有** compute 入口（WebGL2 规范本身就没有 compute shader） | `vendor/stage3d_webgl.cc` |
| 现成的验证通路 | 32F 目标 + 打包回读：`apps/tonemap-m41/src/TonemapM41.as` 的 `readFloat3`（`texelFetch` → 两字节打包 → 8 位后缓冲 `drawToBitmapData`） | `asaot3d/apps/tonemap-m41` |
| 需要它的负载 | ① D3D12 的 mip 生成目前是逐级 render pass（`as_s3d_generate_mips`）；② `ocean-m34` 的 4 级 FFT 全靠渲染目标多趟 pass；③ 粒子/模拟噪声；④ 未来 GPU 蒙皮/剔除 | `asaot3d/three-api-design.md` §45.1 |

---

## 2. 范围

### 2.1 做（第一版的范围，按「够 FFT 用」划线）

1. **第三个着色器阶段**：`glCompute`，`layout(local_size_x/y/z)` 读出并由 CPU 侧传给 dispatch。
2. **storage texture 写**（以及读写）：`layout(rgba32f, binding = N) writeonly/readwrite uniform image2D`，
   对应 D3D12 的 typed UAV（`RWTexture2D<float4>`）与 Metal 的 `texture2d<float, access::write/read_write>`。
3. **只读 storage buffer**（可选进第一版，见 §5 D-4）：`layout(std430, binding = N) readonly buffer`，
   D3D12 SRV，Metal `device const T*`；可写 buffer（UAV / `device T*`）放第二版。
4. **AS3 侧三个新调用**（提议命名，见 §3.1）：`uploadComputeProgram` / `bindStorageTexture` / `dispatch`，
   + 能力查询 `Context3DNative.isComputeSupported()`。
5. **D3D12 真机验收** + **Metal 只做源码对齐**（本机无 macOS 工具链，§6 写明对齐方式）。
6. **WebGL2 明确不支持**：能力查询 false + seam 端一次性诊断，不静默降级到「假装没事」。

### 2.2 不做（第一版）

- 异步计算队列 / 与图形工作重叠（D3D12 用同一条 `DIRECT` 命令列表顺序执行；Metal 同一 command buffer）。
- `gx` 间接派发（`ExecuteIndirect`）、子组操作（`subgroupAdd` 等）、mesh shader、ray tracing。
- 计算阶段里的采样器（`sampler2D` 采样纹理）：第一版只允许 `image2D` 存取与只读 buffer；要采样就自己 `imageLoad`。
- 顶点/片元阶段对 storage buffer 的读写（D3D12 需要额外的根描述符表，Metal 要改 argument buffer 写法）。
- 不改 `Context3D`（AGAL 路径）的任何行为；compute 只挂在 `Context3DNative` 上（与原生着色器同一门控 `--features`）。
- 不把 compute 做成 `ShaderMaterial` 的一种（那会污染 `NativeShaderRenderer` 的 draw 计划缓存，§46 R132）。

---

## 3. 接口设计（提议，尚未实现）

### 3.1 AS3 面（编译器内建，`#if ASC_HAS_NATIVE_SHADER` 下新增）

```as3
// 与 uploadProgram / bindTexture 同形：按反射名绑定，不暴露槽位。
var infoLog:String = native.uploadComputeProgram(glsl);          // 编译失败：infoLog 非空 + 返回 null 语义见 §3.2
native.bindStorageTexture(prog, "uFreq", freqTex);               // image2D 或 buffer 都按反射名
native.setUniform1f(prog, "uDt", dt);                             // 复用现有 setUniform*（反射表加 stage=2）
native.dispatch(prog, groupsX, groupsY, groupsZ);
native.dispatch(prog, 64, 1, 1);                                  // 直接派发，不需要 useProgram
```

- **为什么按名字**：现有 `setUniform*`/`bindTexture` 全部按反射名解析（`as_shader_find_uniform`、
  `as_shader_find_slot`），槽位号由 `s3d_native_layout` 在程序编译后一次性回填给 AS3；compute 沿用同一张表只是
  多一个 `stage = 2`（`0 = vertex / 1 = fragment` 之后的第三个常量），零新解析逻辑。
- **`bindStorageTexture(prog, name, tex)` 需要 `tex` 是 `Context3DNative.createTexture(..., renderable:true)`
  建的 `Texture`**（可写纹理要有 `ALLOW_UNORDERED_ACCESS` / `MTLTextureUsageShaderWrite`；现有 `renderable` 位正好是
  这个语义的载体，实现时直接复用，不新增参数）。
- **`dispatch` 自行 `useProgram`**：不需要调用方再 `useProgram(prog)`（compute 没有「当前图形程序」的概念，
  强绑会把 `NativeShaderRenderer` 的「当前程序」缓存打乱）。
- **能力查询**：`Context3DNative.isComputeSupported()`（静态）→ native 通道存在时 D3D12 = true、Metal = true、
  WebGL2 = false。seam 侧 `RendererFactory.supportsCompute()` 透出，缺能力时调用点自己决定退路（例如 FFT 回退到
  现成的多趟 render pass 实现）。

### 3.2 错误语义

- GLSL 不是 310 es / 用的是 `sampler2D` 采样 / 没有 `local_size_*` / 用了不支持的 storage 格式 ⇒
  `uploadComputeProgram` 的 `infoLog` 带**编译阶段名**（`compute`）与行号，且**不抛出**（与 `uploadProgram` 同形，
  调用方看 `infoLog`），`useProgram`/`dispatch` 再到一个未编译成功的程序上则抛 `Error`——
  与 `as_shader_require_ok`（`emit.ts:29863`）一致。
- WebGL2 臂：`isComputeSupported() == false`，`uploadComputeProgram` 抛 `ArgumentError("compute is not available
  on this backend (WebGL2 has no compute shaders)")`——**报明缺能力**，不返回假成功。

### 3.3 C 缝（runtime.ts 的 `as_s3d_*` 助手 + 三臂同名符号）

| 新符号 | 作用 | 备注 |
|---|---|---|
| `s3d_compute_use(ctx, src, err, errcap)` | 编译+反射 compute 程序、缓存 PSO | 返回反射表（uniforms / storage textures / storage buffers / workgroup size） |
| `s3d_compute_uniform(ctx, slot, f, n)` | 与 `s3d_native_uniform` 同型，`stage` 固定为 compute | 复用现有 CBV 上传路径 |
| `s3d_compute_bind_storage_texture(ctx, slot, tex)` | 绑定可写纹理 | D3D12：UAV 描述符 + 状态转换；Metal：`setTexture:atIndex:` |
| `s3d_compute_bind_storage_buffer(ctx, slot, bytes, n)` | 只读 storage buffer | 第一版可省（§5 D-4） |
| `s3d_compute_dispatch(ctx, gx, gy, gz)` | 派发 | D3D12 `Dispatch`；Metal `dispatchThreadgroups:threadsPerThreadgroup:` |
| `s3d_compute_available(ctx)` | 能力查询 | WebGL2 恒 0 |

新增符号**不放到 `Context3D`**，只在 `Context3DNative` 的 `#if ASC_HAS_NATIVE_SHADER` 段内调用；
默认构建（无 `native-shader`）里这些函数不存在（沿用 `SystemTrayIcon` 的门控先例）。

---

## 4. 各层改动点

### 4.1 交叉编译（`as3compiler/vendor/shader_compiler.cc`）

- 新增入口 `shc_compile_compute(src, …) → HLSL / MSL`：`EShLangCompute` + `glslang::TShader`，`configure()` 同一套
  `setEnvInput/Client/Target`（`SPIR-V 1.0`）；SPIRV-Cross 用 `spirv_cross::CompilerMSL` / `CompilerHLSL` 的
  compute 路径（`compile()`，入口改名 `cs_main` / `compute_main`）。
- **反射**：从 SPIR-V 的 `Resource` 收集 `StorageImage` / `StorageBuffer` / `UniformConstant`（workgroup size 在
  `WorkgroupSize` 装饰上，或直接读 SPIR-V `OpExecutionMode LocalSize`）；`layout(local_size_*)` 读出来交给 CPU，
  不写进 HLSL/MSL（两种语言都不带这个装饰，dispatch 用 CPU 值）。
- **HLSL 改写**：
  - `image2D` → `RWTexture2D<float4>`（数据类型跟 `layout(rgba32f)` 等推导；`r32f` → `RWTexture2D<float>`）。
  - `imageStore(img, coord, val)` → `img[coord] = val`（SPIRV-Cross 已经会生成 `img[coord] = val` 形态，
    核对过再决定要不要补一个文本改写）。
  - `barrier()`/`memoryBarrierImage()` → `GroupMemoryBarrierWithGroupSync()` / `DeviceMemoryBarrier()`。
  - Compute 没有顶点/片元入口、没有 `row_major` 矩阵补丁吗？——**也要**：compute 里的 `mat4` uniform 与
    graphics 是同一份 CB 布局，矩阵同样按列主序上传 ⇒ 复用 `make_matrices_row_major`。
- **MSL 改写**：
  - 现有 `normalize_msl_param_refs` 只处理 `[[buffer(N)]]` 风格的参数；compute 会引入
    `[[texture(N)]]`、`[[thread_position_in_grid]]`、`access::write`，**必须加 compute 分支**，否则 MSL 编不过
    （这和 E6 时期 MSL 参数改写踩的是同一类坑，见 `native-shader-plan.md` §3）。
  - `kernel void compute_main(...)` 的参数顺序：textures → buffers（`device` 指针）→ 标量 uniform
    （`constant Uniforms&` 还是逐标量 `constant float&`？沿用图形路径已验证的那一种：逐 uniform 一个
    `constant T& name [[buffer(k)]]`，**不**引入 struct 打包，因为现有 uniform 上传是按槽位独立 setter）。
- **AGAL 路径无关**：`as_agal_translate`（`runtime.ts:20679`）不动。

### 4.2 D3D12 臂（`as3compiler/vendor/stage3d_d3d.cc`）

- **资源状态**：storage texture 由 `createTexture(..., renderable:true)` 建出来时，在 `D3D12_RESOURCE_DESC.Flags`
  加 `D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS`（现有 `renderable` 只加了 `ALLOW_RENDER_TARGET`；两者可并存）。
- **根签名**：新建一条 compute 根签名（复用现有根参数布局，去掉 RTV/DSV 绑定；UAV 用根描述符或
  descriptor table？——**提议**：第一版给 **根 UAV 描述符（最多 2 个：0 号写、1 号读）** + 根 CBV（0 号），
  不用堆——这样只改一处 `SetComputeRootSignature`，不触碰现有 SRV heap 的布局）。
- **状态转换**：dispatch 前把参与纹理从 `PIXEL_SHADER_RESOURCE`（上次图形用的状态）转到 `UNORDERED_ACCESS`；
  dispatch 后再转回 `PIXEL_SHADER_RESOURCE` 供后续 draw 采样。同一张纹理在一帧里既当 RTT 又当 UAV 时，
  转换必须成对出现——**提议**用一张小的「当前状态」记录表（每纹理一个 `D3D12_RESOURCE_STATES` 字段，
  与 §45.1 提到的「无 UAV 状态转换」正是同一处缺口）。
- **派发**：`c->list->Dispatch(gx, gy, gz)`，之后 `ResourceBarrier(UAV→SRV)`（同命令列表顺序执行，无异步队列）。
- **PSO 缓存**：复用 `stageCache[32]`（`s3d_compile_stage`），新增 compute PSO 的键
  `<src 内容哈希>|cs|cs_5_0`——`cs_5_0` 是 FL 11_0 的 compute 目标（与现有 `vs_5_1`/`ps_5_1` 并存；
  注意 D3DCompile 的 `cs_5_1` 需要 FL 11_1）。
- **typed UAV 兼容性**：`FL 11_0` 的 typed UAV load/store 由
  `D3D12_FEATURE_DATA_D3D12_OPTIONS.TypedUAVLoadAdditionalFormats` 管（读 `RWTexture2D<float4>` 要求）；
  **只写**（`writeonly`）不需要。第一版用 `writeonly` 进、再用图形 pass 读出，绕开这条兼容性；
  `readwrite`（`read_write`）需要时再查这个 feature 位，不满足就报明。

### 4.3 Metal 臂（`as3compiler/vendor/stage3d_glue.mm`，**只做源码对齐，本机不跑**）

- `s3d_compute_use`：`[c->device newComputePipelineStateWithFunction:fn error:]`，函数来自
  `s3d_compile` 同一条 MSL 编译入口（`newLibraryWithSource:options:error:`），**同源不同阶段**；
  反射的 `local_size` 直接从 SPIR-V（§4.1）拿，不从 MSL 反解。
- 绑定：`id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];`
  `[enc setComputePipelineState:pso]`、`[enc setTexture:tex atIndex:slot]`、
  `[enc setBuffer:buf offset:0 atIndex:slot]`、`setBytes:length:atIndex:` 用于标量 uniform、
  `[enc dispatchThreadgroups:MTLSizeMake(gx,gy,gz) threadsPerThreadgroup:MTLSizeMake(lx,ly,lz)]`、`endEncoding`。
- 纹理 usage：`MTLTextureUsageShaderWrite`（`renderable` 建纹理时已有 `UsageRenderTarget`，并存即可）；
  格式表里 `RGBA32Float` 已有（`stage3d_glue.mm:3011`）。
- 与图形 pass 的顺序：同一 command buffer 里 compute encoder 先于 render encoder（D3D12 侧的对等物是同一
  命令列表顺序），不需要显式屏障（Metal 自己保证 encoder 间的 hazard tracking）。
- **验证边界（R-1）**：本机没有 macOS 工具链，Metal 臂**只做源码对齐**（对照 `native-shader.md` §3.1 的方式逐条
  对照调用顺序），不宣称真机通过。

### 4.4 WebGL2 臂（`as3compiler/vendor/stage3d_webgl.cc`）

- `s3d_compute_available` 恒返回 0；`s3d_compute_use` 返回 0 并写 `err = "compute shaders are not available in
  WebGL2"`。AS3 侧 `Context3DNative.isComputeSupported()` 返回 false。
- 不提供 transform-feedback 或 fragment 假装实现：那条路的绑定形状与 compute 完全不同，
  会让「同一份 GLSL 三臂同一语义」的契约破产（§45.1 已给出同结论）。

### 4.5 seam / kit（`asaot3d/`）

- `seam/asaot/three/NativeShaderRenderer.as`：新增 `public static function supportsCompute():Boolean`
  或放 `RendererFactory`（与 `hasNativeChannel()` 并排放才是同一个能力层的回答）。
- kit 第一版**不加**高层 API（不造 `ComputeTask`/`GPGPUComposer`）——先在 seam 上按 §3.1 的裸调用跑通一个
  probe/demo，等第二个负载（ocean FFT 迁移）再抽公共层（和 M40 的实例化一样：先 seam，后 kit 公共类）。
  **落地后的偏差**（第十七批，§53.5 / D298）：已补 `kit/asaot/three/compute/ComputeKernel.as` 与
  `RendererFactory.supportsCompute()`（只包裸调用，不做任务图）；§2.2 的其余六条仍未做。
- `features` 门控：复用 `--features native-shader`（compute 是原生通道的一部分）；若要单独开关再加
  `native-compute`（决定见 §5 D-3）。

---

## 5. 拍板点（设计层，需在实施前定）

| # | 问题 | 提议 | 理由 |
|---|---|---|---|
| **D-1** | compute 用什么 API 形状？ | 加在 `Context3DNative`（`uploadComputeProgram`/`bindStorageTexture`/`dispatch`），**不**加在 `Context3D`（AGAL）上 | `Context3D` 与 AIR 同形是底线（AGENTS §1.5）；compute 是增强，必须 opt-in 且只挂在已经过 `native-shader` 门控的类上 |
| **D-2** | WebGL2 怎么办？ | 能力查询 false + 抛 `ArgumentError` 报明缺能力；不做假的实现 | WebGL2 没有 compute shader（规范）；transform feedback 绑定形状不同，会破坏同一份 GLSL 的契约 |
| **D-3** | 开关粒度 | 第一版**复用** `--features native-shader`；需要分开时再加 `native-compute` | 少一个 feature 开关，且 compute 产物的编译链与 native-shader 完全重合（同一 glslang / SPIRV-Cross / C 缝） |
| **D-4** | 第一版要不要 storage buffer | **只做只读 storage buffer，可写 buffer 放第二版**；FFT 海面用「一进一出两张 RGBA32F 纹理」已够 | §45.1 的建议范围就是「storage texture 写」；只读 buffer 是 uniform 数组之外唯一缺的东西（FFT 旋转因子），成本低 |
| **D-5** | D3D12 绑定方式 | 根 UAV 描述符（≤2）+ 根 CBV（1），不入堆 | 不碰现有 SRV 堆布局；第一版的绑定数量很小 |
| **D-6** | 纹理状态的记法 | 给 GPU 纹理加一个 `curState` 字段，转换助手成对调用 | 现有代码里每次 pass 前都手写 `ResourceBarrier`（`:800`/`:1725`…），compute 会新增更多交叉状态，手写迟早漏 |
| **D-7** | 验收在哪一臂 | **D3D12 真机为主**；Metal 只源码对齐；WebGL2 只验「报明缺能力」 | 本机没有 macOS 工具链；`stage3d_webgl.cc` 在无 emsdk 的机器上也不能跑（§45.1 已记） |

---

## 6. 验收设计（D3D12 真机，本机能跑）

**probe/demo：`apps/compute-m43/`（未建）**，复用 `apps/tonemap-m41` 的文件骨架（app.xml / build.sh /
features / extra-roots / src）与读回路径：

1. **最小 kernel**：`layout(local_size_x = 8, local_size_y = 8) in; layout(rgba32f, binding = 0) writeonly
   uniform image2D uOut; uniform vec4 uA; uniform vec4 uB;` → `imageStore(uOut, ivec2(gid.xy), uA * float(gid.x) +
   uB * float(gid.y))`。dispatch(4,4,1) 到 32×32 纹理；再用 `ShaderMaterial`（`texelFetch`）画到后缓冲、
   `drawToBitmapData` 回读，逐像素对 CPU 期望值（容差 1e-4）。**这同时验**：`imageStore`、`local_size`、
   `gid`、uniform 上传、UAV→SRV 状态转换、dispatch 参数。
2. **读写纹理（可选）**：`readwrite uniform image2D` 读自己写的值 +1，验同一次 dispatch 内写后读
   （需要 `TypedUAVLoadAdditionalFormats`，不满足则模板测试里标为跳过并打印原因）。
3. **多趟链**：两次 `dispatch` 用同一张中间纹理（第一趟写 A、第二趟读 A 写 B），验跨 dispatch 的
   barrier 与 `setStorageTexture` 重绑；再验「compute 写的纹理被图形 pass 采样」和
   「图形渲染到纹理后 compute 再读」两个方向。
4. **报错路径**：`#version 300 es` 的片元源码喂给 `uploadComputeProgram` → `infoLog` 非空且含 `compute`
   阶段名；`sampler2D` → 报不支持；WebGL2 臂（若将来有 emsdk）→ `isComputeSupported() == false` +
   `ArgumentError` 文本。
5. **回归不动**：`stage3d/` 32 项与 `native-shader` 6 项、`apps/nyc-m36` 实跑、`node test.ts` 全量
   （`PATH += as3compiler/temp/ccshim`）。

**Metal 源码对齐**（不跑）：逐条核对 `s3d_compute_*` 在 `stage3d_glue.mm` 的调用顺序与 D3D12 侧语义
（同 command buffer 顺序、`encoder` 结束、纹理 usage 位、`local_size` 来自 CPU）——对齐清单写在实施 PR 的描述里。

---

## 7. 实施顺序（若立项，按里程碑切）

| 里程碑 | 内容 | 验收 |
|---|---|---|
| **M0** | 本设计文档 + `three-api-design.md` §49 + `TODO.md` 标题条目（无代码） | 文档落库，`node test.ts` 不变 |
| **M1** | `shader_compiler.cc` compute 入口 + 反射；独立 C 测试（`shc-test-compute`） | 打印出正确 HLSL/MSL + workgroup size |
| **M2** | `emit.ts` `Context3DNative.uploadComputeProgram/bindStorageTexture/dispatch/isComputeSupported` + `runtime.ts` `as_s3d_compute_*`；WebGL2 臂报明缺能力 | 默认构建与无 `native-shader` 构建都不变；负例（阶段错 / `sampler2D`）文案钉死 |
| **M3** | D3D12 臂：compute 根签名、PSO 缓存、UAV 状态转换、`Dispatch` | `apps/compute-m43` 1–4 项 D3D12 真机 PASS |
| **M4** | Metal 臂源码对齐 | 对照清单逐条勾 |
| **M5** | 第一个真实负载：把 `ocean-m34` 的某一级 FFT 或多散射模拟迁过去（opt-in，默认仍走 render pass） | 端到端像素与现实现比对；`ocean-m34` 自检不变绿 |

---

## 8. 未决与风险

- **`TypedUAVLoadAdditionalFormats`**：`readwrite` 纹理读在部分 FL 11_0 卡上不可用（只写可用）；第一版按
  `writeonly` 设计，读写路径需运行时查询。
- **HLSL 的 `RWTexture2D` 写入坐标与 GLSL `imageStore` 的坐标系**：D3D 像素坐标原点在左上、`ivec2` 无翻转；
  Metal 与 D3D 一致——但 GLSL 的 `imageStore` 在 SPIRV-Cross 里会被包一层 `_imageStore` 助手，坐标约定
  要在 M1 的 C 测试里钉（一行 `imageStore(out, ivec2(0,0), val)` 的读回位置即可判定）。
- **MSL 参数改写**：compute 会引入 `[[thread_position_in_grid]]` 与 `access::write`，现有
  `normalize_msl_param_refs` 需要分阶段处理，漏掉时 MSL 编译失败在 Metal 上表现为「compute 不可用」——
  必须让 `s3d_compute_use` 的 `err` 把 MSL 编译器原文透传回 `infoLog`。
- **命令列表与三重缓冲**（`S3D_FRAMES_IN_FLIGHT 3`）：compute 写一张纹理、下一帧图形再读时，跨帧的
  读写 hazard 依赖现有的帧 fence（`Present`/`ExecuteCommandLists` 提交顺序）；设计上不改提交模型，
  在 M3 的验收里加一个「compute 写→下一帧采样」用例。
- **`S3D_MAX_STREAMS 8` / `S3D_MAX_TEX 16` 与 compute 无关**：compute 不占输入装配流，纹理槽上限沿用，
  不新增常量。

---

## 9. 与既有文档的关系

- `asaot3d/three-api-design.md` §45.1（盘点）→ 本文（设计）→ 立项后照 `native-shader-plan.md` 的体例出 WBS。
- `as3compiler/docs/zh-cn/native-shader.md` 的「三个阶段 → 两个阶段」的边界（VS+FS）在本文 §4.1 被放宽为三个，
  实施时必须同步修订该文档的「范围 / 不落」两节，不能让正文继续写「只有顶点+片元」。
- 本文**不改** `three-api-design.md` 里已经定下的任何决策（D1–D259）；新增决策编号留给实施 PR（D-1…D-7 是提议编号，
  落地时并入正式 D 序列）。

---

## 10. 实施状态（M0–M5，2026-12-28）

M1–M5 一轮做完；落地后的接口、D3D12 实测、Metal/WebGL2 臂与验收全部记在
[`three-api-design.md` §50](../three-api-design.md)。这里只汇总**与本文设计不一致的地方**：

| 提议（§3/§4/§5） | 实际实施 | 为什么 |
|---|---|---|
| D-5：根 UAV 描述符 | **compute 根签名 + 两张描述符表**（CBV b0、UAV u0..u3、SRV t0..t3），每槽必须有**有效**视图（未用槽填 1×1 rgba32f dummy / 常零 256 B buffer） | NULL 描述符会把 D3D12 设备移除（R135） |
| `cs_5_0` | **`cs_5_1`** | shim 发 `register(u0, space0)`，fxc 对 5.0 报 X3721（R135 同轮） |
| `readwrite` 视 `TypedUAVLoadAdditionalFormats` | **GLSL ES 3.00 规则**：`layout(rgba32f)` 只能 `readonly`/`writeonly`，读写只能 `r32f`/`r32i`/`r32ui`；demo 用 `r32f` 验读写，`rgba32f` 读写作为「upload 必须拒绝」的负例 | ESSL 3.00 §4.10 + glslang 实测 |
| 只读 storage image 走 SRV | **所有 storage image 一律 UAV** | HLSL 与 SPIR-V 的绑定类型要一致 |
| `available(ctx)` 查上下文 | `available(NULL)` = **1**（后端属性），带 ctx 时再查设备与根签名 | `isComputeSupported()` 是上下文之前的静态查询 |
| `uSub` 等 int uniform | 同（`setUniformInts` + compute 阶段 2 的反射槽） | — |
| `sampler2D` 报不支持 | 同：**upload 时**拒绝（`texture sampling is not supported in a compute shader`） | — |
| `apps/compute-m43` 四组 | **A0–E8** 全 PASS（含 8 条报错路径） | — |
| M5 某一级 FFT | `ocean-m34` 整条 16 级蝶形链可切 compute（**C 键，opt-in**），A/B 逐 texel 相同 | 默认产物与 M34 同构 |
| kit 不加高层类（§4.5） | **已补** `compute/ComputeKernel` + `RendererFactory.supportsCompute()`（D298） | §45.5（`three-api-design.md`）第 7 项收口 |
| §2.2 的六条不做 | **仍未做**（异步队列 / 间接派发 / subgroup / compute 采样器 / 可写 buffer / 阶段间 storage） | 阻滞见 `three-api-design.md` §53.5 |

**验收摘要**：`apps/compute-m43` D3D12 真机 A0–E8 PASS；`ocean-m34` 自检 11/11 PASS（含 A/B 0.00e+0）；
`native-shader` 单测 7/7（新组 `native-shader/compute`）。**未验证**：Metal 臂（无 macOS 工具链）、
WebGL2 臂（无 emsdk）——都只是源码对齐。
