---
name: asaot3d
description: Build AIR-clean 3D apps with asaot.three, Stage3DApp, scene/mesh/camera/material, AGAL, ShaderMaterial, and app:/assets on as3compiler AOT and AIR/adl.
---

> Compiler flags, AS3 subset questions, or Lex/Parse/Codegen errors? Also load the `as3-aot` skill.
> UI panels/widgets over a 3D scene? Cross-reference and load the `asaotui` skill too.

# asaot3d: write an AIR-clean 3D app once

`<engine>` = this repo; `<compiler>` = sibling `as3compiler`. Paths work from any cwd.

## 1. Read once / search-only

- Copy `templates/rotating-cube/` and `apps/rotating-cube/src/RotatingCube.as` (38 lines), not probes.
- Never whole-read `README.md` (**141,267 B = 137.9 KiB / 141.3 KB**) or `three-api-design.md` (**633,079 B = 618.2 KiB / 633.1 KB**; design draft + milestone logs with some stale early rows). Grep headings (`grep -n '^#\+ ' README.md`) and read only §8's named sections. `three-borrow-map.md` (89,227 B) is a search-only source index; `three-src/` may be absent.
- `apps/` has **37** demo dirs (40 in older notes), only **4** READMEs (`endtime-m37`, `forbidden-city`, `nyc-m36`, `shanghai`), no tutorial. Prefer `templates/`.
- Signatures: `references/api.md` (`var` fields/ctors in listed source files).

## 2. The loop

1. **Write:** subclass `Stage3DApp`, implement `createScene()` (assign `_scene` and `_camera`) and `updateFrame(elapsedMs)`. Default materials stay on AGAL so AIR also draws them. Log via `System.output("...\n")` (include newline).
2. **Compile AOT** via thin script (any cwd; custom app at `<engine>/templates/<name>/` or `<engine>/apps/<name>/`), or direct CLI:
   ```bash
   <engine>/templates/rotating-cube/build.sh aot
   <engine>/templates/rotating-cube/build.sh air   # mxmlc -> build/CubeStarter.swf

   # Direct AOT alternative: -o is the binary path; CubeStarter.c lands beside it.
   mkdir -p <engine>/temp/my-cube-out
   ln -sfn <engine>/assets <engine>/temp/my-cube-out/assets
   cd <compiler> && node src/index.ts --air-app <engine>/templates/rotating-cube/CubeStarter-app.xml \
     --main-class CubeStarter --as-class-path <engine>/seam --as-class-path <engine>/kit \
     -o <engine>/temp/my-cube-out/CubeStarter
   ```
   `<Main>.build.json` lands beside `-app.xml` (rewritten each build); binary and `.c` at `-o`. `build.sh`/`build-demo.sh` only accept dirs **inside `<engine>`** (`directory must be inside` error otherwise). Raw AIR `mxmlc` (works inside or outside `<engine>`; default config already loads `air-config.xml`+`airglobal.swc`, so **never** add `-load-config+=air-config.xml`, and **pass `-strict=false`**):
   ```bash
   "$AIRSDK_HOME/bin/mxmlc" -strict=false "-source-path+=<abs src>" "-source-path+=<engine>/seam" "-source-path+=<engine>/kit" -output="<appDir>/build/CubeStarter.swf" "<appDir>/src/CubeStarter.as"
   ```
   Match `<content>` (template has `build/CubeStarter.swf`) and `-output` relative to descriptor dir, then run `adl <abs descriptor>` from `<appDir>`; link `assets` beside binary/SWF if you load `app:/assets`.
3. **Bounded run and log evidence:** resident loop killed at timeout with `CUBE_SCENE_READY` + `Stage3DApp ready:` + `CUBE_FRAME_1_PRESENTED` and no `frame error`/`#1009`/`#1063` passes. Run AOT ~6s from `/tmp`; AIR: `"$AIRSDK_HOME/bin/adl" <abs>/CubeStarter-app.xml` with `timeout=8` (**<=10s**) via (macOS may lack `timeout(1)`):
   ```python
   import os, signal, subprocess, sys
   log = open("run.log", "wb")  # python3 run.py /abs/exe (or adl + abs descriptor)
   p = subprocess.Popen(sys.argv[1:], cwd="/tmp", stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
   try: p.wait(timeout=8)
   except subprocess.TimeoutExpired: os.killpg(p.pid, signal.SIGKILL); p.wait()
   log.close()  # read AFTER exit: adl flushes on kill
   ```
   Judge `System.output` (macOS `adl` drops `trace()`; or FileStream). `#1502` (`script executed longer than 15 seconds`) is intermittent `adl` kill (`<scriptTimeLimit>` ignored). AIR acceptance = **launch + first frame/second**. Judge logs.
4. **Member gaps:** append `--member-gaps --dry` to the AOT command to list all member/arity gaps once (`=== AS3_GAPS ===`), then fix all.

**Anti-cheat:** never delete features, stub silently, or swallow errors. **AOT-only is not dual-backend closeout**: default AGAL must also build and run on AIR/adl unless user explicitly asks AOT-only or a proven platform boundary is reported (native `ShaderMaterial` on AIR). Guard optional native extras with `RendererFactory.hasNativeChannel()`.

## 3. Complete minimal app

Place verbatim in `<engine>/templates/rotating-cube/` (for `build.sh`). Package matches `--main-class CubeStarter`. NO `features`/`extra-roots`.

`CubeStarter-app.xml`:

```xml
<?xml version="1.0" encoding="utf-8" standalone="no" ?>
<application xmlns="http://ns.adobe.com/air/application/51.1">
    <id>com.asaot.three.example.CubeStarter</id>
    <filename>CubeStarter</filename>
    <name>CubeStarter</name>
    <versionNumber>0.0.1</versionNumber>
    <!-- Stage3DApp requests Context3D profile "enhanced" for AGALRenderer v4. -->
    <supportedProfiles>extendedDesktop</supportedProfiles>
    <initialWindow>
        <content>build/CubeStarter.swf</content>
        <renderMode>direct</renderMode>
        <depthAndStencil>true</depthAndStencil>
        <width>640</width>
        <height>480</height>
        <visible>true</visible>
        <requestedDisplayResolution>high</requestedDisplayResolution>
    </initialWindow>
</application>
```

`src/CubeStarter.as`:

```as3
// Minimal default-AGAL Stage3DApp starter (AOT and AIR/adl).
package
{
    import flash.system.System;

    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.geometries.BoxGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class CubeStarter extends Stage3DApp
    {
        private var _cube:Mesh;

        override protected function createScene():void
        {
            _scene = new Scene();
            _camera = new PerspectiveCamera(75, stage.stageWidth / stage.stageHeight, 0.1, 100);
            _camera.position.set(0, 0, 5);

            var material:MeshBasicMaterial = new MeshBasicMaterial();
            material.color.setHex(0x2563eb);

            _cube = new Mesh(new BoxGeometry(2, 2, 2), material);
            _scene.add(_cube);

            System.output("CUBE_SCENE_READY\n");
        }

        override protected function updateFrame(elapsedMs:Number):void
        {
            _cube.rotation.x += 0.01;
            _cube.rotation.y += 0.02;
        }

        // Runs after the host's render() and present(): first-frame closure proof.
        private var _presented:Boolean = false;
        override protected function afterFrame(elapsedMs:Number):void
        {
            if (_presented) return;
            _presented = true;
            System.output("CUBE_FRAME_1_PRESENTED\n");
        }
    }
}
```

`build.sh` (`chmod +x build.sh`):

```bash
#!/usr/bin/env bash
# build.sh -- AOT by default; pass `air` for mxmlc/adl. Delegates to the shared script.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/../../tools/build-demo.sh" "$HERE" "$@"
```

## 4. Translation table (three.js -> asaot3d: §8 D1–D18 verified)

From `three-api-design.md` §8 (D-numbers reused later), corrected against `kit/`. Detail: `references/api.md`.

| ID | Current rule | ID | Current rule |
|---|---|---|---|
| D1 | `userData` / `attributes` are `Dictionary` (`userData["k"]`, `get/setAttribute`) | D10 | `BufferAttribute.array` is `Vector.<Number>` (not TypedArray) |
| D2 | **`add(o)` / `remove(o)` take ONE object** (old doc said rest; multi-arg fails) | D11 | Index via `setIndex(new BufferAttribute(v, 1))`; no Uint16/32 attr classes |
| D3 | `traverse(cb:Function)` typed Function callback | D12 | `groups:Vector.<GeometryGroup>`, `drawRange:DrawRange` structs |
| D4 | `Vector3.add(v)` is one-arg in-place; `addVectors(a,b)` for two | D13 | `getComponent(i)`/`setComponent(i,x)` instead of `v[u]` |
| D5 | Positional geometry ctors; AS3 `{...}` works for `ShaderMaterial` opts/uniforms | D14 | Constants on classes: `Material.FrontSide` etc. static `int`, no `enum` |
| D6 | `rotation`↔`quaternion` auto-sync via field callbacks | D15 | `needsUpdate = true` is write-only (increments `version`) |
| D7 | `drawRange.count = -1` sentinel means to-end (not `Infinity`) | D16 | `MeshBasicMaterial.map` EXISTS today (M1 deferral obsolete) |
| D8 | No `Object3D.pivot` | D17 | Use `light is AmbientLight` / `is DirectionalLight` (no flag fields) |
| D9 | `Object3D.clone()` returns base `Object3D` copy, NOT `Mesh` | D18 | `DirectionalLight.shadow` EXISTS (M7; set `castShadow`/`receiveShadow`) |

## 5. Domain rules

- **`Stage3DApp` owns context/render/present:** each `ENTER_FRAME` runs `updateFrame` -> `_renderer.render` (unless `_ownsFrame=true`) -> `_context.present()` -> `afterFrame` -> HUD. Handles context/`NO_SCALE`/vsync/resize. Set `_scene`/`_camera` in `createScene()`, animate in `updateFrame()`; **never call `present()` or extra `render()`**. Multi-pass sets `_ownsFrame=true`; ortho refit in `onViewportResize`.
- **Source roots/main:** raw AOT passes `--main-class` and BOTH `--as-class-path <engine>/seam --as-class-path <engine>/kit` (`--as-class-path` is `--air-app` only). Raw `mxmlc` needs `-strict=false` (else `seam` `getQualifiedClassName`/`AGALTranslator` become errors) and `-source-path+=` for src/seam/kit — no `-load-config+=air-config.xml` (`target-player` duplicate). No trailing call commas (`mxmlc` rejects).
- **Assets `app:/assets/...`:** bare `assets/x` resolves from cwd (AOT) vs SWF dir (AIR) -> `#2032` then `#1009` flood. `app:/` anchors to exe dir (AOT) / `applicationDirectory` (AIR). `build-demo.sh` symlinks `assets` beside artifacts; for custom `-o` link `<out-dir>/assets` yourself (no `..` in URLs).
- **Native `ShaderMaterial` double switch (AOT only):** EVERY raw CLI run pass BOTH `--features native-shader` AND `--extra-roots asaot.three.NativeShaderRenderer`. Feature links `Context3DNative` (+4.63 MB); `extra-roots` stops string-probed (`getDefinitionByName`) renderer from being pruned. Missing `extra-roots` -> `native renderer=false` `AGALRenderer` fallback refusing `ShaderMaterial`. With `build.sh`, use `features`/`extra-roots` files. AIR has no native channel.
- **`.build.json` rewrite:** raw `--air-app` rewrites `<filename>.build.json` beside descriptor every run; only `features` and `gpu-backend` carry over. Hand-edited `extra-roots` is erased—pass `--extra-roots` on CLI each run or put custom flags in `--manifest overlay.json` (merged after generated manifest, before CLI; CLI wins).
- **Profiles:** `AGALRenderer.AGAL_VERSION = 4` (AGAL4) requires Context3D profile `"enhanced"` (`standard` max v2). Keep descriptor `<supportedProfiles>extendedDesktop</supportedProfiles>` + `direct` + `depthAndStencil` (descriptor profile is separate; don't mix desktop+mobileDevice). AGAL >=2 programs need version >=2.
- **Window size:** AOT stage nominally = descriptor size, AIR desktop frame minus 32px title bar. Always use `stage.stageWidth`/`stage.stageHeight` or resize/`onViewportResize` (never hardcode aspect).
- **GLSL edit & clean rebuild:** programs cache by `material.version`; after editing live `vertexShader`/`fragmentShader`/`defines` set `material.needsUpdate = true` (new process resets cache). GLSL errors log `ShaderMaterial '<name>' failed to compile:`. Back to AGAL: delete `features`/`extra-roots` AND `<Main>.build.json` (or raw `--features none` once) + stale binary/`build/`.

## 6. Habits that fail

- `v.add(a,b)` (use `addVectors`); `new Vector3(arr)` (ctor is `(x,y,z)`); `v[i]` (use `getComponent`); `obj.add(a,b)` (1-arg only).
- `var m:Mesh = obj.clone() as Mesh` -> fails: base `Object3D.clone()` returns base `Object3D`. `Vector3.clone()` is `Vector3`.
- `geometry.dispose()` / base `material.dispose()` do NOT exist on `BufferGeometry`/`Material` (`ShaderMaterial.dispose()` only resets dictionaries). Detach via `remove`/`removeFromParent`.
- `renderer.setAnimationLoop` does not exist; use `Stage3DApp.updateFrame`/`afterFrame` (or `ENTER_FRAME`). `needsUpdate` has no getter. Side/blending constants are `Material.*`.
- `Raycaster.intersectObjects` expects `Vector.<Object3D>` (use `new Vector.<Object3D>()` + `push`), not untyped JS arrays.
- AS3: no `?.`/`enum`; `var x;` defaults **`int`** (write `var x:*`); use `x as Function`; bad callback arity throws `#1063` (caught by `Stage3DApp`, logged `Stage3DApp frame error: ...`, title `render error: ...`).

## 7. What to copy (verified in this checkout)

| Task | Copy | Verified command(s) |
|---|---|---|
| Minimal default AGAL | `templates/rotating-cube` | `./templates/rotating-cube/build.sh aot` / `air` (`CUBE_FRAME_1_PRESENTED`) |
| Simple red cube | `apps/rotating-cube/src/RotatingCube.as` (native flags set) | `./apps/rotating-cube/build.sh aot` / `air` |
| UI panel + 3D (class-paths) | `apps/panel-m24` (`class-paths`: `../asaotui/seam`, `../asaotui/kit`) | `./apps/panel-m24/build.sh aot` (exit 0) |
| Custom GLSL `ShaderMaterial` | `apps/shader-m30` (`features` + `extra-roots`) | `./apps/shader-m30/build.sh aot` + run binary from `/tmp` -> `shader-m30 OK: native channel=true native renderer=true` |

## 8. Where to read more

- `references/api.md` (generated API + full verified D1–D18 + native rules; check with `npm run check:agent-docs`).
- `references/errors.md` (`Seen | Cause | Fix` table) and `references/cookbook.md` (GLSL, `app:/assets` textures, camera/lights, mouse/resize, native opt-in/clean rebuild, UI overlay).
- `README.md` grep-heading reads only: `协作约定` (engine rules), `1.1 节奏` (current AOT-first iteration / AIR closeout policy), `2.1 资源路径`, `2.2 全部 demo`, `profile 与 AGAL`, `7. 调试纪律` (`System.output`, buffering, `#1502`), `8. UI 层`.
