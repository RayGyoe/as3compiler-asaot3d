# AGENTS.md — asaot3d routing and working rules

> This repository builds 3D applications on the sibling `as3compiler` AOT compiler and on Adobe AIR
> (`mxmlc` + `adl`). It looks like three.js, **but it is AS3 on Stage3D (AGAL), not JavaScript/WebGL**.

## To write a 3D application -> load the `asaot3d` skill

- Read [`skills/asaot3d/SKILL.md`](skills/asaot3d/SKILL.md) first. It is self-contained (compile commands,
  bounded AOT/`adl` run loop, and a complete `templates/rotating-cube/` starter).
- References (progressive disclosure, do not read all at once unless needed):
  - `skills/asaot3d/references/api.md` — **generated** public API from `kit/` + `Stage3DApp`, plus verified D1–D18.
  - `skills/asaot3d/references/errors.md` — `Seen | Cause | Fix` symptom table.
  - `skills/asaot3d/references/cookbook.md` — GLSL native opt-in, `app:/assets` loaders, picking, resize, UI overlay.
- Quick copyable starter: `templates/rotating-cube/` (default AGAL, pure AIR-clean; no `features`/`extra-roots`).
- UI panels over 3D: also load the `asaotui` skill and follow `apps/panel-m24/class-paths` (link `asaotui`
  in place via class paths; never copy it or symlink `kit/asaot` into `src/`).
- Compiler flags, AS3 subset questions, or Lex/Parse/Codegen errors: also load `as3-aot` skill.

### Workspace skill symlinks (rebuild command)

Skills live in each checkout; workspace activation uses relative symlinks from `<workspace>/.claude/skills/`
and `<workspace>/.qoder/skills/` (`../../` is required, `../` points into `.claude/` and breaks). Run from
the **workspace root** (the directory containing `as3compiler/`, `asaotui/`, `asaot3d/`):

```sh
cd <workspace-root>
mkdir -p .claude/skills .qoder/skills
for base in .claude/skills .qoder/skills; do
  ln -sfn ../../as3compiler/skills/as3-aot "$base/as3-aot"
  ln -sfn ../../asaotui/skills/asaotui   "$base/asaotui"
  ln -sfn ../../asaot3d/skills/asaot3d   "$base/asaot3d"
done
test -f .claude/skills/asaot3d/SKILL.md && test -f .qoder/skills/asaot3d/SKILL.md
```

## AIR-first closeout (current README §1.1 wording — do not substitute old rules)

- README **§1 双后端对等** (`README.md:159`): two-backend acceptance means both backends launch and draw;
  mxmlc compiling alone is not completion, and AIR-aligned behavior is the baseline.
- README **§1.1 节奏：AOT 先行，AIR 后置** (`README.md:164`) governs *when* the work happens: iterate against
  AOT and three.js reference numbers first, and register unexplained AIR divergences during iteration rather
  than blocking feature work. At **closeout/release**, registered AIR differences must be fixed or explicitly
  classified as platform boundaries (reported, never silently dropped). Current blocker: intermittent `adl`
  `#1502` script timeout means AIR acceptance covers **launch + first frame/first second**, not long-run stability.
- Default AGAL apps must build with `aot` **and** `air` and pass a bounded `adl` smoke before dual-backend
  closeout, unless the user explicitly asked for AOT only or a proven platform boundary is reported. Custom
  `ShaderMaterial` is native-AOT opt-in only (AIR has no native channel by design).

## Developing the engine (`kit/`, `seam/`, `tools/`)

Engine development follows **`README.md` → `## 协作约定（开发者必读，2026-11-01 定稿）` (line 152)**, not the
application skill shortcuts. Read those exact sections before changing renderer/shader/build code:

- §1.1 cadence (`README.md:164`) — AOT-first iteration vs AIR closeout, `#1502` boundary.
- §2 build entry and `class-paths` (`README.md:183`) — single shared `tools/build-demo.sh`; relative roots resolve
  from repo root; `class-paths` feeds both `--as-class-path` and `-source-path+=`.
- §2.1 `app:/assets/...` (`README.md:200`) and §2.2 enhancement files / `extra-roots` / +4.63 MB (`README.md:212`).
- §3 profile ↔ AGAL version pairing (`README.md:244`) — Context3D `"enhanced"` for AGAL4, descriptor profile separate.
- §4 AIR AGAL legality (`README.md:251`), §6 AIR-missing fields via bracket access + try/catch,
  §7 debugging discipline (`README.md:287`: `System.output` not `trace`, flush before reading logs), §8 UI overlay
  single-writer and 32px title-bar geometry (`README.md:321`).

Never edit `../as3compiler` while doing `asaot3d` work unless explicitly assigned a compiler workstream. Do
not commit or push automatically. Keep generated build/run evidence in `temp/` (git-ignored), and leave
existing untracked user binaries untouched.

## Light documentation check (no heavy framework)

`package.json` has one lightweight script (there is no project-wide Node lint/test framework here; `apps/*`
and `probes/*` checks are compiler-linked smoke suites):

```sh
node tools/gen-agent-docs.cjs --check   # same as: npm run check:agent-docs
```

If you change public declarations in `kit/asaot/three/` or `seam/asaot/three/app/Stage3DApp.as`, or edit
`tools/agent-docs-curated.md`, regenerate `skills/asaot3d/references/api.md` with `node tools/gen-agent-docs.cjs`
and re-run the check. Never hand-edit the generated `api.md`.

## Where the compiler's `AGENTS.md` lives (dangling-reference clarification)

Historical docs and comments here cite `AGENTS.md §1.5` or `§2.4` for compiler rules. That file is **not**
`as3compiler/AGENTS.md` and **not** this repository's root `AGENTS.md`: it is
`<workspace>/.talkmed-agentpilot/AGENTS.md` (i.e. `../.talkmed-agentpilot/AGENTS.md` next to this checkout
in the standard workspace layout). It governs compiler development and AS3/C red lines. References using
`AGENTS.md` in `three-borrow-map.md`, `three-api-design.md`, and tool comments mean that compiler rules file
(README's top route box and `docs/web-gallery.md` also state this explicitly).
