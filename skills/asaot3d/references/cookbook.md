# asaot3d cookbook (verified source patterns)

All snippets use package `asaot.three.*` and are pure AS3 (mxmlc-clean) unless marked **AOT native-only**.
Paths assume `<engine>` = `asaot3d` checkout and `<compiler>` = sibling `as3compiler` checkout.

## 1. Lit scene: camera, lights, materials, resize

```as3
override protected function createScene():void
{
    _scene = new Scene();
    _scene.background = new Color(0x141822);

    _camera = new PerspectiveCamera(55, stage.stageWidth / stage.stageHeight, 0.1, 200);
    _camera.position.set(0, 3, 8);
    _camera.lookAt(0, 0, 0);            // camera lookAt(x, y, z)

    _scene.add(new AmbientLight(0xffffff, 0.35));
    var sun:DirectionalLight = new DirectionalLight(0xfff2e0, 1.6);
    sun.position.set(5, 8, 4);
    sun.target.position.set(0, 0, 0);
    sun.target.updateMatrixWorld();     // panel-m24 pattern when target is not in scene
    sun.castShadow = true;
    _scene.add(sun);

    var mat:MeshStandardMaterial = new MeshStandardMaterial();
    mat.color.setHex(0x4f8cff);
    mat.roughness = 0.55;
    mat.metalness = 0.1;

    var ground:Mesh = new Mesh(new PlaneGeometry(20, 20), mat);
    ground.rotation.x = -Math.PI / 2;
    ground.position.y = -1.2;
    ground.receiveShadow = true;
    _scene.add(ground);

    var ball:Mesh = new Mesh(new SphereGeometry(1, 32, 16), mat);
    ball.castShadow = true;
    _scene.add(ball);                   // ONE child per add() call
}

override protected function onViewportResize(w:int, h:int):void
{
    // Host already updated renderer.setSize and PerspectiveCamera aspect +
    // updateProjectionMatrix(). Only custom work belongs here (e.g. HUD refit).
}
```

`OrthographicCamera(left:Number = -1, right:Number = 1, top:Number = 1, bottom:Number = -1, near:Number = 0.1, far:Number = 2000)`
(note `top` before `bottom`) is **not** auto-refit by `Stage3DApp`; set `left/right/top/bottom` and call
`updateProjectionMatrix()` inside `onViewportResize` when aspect changes.

## 2. Loading textures and models from `app:/assets`

Never use `"assets/..."`. With `build.sh`, `assets` next to the binary (AOT) and inside `build/` (SWF side)
points to `<engine>/assets`. With custom `-o <out-dir>/App`, run
`ln -sfn <engine>/assets <out-dir>/assets` yourself (for AIR, `<swf-dir>/assets`).

```as3
import flash.system.System;
import asaot.three.loaders.TextureLoader;
import asaot.three.loaders.GLTFLoader;
import asaot.three.materials.MeshStandardMaterial;
import asaot.three.textures.Texture;

private function loadAssets(mat:MeshStandardMaterial):void
{
    var texLoader:TextureLoader = new TextureLoader();
    texLoader.load("app:/assets/textures/checker.png",
        function(t:Texture):void {
            mat.map = t;
            mat.needsUpdate = true; // safe even though TextureLoader bumps texture.version
        },
        null,
        function(e:Object):void {
            System.output("texture load failed: " + e + "\n");
        });

    var gltf:GLTFLoader = new GLTFLoader();
    gltf.load("app:/assets/models/gltf/Duck.glb",
        function(model:Object3D):void {
            _scene.add(model);
            System.output("gltf added\n");
        },
        null,
        function(e:Object):void {
            System.output("gltf load failed: " + e + "\n");
        });
}
```

Notes verified from loader sources:
- `TextureLoader.load` returns the `Texture` **synchronously** and calls `onLoad(texture)` after decode.
- `GLTFLoader.load` / `ObjectLoader.load` / `FileLoader.load` return `void` (async); `ObjectLoader.parse(json:Object):Object3D` is synchronous for already-parsed JSON.
- Never reuse a `FileLoader` with per-instance mutable callback state assumptions—since L6/D158 loaders keep per-load callbacks local, overlapping loads on one instance are safe.

## 3. Mouse picking and orbit controls

AIR pointer events give `stageX`/`stageY` in top-left pixels (y down); `Raycaster.setFromPointer` converts
to NDC for you. Do not pass raw pixels to `setFromCamera` (that method expects NDC `Vector2` in `[-1, 1]`).

```as3
import flash.events.MouseEvent;
import asaot.three.core.Raycaster;
import asaot.three.core.Intersection;
import asaot.three.controls.OrbitControls;

private var _picker:Raycaster;
private var _orbit:OrbitControls;

override protected function createScene():void
{
    // ...set _scene and _camera...
    _picker = new Raycaster();
    _orbit = new OrbitControls(_camera, stage);
    _orbit.target.set(0, 0, 0);
    _orbit.enableDamping = true;
    _orbit.update();
    stage.addEventListener(MouseEvent.CLICK, onClick);
}

private function onClick(e:MouseEvent):void
{
    _picker.setFromPointer(e.stageX, e.stageY, stage.stageWidth, stage.stageHeight, _camera);
    var hits:Vector.<Intersection> = _picker.intersectObject(_scene, true);
    if (hits.length > 0)
        System.output("hit " + hits[0].object.name + " at " + hits[0].point.x + "," + hits[0].point.y + "\n");
}

override protected function updateFrame(elapsedMs:Number):void
{
    _orbit.update(); // damping
}

override protected function onViewportResize(w:int, h:int):void
{
    _orbit.setSize(w, h);
}
```

`OrbitControls` consumes stage mouse events—if a UI panel overlays the stage, check `panel-m24` behavior
or gate orbit gestures when pointer is over your panel rectangle.

## 4. Custom `ShaderMaterial` (explicit native-shader opt-in)

`ShaderMaterial` is pure data (`vertexShader`, `fragmentShader`, `uniforms`, `defines`, `samplers`).
Below is the minimal pair verified by `apps/shader-m30` on Metal (`center #804020`, all checks PASS).
### Standard attributes and auto uniforms (from `NativeShaderRenderer` source)

`NativeShaderRenderer` binds geometry attributes by **reflected attribute name alias** first, and falls
back to **declaration location order** (`BY_LOCATION = [position, normal, uv, color]`, i.e. locations
0/1/2/3) for names outside the alias table:

| Geometry buffer | Accepted GLSL attribute names (`ALIASES`, name-insensitive to exact spelling below) | Fallback location slot |
|---|---|---|
| `position` (`vec3`) | `position`, `aPos`, `aPosition`, `aVertex` | 0 |
| `normal` (`vec3`) | `normal`, `aNormal`, `aNormalDir` | 1 |
| `uv` (`vec2`) | `uv`, `aUV`, `aUv`, `aTexCoord`, `aTextureCoord` | 2 |
| `color` (`vecN` matching `itemSize`, when buffer present) | `color`, `aColor` | 3 |

Practical rule: write explicit `layout(location = 0) in vec3 aPos;`, `layout(location = 1) in vec3 aNormal;`,
`layout(location = 2) in vec2 aUv;` — both the alias names and slots 0/1/2 agree, so order of declarations
cannot misbind. A custom attribute name the geometry does not carry is left unbound (reads zeros) and warned
once via `_warn` — it does not fail shader compilation. Geometry buffers are `position`, `normal`, `uv`
(only these are guaranteed on standard geometries like `BoxGeometry`/`PlaneGeometry`; `color` exists only
if vertex colors were supplied).

Engine-supplied auto uniforms (`AUTO_UNIFORMS`, no need to set them yourself):
`projectionMatrix`, `modelViewMatrix`, `modelMatrix`, `viewMatrix`, `cameraPosition`.

Minimal known-good vertex setup: `layout(location = 0) in vec3 aPos;` with `projectionMatrix` and
`modelViewMatrix`. With `aUv` bound you can also pass `vUv = aUv;` (or derive `vUv = aPos.xy * 0.5 + 0.5` on
a plane).

### `build.sh` route (recommended)

In your app directory (two levels under `<engine>`, e.g. `apps/my-shader/` or `templates/my-shader/`),
copy `templates/rotating-cube/` and change `<filename>`/`<id>`/`<content>` and class name together. Add:

- `features` file: one line `native-shader`
- `extra-roots` file: one line `asaot.three.NativeShaderRenderer`

Then run `./apps/my-shader/build.sh aot`. `build-demo.sh` converts these files into CLI flags on **every**
AOT build and passes them to `mxmlc` never (AIR `build.sh air` ignores both files). Without those two files
the app is a pure AGAL build and cannot draw `ShaderMaterial`.

### Raw CLI route (every flag explicit)

```bash
export PATH="/path/to/node/bin:$PATH"
ENGINE=/abs/path/to/asaot3d
COMPILER=/abs/path/to/as3compiler
APP="$ENGINE/apps/my-shader"

cd "$COMPILER"
node src/index.ts \
  --air-app "$APP/MyShader-app.xml" \
  --main-class MyShader \
  --as-class-path "$ENGINE/seam" \
  --as-class-path "$ENGINE/kit" \
  --features native-shader \
  --extra-roots asaot.three.NativeShaderRenderer \
  -o "$APP/MyShader"

ln -sfn "$ENGINE/assets" "$APP/assets"
```

`<filename>` inside `MyShader-app.xml` must match `-o` naming conventions expected by your launcher if
you rely on the generated default (`-o` overrides binary path; `<Main>.build.json` still uses
`<filename>.build.json` beside `-app.xml`). Note: a hand-edited `extra-roots` field inside
`MyShader.build.json` is **erased on the next `--air-app` run**—keep `--extra-roots` in the command line
(or in a separate `--manifest overlay.json` with `"extra-roots": ["asaot.three.NativeShaderRenderer"]`,
passing `--manifest overlay.json` on every invocation too so the overlay path itself is not forgotten).

### Guarding material creation so AIR/default builds stay loud and clean

`hasNativeChannel()` checks only for `Context3DNative`; a pruned renderer still gives false fallback.
Check `RendererFactory.nativeRendererClass() != null` (which checks both):

```as3
import asaot.three.RendererFactory;
import asaot.three.materials.ShaderMaterial;

private static const VS:String =
    "#version 300 es\n" +
    "layout(location = 0) in vec3 aPos;\n" +
    "uniform mat4 modelViewMatrix;\n" +
    "uniform mat4 projectionMatrix;\n" +
    "void main() {\n" +
    "  gl_Position = projectionMatrix * modelViewMatrix * vec4(aPos, 1.0);\n" +
    "}\n";
private static const FS:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "uniform vec4 uColor;\n" +
    "out vec4 fragColor;\n" +
    "void main() { fragColor = uColor; }\n";

// inside createScene(), after _scene and _camera:
if (RendererFactory.nativeRendererClass() != null)
{
    var sm:ShaderMaterial = new ShaderMaterial();
    sm.name = "solid-color";
    sm.vertexShader = VS;
    sm.fragmentShader = FS;
    sm.setUniformValue("uColor", [0.2, 0.5, 1.0, 1.0]);
    sm.toneMapped = false;
    _scene.add(new Mesh(new PlaneGeometry(2, 2), sm));
}
else
{
    // Explicit one-line notice, never a silent stub pretending to be the shader:
    System.output("ShaderMaterial skipped: " + RendererFactory.describe() + "\n");
}
```

On AIR `mxmlc` compiles this class (`ShaderMaterial.as` has no `Context3DNative` type reference), and the
guard skips GLSL drawing cleanly. For animation, call `sm.setUniformValue("uTime", t)` each frame (mutating
existing `.value` needs no `needsUpdate` bump). After replacing `vertexShader`/`fragmentShader`/`defines`
on the **same** `sm` instance, set `sm.needsUpdate = true`.

### Clean rebuild when changing GLSL or turning native mode off

1. **Normal GLSL source edit:** edit AS3 shader strings, rerun `build.sh aot` (or raw command with BOTH
   switches), relaunch binary. Each process has a fresh `_programs` dictionary; program upload caches in
   C key by source hash/FNV, so changed text misses cleanly.
2. **Live shader text swap in one running process:** assign strings and then `mat.needsUpdate = true`.
3. **Back to pure AGAL / turning off persisted native mode:** `--air-app` carries `features` from the
   previous `<Main>.build.json`, so deleting `features` alone is not enough:
   ```bash
   rm -f features extra-roots MyShader.build.json MyShader MyShader.c
   rm -rf build
   ./build.sh aot
   ```
   Or on a raw one-off command pass `--features none` (`--features 'none'` cannot be combined with other
   feature names) and omit `--extra-roots`.

4. **Raw `-o` clean rebuild (outside `build.sh`)**: `<filename>.build.json` lands **beside `-app.xml`**
   (uses descriptor `<filename>`, e.g. `NativeShaderDemo-app.xml` → `NativeShaderDemo.build.json`), while
   the binary and generated `.c` land at `-o`. To clear persisted `features` and stale objects and rebuild:
   ```bash
   # APP = directory of -app.xml; OUTBIN = exact -o path
   rm -f "$APP/NativeShaderDemo.build.json" "$OUTBIN" "$OUTBIN.c"
   rm -rf "$OUTDIR"   # optional: delete the whole -o directory you own, then mkdir -p and re-link assets
   # re-run the full raw --air-app command WITH BOTH --features native-shader AND --extra-roots ...
   ```
   Do not delete compiler object caches or `vendor/` — a fresh binary plus deleted `<filename>.build.json`
   already drops stale carried-over `features`/`extra-roots`.

**Reading native logs:** `NativeShaderRenderer` subclasses `AGALRenderer`, so standard built-in materials
(host HUD or non-GLSL meshes) may still print `AGALRenderer: standard fragment ...`. That line does NOT mean
your `ShaderMaterial` fell back. Verify `RendererFactory.describe()` prints
`native channel=true native renderer=true` (i.e. `hasNativeChannel()` and `nativeRendererClass() != null`)
and no `needs the native shader channel` / `Stage3DApp frame error` appears.

## 5. Overlaying an `asaotui` panel over 3D (verified `panel-m24` mechanism)

Link `asaotui` in place; never copy its sources and never symlink `kit/asaot` into your `src/` (Dirent
package scan skips symlinked subdirectories—pass roots as class paths instead). For a workspace layout
`<workspace>/{asaot3d,asaotui,as3compiler}`, `apps/panel-m24/class-paths` contains exactly:

```text
# paths relative to asaot3d repo root (or absolute paths work too)
../asaotui/seam
../asaotui/kit
```

`tools/build-demo.sh` reads `class-paths` (one root per line, `#` comments stripped) and feeds the same
roots to **both** AOT (`--as-class-path`) and AIR `mxmlc` (`-source-path+=<root>`). Its built-in `seam` and
`kit` are also passed. Without `build.sh`, pass four repeated flags on raw `--air-app`:

```bash
node src/index.ts --air-app /abs/PanelApp-app.xml --main-class PanelApp \
  --as-class-path /abs/asaot3d/seam --as-class-path /abs/asaot3d/kit \
  --as-class-path /abs/asaotui/seam --as-class-path /abs/asaotui/kit \
  -o /abs/out/PanelApp
```

Scene/UI wiring copied from `apps/panel-m24/src/PanelM24.as` (load `asaotui` skill for widget rules;
`MyView`/`PanelState` are your model/view classes, with the view extending `asaot.ui.View` and rendering
from `PanelState`). Imports and member methods belong inside `package { public class MyApp ... { ... } }`:

```as3
import asaot.ui.Dirty;
import asaot.ui.Theme;
import asaot.ui.ThemeTokens;
import asaot.ui.UiApp;

// Member fields of your Stage3DApp subclass:
//   private var _state:PanelState;
//   private var _ui:UiApp;
// Call buildOverlay() at the end of createScene() (after _scene and _camera exist).

private function buildOverlay():void
{
    Theme.setTheme(ThemeTokens.dark());
    _state = new PanelState();
    _ui = new UiApp(new MyView(_state, function(d:int):void {
        _ui.invalidate(d);
        // Do NOT write the scene here; updateFrame's applyState() is the single writer.
    }));
    _ui.mount(stage);
    _ui.attachRoot();
    _ui.invalidate(Dirty.ALL);
    _ui.reflow();
}

override protected function updateFrame(elapsedMs:Number):void
{
    applyState(); // apply _state values to _scene / materials / lights here
}

private function applyState():void
{
    // e.g. material.wireframe = _state.wireframe;
}
```

Layout discipline from README §8:
- Host Stats HUD defaults to **top-left** (`margin=8`); keep a control panel on the right (e.g. fixed
  300px width described via layout options, not absolute `x`), or override `showStats()` to return `false`
  if you do not want the HUD. Never hardcode pixel positions without reacting to `onViewportResize`.
- Keep widget callbacks for state/model updates only; apply scene/light/material changes in `updateFrame`
  (the single-writer rule prevents the UI showing value A while the shader draws value B).
- Default AGAL materials keep the combined app pure-AIR clean. Native-only `ShaderMaterial` inside a UI
  app still works on AOT with the two switches, but cannot draw on AIR.

## 6. Quick verification commands (evidence-producing)

Run from `<engine>` (or invoke `build.sh` by absolute path from any cwd):

```bash
# Template default AGAL (pure AIR-compatible):
./templates/rotating-cube/build.sh aot
./templates/rotating-cube/build.sh air

# Docs freshness:
npm run check:agent-docs
```

Run binaries/`adl` with bounded timeouts (6–8s, never over 10s for `adl`) and judge `System.output` logs.
Keep logs and screenshots in `<engine>/temp/` (ignored by git).
