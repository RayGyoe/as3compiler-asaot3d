'use strict';
// Local read-only static server for slop-newyork@3c90d3d + deterministic window.__ab hook.
// Disk files in REF_DIR are NEVER modified. Two in-memory rewrites:
//   - index.html: three.js CDN importmap URLs -> /three/... (served from local disk cache)
//   - js/main.js:  ?msaa=0 antialias branch + window.__ab hook installed at end of initApp()
const fs = require('fs');
const http = require('http');
const path = require('path');

const MIME = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.json': 'application/json', '.png': 'image/png', '.webp': 'image/webp', '.svg': 'image/svg+xml',
  '.ttf': 'font/ttf', '.woff2': 'font/woff2', '.txt': 'text/plain; charset=utf-8',
};

function buildHookSource() {
  return `
  window.__abInstall = (h) => {
    const {
      renderer, scene, lightingSystem, cityGrid, cityBlocks, streetLight, screenLight,
      streetDetails, trafficSystem, highwayTraffic, controllerManager, cameraSystem,
      rendering, renderPipeline, colorGrade, ui, THREE, billboards, audioSystem,
      heightMap, screens, channelLight, CHANNEL_COUNT, landmarkColliders
    } = h;
    const origCamUpdate = cameraSystem.update.bind(cameraSystem);
    let frozen = false;
    const LAYERS_LIGHT = 7;

    function setHud(mode) {
      const show = mode === 'full' || mode === 'minimal';
      const setD = (id, disp) => { const el = document.getElementById(id); if (el) el.style.display = disp; };
      setD('hud', show ? 'block' : 'none');
      setD('btn-menu', show ? 'block' : 'none');
      setD('hud-fps', mode === 'full' ? 'block' : 'none');
      setD('touch-controls', 'none');
      setD('menu', 'none');
      setD('loading-overlay', 'none');
      const hint = document.getElementById('hud-hint');
      if (hint) hint.style.display = 'none';
      const menu = document.getElementById('menu');
      if (menu) menu.classList.add('hidden');
    }

    function setDynamic(vis) {
      // Hide moving instanced vehicle/pedestrian/contact-shadow meshes but KEEP the
      // TrafficClusteredLights / HighwayClusteredLights light groups so lighting stays unchanged.
      trafficSystem.group.children.forEach((c) => {
        if (c.name !== 'TrafficClusteredLights' && !(c.isGroup && c.children.some((x) => x.isLight))) c.visible = vis;
      });
      highwayTraffic.group.children.forEach((c) => {
        if (!(c.isGroup && (c.name.includes('Lights') || c.children.some((x) => x.isLight)))) c.visible = vis;
      });
      for (const ent of Object.values(controllerManager.entities)) {
        if (ent && ent.mesh) ent.mesh.visible = vis;
        if (ent && ent.cockpit && ent.cockpit !== ent.mesh) { /* cockpit is child of mesh */ }
      }
      const cyc = controllerManager.entities.cyclist;
      if (cyc && cyc.helmet && cyc.helmet !== cyc.mesh) cyc.helmet.visible = vis;
    }

    function setLook(id) {
      lightingSystem.applyPreset(id, true);
      colorGrade.applyPreset(id);
    }

    function setPose(spec) {
      const camera = cameraSystem.camera;
      camera.position.set(spec.pos[0], spec.pos[1], spec.pos[2]);
      camera.up.set(0, 1, 0);
      camera.lookAt(new THREE.Vector3(spec.lookPos[0], spec.lookPos[1], spec.lookPos[2]));
      camera.fov = spec.fov;
      camera.near = spec.near !== undefined ? spec.near : 0.35;
      camera.updateProjectionMatrix();
      camera.updateMatrixWorld(true);
      cameraSystem.currentPos.copy(camera.position);
      cameraSystem.currentLookAt.set(spec.lookPos[0], spec.lookPos[1], spec.lookPos[2]);
      cameraSystem.activePresetId = spec.presetId || 'fifthAve';
    }

    window.__ab = {
      THREE, renderer, scene, camera: cameraSystem.camera, landmarkColliders, cityBlocks,
      inspectLightData() {
        const hm = heightMap;
        const sl = screenLight ? {
          min: screenLight.min.toArray(), size: screenLight.size.toArray(),
          volumeW: screenLight.volume.image.width, volumeH: screenLight.volume.image.height, volumeD: screenLight.volume.image.depth
        } : null;
        const clVals = [];
        for (let c = 0; c < (CHANNEL_COUNT || 0); c++) { try { const v = channelLight(c); clVals.push([v.x ?? v.r, v.y ?? v.g, v.z ?? v.b]); } catch (e) {} }
        return {
          heightMap: { width: hm.width, depth: hm.depth, minX: hm.minX, minZ: hm.minZ, cell: hm.cell, floatCount: hm.data.length },
          screensCount: screens ? screens.length : 0, channels: CHANNEL_COUNT || 0, channelSample: clVals, screenLight: sl,
          fogHeight: lightingSystem.uFogHeight ? lightingSystem.uFogHeight.value : null
        };
      },
      info() {
        return {
          samples: renderer.samples, canvasW: renderer.domElement.width, canvasH: renderer.domElement.height,
          innerW: window.innerWidth, innerH: window.innerHeight, dpr: window.devicePixelRatio,
          webgpu: !!(renderer.backend && renderer.backend.isWebGPUBackend),
          activePreset: lightingSystem.activePresetId,
          envW: lightingSystem.envRenderTarget && lightingSystem.envRenderTarget.width,
          envH: lightingSystem.envRenderTarget && lightingSystem.envRenderTarget.height,
          readPixelsMethods: Object.getOwnPropertyNames(Object.getPrototypeOf(renderer)).filter((k) => /read|copy|texture|RenderTarget/i.test(k))
        };
      },
      async prepare() {
        renderer.setAnimationLoop(null);
        try { audioSystem.dispose(); } catch (e) {}
        frozen = true;
        cameraSystem.update = function () {};
        try { localStorage.setItem = function () {}; } catch (e) {}
        const lm = await import('./landmarks.js');
        const cm = await import('./cameras.js');
        const lawn = lm.bryantParkLawn ? JSON.parse(JSON.stringify(lm.bryantParkLawn)) : null;
        setHud('off');
        setDynamic(true);
        return { lawn, cameraPresets: cm.CAMERA_PRESETS, mode: controllerManager.activeMode, info: this.info() };
      },
      computeCameraPoses() {
        // Re-enable reference camera update only for controlled deterministic derivation.
        cameraSystem.update = origCamUpdate;
        const camera = cameraSystem.camera;
        const out = {};
        const ids = ['centralPark', 'fifthAve', 'timesSquare', 'chryslerGCT', 'observatory', 'bryantPark', 'waterfront', 'drone'];
        for (const id of ids) {
          cameraSystem.setCameraPreset(id, true);
          cameraSystem.update(1 / 60, 0); // snapImmediately -> initialized=false -> exact desiredPos at elapsed=0
          camera.updateMatrixWorld(true);
          out['preset:' + id] = {
            pos: camera.position.toArray(), lookPos: cameraSystem.currentLookAt.toArray(),
            fov: camera.fov, near: camera.near
          };
        }
        // Natural follow-camera landings from fixed teleports (120 steps of 1/60 s with zero input).
        const landings = [
          ['land:empire-chase', 'car', 'empire', 'chase'],
          ['land:timessq-chase', 'car', 'timessq', 'chase'],
          ['land:timessq-action', 'car', 'timessq', 'action'],
          ['land:henge-chase', 'car', 'henge', 'chase'],
          ['land:owtc-chase', 'car', 'owtc', 'chase'],
        ];
        return (async () => {
          const cc = await import('./city-config.js');
          for (const [key, mode, tp, camPreset] of landings) {
            const t = cc.TELEPORT_LOCATIONS[tp];
            controllerManager.setMode(mode);
            cameraSystem.setCameraPreset(camPreset, true);
            cameraSystem.resetOrbit();
            controllerManager.teleportActiveTo(t.x, t.z, t.heading, t.y !== undefined ? t.y : 0);
            const ent = controllerManager.getActiveEntity();
            for (let i = 0; i < 120; i++) {
              controllerManager.update(1 / 60, i / 60, cameraSystem.currentPos);
              origCamUpdate(1 / 60, i / 60);
            }
            camera.updateMatrixWorld(true);
            out[key] = {
              pos: camera.position.toArray(), lookPos: cameraSystem.currentLookAt.toArray(),
              fov: camera.fov, near: camera.near,
              entity: { pos: ent.position.toArray(), heading: ent.heading, type: ent.type }
            };
          }
          // A15 helicopter cockpit at fixed hover (0, 120, 200), heading 0 (south +z).
          controllerManager.setMode('helicopter');
          const he = controllerManager.getActiveEntity();
          he.position.set(0, 120, 200);
          he.heading = 0;
          if (he.speed !== undefined) he.speed = 0;
          he.mesh.position.copy(he.position);
          he.mesh.rotation.set(0, 0, 0);
          he.mesh.updateMatrixWorld(true);
          cameraSystem.setCameraPreset('pov', true);
          controllerManager.update(0, 20, cameraSystem.currentPos);
          origCamUpdate(1 / 60, 20);
          camera.updateMatrixWorld(true);
          out['land:heli-pov'] = {
            pos: camera.position.toArray(), lookPos: cameraSystem.currentLookAt.toArray(),
            fov: camera.fov, near: camera.near,
            entity: { pos: he.position.toArray(), heading: he.heading, type: he.type }
          };
          cameraSystem.update = function () {};
          return out;
        })();
      },
      applyShot(spec) {
        setHud(spec.hud || 'off');
        setDynamic(!!spec.dynamic);
        const look = spec.look || 'golden';
        setLook(look);
        setPose(spec);
        if (spec.dynamic && spec.mode) {
          try { controllerManager.setMode(spec.mode); } catch (e) {}
          setPose(spec); // setMode may touch preset
        }
        if (spec.dynamic && spec.entity && !spec.__abEntityPinned) {
          try {
            if (spec.mode) controllerManager.setMode(spec.mode);
            const ent = controllerManager.getActiveEntity();
            if (ent) {
              ent.position.set(spec.entity.pos[0], spec.entity.pos[1], spec.entity.pos[2]);
              ent.heading = spec.entity.heading;
              if (ent.speed !== undefined) ent.speed = 0;
              if (ent.mesh) { ent.mesh.position.copy(ent.position); ent.mesh.rotation.set(0, ent.heading, 0); ent.mesh.updateMatrixWorld(true); }
            }
          } catch (e) {}
        }
        return { activePreset: lightingSystem.activePresetId, fov: cameraSystem.camera.fov };
      },
      async renderFrames(n) {
        const count = n || 90;
        const camera = cameraSystem.camera;
        const cx = cameraSystem.currentPos.x, cz = cameraSystem.currentPos.z;
        for (let i = 0; i < count; i++) {
          lightingSystem.update(cameraSystem.currentPos);
          streetLight.update(renderer, cameraSystem.currentPos, lightingSystem.sunLight);
          if (screenLight) screenLight.update(renderer);
          cityBlocks.update(cx, cz);
          if (cityBlocks.updateLights) cityBlocks.updateLights(camera);
          if (streetDetails.update) streetDetails.update(camera);
          // Fixed elapsed=0: billboard animation & signal clocks stay deterministic at t=0.
          billboards.update(renderer, camera, 0);
          streetDetails.signalClock.value = 0;
          ui.update(0);
          colorGrade.update(1 / 60);
          renderPipeline.render();
          if (i % 15 === 14 && renderer.backend.device) {
            await renderer.backend.device.queue.onSubmittedWorkDone();
          }
        }
        if (renderer.backend.device) await renderer.backend.device.queue.onSubmittedWorkDone();
        return { rendered: count, frameTime: renderer.info.render ? renderer.info.render.calls : -1 };
      },
      __internals: { h, setLook, setPose, setHud, setDynamic }
    };
  };
`;
}

async function startAbServer({ refDir, cacheDir, port = 0 }) {
  refDir = path.resolve(refDir);
  cacheDir = cacheDir || path.resolve(refDir, '..', '..', 'three-cdn-cache');
  fs.mkdirSync(cacheDir, { recursive: true });
  const server = http.createServer(async (req, res) => {
    try {
      const u = new URL(req.url, 'http://127.0.0.1');
      let p = decodeURIComponent(u.pathname);
      if (p === '/') p = '/index.html';

      // Cached three.js npm tree from jsDelivr (offline once populated).
      if (p.startsWith('/three/')) {
        const rel = p.slice('/three/'.length).replace(/\.\./g, '');
        const file = path.join(cacheDir, rel);
        if (!fs.existsSync(file)) {
          const upstream = 'https://cdn.jsdelivr.net/npm/three@0.188.0/' + rel.split('/').map(encodeURIComponent).join('/');
          const resp = await fetch(upstream);
          if (!resp.ok) { res.writeHead(resp.status); res.end('three fetch failed: ' + upstream); return; }
          const buf = Buffer.from(await resp.arrayBuffer());
          fs.mkdirSync(path.dirname(file), { recursive: true });
          fs.writeFileSync(file, buf);
        }
        const ext = path.extname(file).toLowerCase();
        res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream', 'Access-Control-Allow-Origin': '*' });
        fs.createReadStream(file).pipe(res);
        return;
      }

      const safeRel = p.replace(/^\/+/, '');
      if (safeRel.includes('..')) { res.writeHead(403); res.end(); return; }
      const file = path.join(refDir, safeRel);
      if (!fs.existsSync(file) || !fs.statSync(file).isFile()) { res.writeHead(404); res.end('not found: ' + p); return; }

      if (p === '/index.html') {
        let html = fs.readFileSync(file, 'utf8');
        html = html.replace(/https:\/\/cdn\.jsdelivr\.net\/npm\/three@0\.188\.0\//g, '/three/');
        res.writeHead(200, { 'Content-Type': MIME['.html'] });
        res.end(html);
        return;
      }
      if (p === '/js/main.js') {
        let js = fs.readFileSync(file, 'utf8');
        if (js.includes('antialias: !isFirefox,')) {
          js = js.replace('antialias: !isFirefox,', "antialias: !(isFirefox || new URLSearchParams(location.search).get('msaa') === '0'),");
        }
        const tailRe = /\r?\n\}\r?\n\r?\ninitApp\(\);\s*$/;
        if (!tailRe.test(js)) throw new Error('main.js initApp tail anchor not found');
        const hookArgs = 'window.__abInstall({ renderer, scene, lightingSystem, cityGrid, cityBlocks, streetLight, screenLight, streetDetails, trafficSystem, highwayTraffic, controllerManager, cameraSystem, rendering, renderPipeline, colorGrade, ui, THREE, billboards, audioSystem, heightMap, screens, channelLight, CHANNEL_COUNT, landmarkColliders });';
        js = js.replace(tailRe, '\n  ' + hookArgs + '\n}\n\ninitApp();\n');
        js = buildHookSource() + '\n' + js;
        res.writeHead(200, { 'Content-Type': MIME['.js'] });
        res.end(js);
        return;
      }
      const ext = path.extname(file).toLowerCase();
      res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream', 'Access-Control-Allow-Origin': '*' });
      fs.createReadStream(file).pipe(res);
    } catch (e) {
      res.writeHead(500); res.end(String(e && e.message || e));
    }
  });
  await new Promise((r) => server.listen(port, '127.0.0.1', r));
  const addr = server.address();
  return { url: 'http://127.0.0.1:' + addr.port, port: addr.port, close: () => new Promise((r) => server.close(r)) };
}

module.exports = { startAbServer };
