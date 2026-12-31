## Curated three.js differences (D1–D18, verified against current source)

Source of numbering: `three-api-design.md` §8 ("AS3 ↔ three.js 强制差异汇总") and
`three-borrow-map.md` (milestone D-labels). Later sections of `three-api-design.md` reuse `D` numbers for
new divergences and probes; the table below is specifically the original **§8 D1–D18** set, re-checked
against `kit/` today. Several early design rows were milestone deferrals or proposals that source has
since changed — the right-hand column states what compiles **today**.

| ID | three.js r187 shape | Current asaot3d behavior (source-verified) | Status / original §8 note |
|---|---|---|---|
| D1 | `userData = {}`, `attributes = {}` plain JS dictionaries | `Object3D.userData` and `BufferGeometry.attributes` are `Dictionary` (`attributes`: String key → `BufferAttribute`). Use `userData["k"]` or `setAttribute(name, attr)` / `getAttribute(name)`. | Current |
| D2 | `Object3D.add(a, b, c)` varargs | **`Object3D.add(object:Object3D):Object3D` takes ONE argument today** (same for `remove`). Despite the old D2 row/comment claiming `...rest`, multi-argument `add(a, b)` is an arity error. Call `add` once per child. | Corrected against `Object3D.as` |
| D3 | `traverse(function(o){...})` closure | `traverse(callback:Function):void` (also `traverseVisible`, `traverseAncestors`); callback is a typed `Function` value. | Current |
| D4 | `v.add(a, b)` two-arg non-mutating overload | `Vector3.add(v:Vector3):Vector3` mutates `this` and returns it; there is no two-arg overload. Use `out.addVectors(a, b)` or `out.copy(a).add(b)`. | Current |
| D5 | JS object literals for constructor options, `groups`, `drawRange` | Geometry constructors use positional typed parameters; `groups` is `Vector.<GeometryGroup>` and `drawRange` is `DrawRange`. Plain AS3 object literals (`{...}`) DO work in current code for `ShaderMaterial` options/`uniforms`/`defines` and `setUniformValue` slots. | Partially historical: structs + typed positionals remain the norm |
| D6 | `rotation` and `quaternion` stay synchronized via callbacks | `Euler` and `Quaternion` use private backing fields and `_onChangeCallback`; `Object3D` hooks both, so `obj.rotation.x += 0.01` also updates `obj.quaternion`. | Current |
| D7 | `drawRange.count = Infinity` default sentinel | `drawRange.count = -1` means "render to the end" (avoid JS implicit `Infinity` convention in this struct). | Current |
| D8 | r187 `Object3D.pivot` | `pivot` is not on `Object3D`; use `position`/`rotation`/`quaternion` or `matrixAutoUpdate = false` and a composed matrix. | Still not borrowed |
| D9 | `Object3D.clone()` returns exact runtime subclass via `new this.constructor()` | `Object3D.clone(recursive:Boolean = true):Object3D` constructs a **base `Object3D`** and calls `copy` (not a `Mesh` or custom subclass). `Vector3.clone()` does return `Vector3`; do not rely on `Object3D` clone being a `Mesh`. | Current |
| D10 | `BufferAttribute.array` is a TypedArray with normalized readback | `BufferAttribute.array` is `Vector.<Number>` (CPU-side double values); GPU upload/normalization belongs to the seam. | Current |
| D11 | `Uint16BufferAttribute` / `Uint32BufferAttribute` precision classes | Index attributes are `BufferAttribute` (`Vector.<Number>`, `itemSize=1`); `BufferGeometry.setIndex(index:BufferAttribute):BufferGeometry` and the seam widens to `Vector.<uint>`. | Current |
| D12 | `groups` / `drawRange` bare JS objects | `Vector.<GeometryGroup>` and `DrawRange` struct objects; set `drawRange.start` / `drawRange.count` (`-1` sentinel). | Current |
| D13 | Geometry builder nested closures and `vector[u]` string indexing | Builder helpers are private methods and use `Vector3.setComponent(index, value)` / `getComponent(index)` instead of string indexing. | Current |
| D14 | Module-level exports such as `FrontSide`, `DoubleSide`, `NormalBlending` | Static `int` constants on classes, chiefly `Material.FrontSide` (0), `Material.BackSide` (1), `Material.DoubleSide` (2), `Material.NoBlending` (0), `Material.NormalBlending` (1), `Material.AdditiveBlending` (2), etc. No AS3 `enum` and no module-level const imports. | Current |
| D15 | `material.needsUpdate` write-only setter | `Material.needsUpdate` (and `Texture.needsUpdate`) has only `set needsUpdate(value:Boolean):void`, which increments `version` when true. Reading `material.needsUpdate` fails; assign `material.needsUpdate = true` after changing shader-affecting state. | Current |
| D16 | `MeshBasicMaterial.map` texture sampling | **`MeshBasicMaterial.map` exists today** (landed in M2/M20; color × texel is drawn). The §8 M1 deferral note is obsolete. | Landed since §8 |
| D17 | `isAmbientLight` / `isDirectionalLight` boolean type flags | Use AS3 `light is AmbientLight` / `light is DirectionalLight` (renderer branches by type rather than three.js flags). | Current |
| D18 | `DirectionalLight.shadow` (`DirectionalLightShadow`) | **`DirectionalLight.shadow` exists today** (M7 single-cascade direction shadow: depth prepass to color texture + main-pass comparison, later PCF). `sun.castShadow = true` and `mesh.receiveShadow = true` enable it. | Landed in M7 |

## Native-shader opt-in (both switches are mandatory for ShaderMaterial)

- Default AOT and `air` builds run `AGALRenderer` (`AGAL_VERSION = 4`, requested Context3D profile
  `"enhanced"`). `MeshBasicMaterial` and `MeshStandardMaterial` compile to AGAL and work on AIR.
- A `ShaderMaterial` is author-written **GLSL ES 3.00**. `AGALRenderer` deliberately refuses to draw it
  (throws and logs `Stage3DApp frame error: ...` rather than drawing a wrong AGAL approximation). `adl`/AIR
  has no native channel; `apps/shader-m30` reports `NO-CHANNEL` on AIR by design.
- To draw `ShaderMaterial` in AOT, pass **both**:
  1. `--features native-shader` — links glslang/SPIRV-Cross and registers `Context3DNative` /
     `NativeProgram3D` (measured cost: about **+4.63 MB** binary size on the rotating cube, 7.64 MB → 12.50 MB).
  2. `--extra-roots asaot.three.NativeShaderRenderer` — includes the renderer class in the `--air-app`
     reachability closure. `RendererFactory` finds it only via the string `"asaot.three.NativeShaderRenderer"`
     in `getDefinitionByName`; strings create no reference edge. With only the feature flag, `RendererFactory`
     falls back to `AGALRenderer` (`native channel=true native renderer=false` in `RendererFactory.describe()`).
- Raw `--air-app` rewrites `<Main>.build.json` every run. It carries over **only** `features` and
  `gpu-backend`; `extra-roots` is **not** carried and must be passed on every CLI invocation. Hand-edited
  `extra-roots` in that JSON is overwritten. `--manifest custom.json` (merged after the generated manifest,
  before CLI flags) or CLI flags can supply extra link settings. `tools/build-demo.sh` avoids manifest edits
  by reading optional per-directory `features` and `extra-roots` files on every AOT build and passing them
  as CLI flags; `air` ignores both files.
- Program caching is per `NativeShaderRenderer` instance in a `Dictionary` keyed by material identity
  and gated by `material.version` (`_ensureProgram`). After editing an existing material's
  `vertexShader`, `fragmentShader`, or `defines` in a live session, set `material.needsUpdate = true`.
  Changing `uniforms` via `setUniformValue` updates `.value` in place (only adding a brand-new uniform key
  bumps `version` to rebuild the upload plan). To disable a previously enabled native build cleanly, remove
  the `features`/`extra-roots` files (or pass `--features none`) **and** delete `<Main>.build.json` (or use
  `--features none` on raw CLI) so the carried-over manifest feature does not re-enable native code.
