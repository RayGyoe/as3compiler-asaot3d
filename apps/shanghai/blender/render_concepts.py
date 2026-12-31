# render_concepts.py -- Blender Cycles concept renders for the Shanghai cinematic targets.
# Cameras match Shanghai.as VIEWS 0, 1, 3, 5, 7 1:1 for same-angle A/B comparison.
# Coordinates: engine (ex, ey, ez) -> Blender (ex, -ez, ey); object yaw -> rotation_euler.z = yaw.

import bpy
import math
import os
import sys
import json
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import sh_models
import build_landmarks as bl

argv = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else []
OUT = os.path.abspath(argv[argv.index('--out') + 1]) if '--out' in argv else os.path.join(HERE, '..', 'docs', 'concept')
META = os.path.abspath(argv[argv.index('--meta') + 1]) if '--meta' in argv else os.path.abspath(os.path.join(HERE, '..', '..', '..', 'assets', 'shanghai', 'meta.json'))
os.makedirs(OUT, exist_ok=True)

with open(META, 'r', encoding='utf-8') as f:
    _meta = json.load(f)
SPEC = {l['key']: l for l in _meta['landmarks']}


def lin(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def srgb_hex(h):
    return (lin(((h >> 16) & 255) / 255.0), lin(((h >> 8) & 255) / 255.0), lin((h & 255) / 255.0), 1.0)


def setup_cycles(samples=80):
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    prefs = bpy.context.preferences.addons['cycles'].preferences
    chosen = 'CPU'
    for ctype in ('OPTIX', 'CUDA'):
        try:
            prefs.compute_device_type = ctype
            prefs.get_devices()
            gpus = [d for d in prefs.devices if d.type == 'GPU']
            if gpus:
                for d in prefs.devices:
                    d.use = (d.type == 'GPU')
                chosen = ctype
                break
        except Exception:
            pass
    scene.cycles.device = 'GPU' if chosen != 'CPU' else 'CPU'
    scene.cycles.samples = samples
    scene.cycles.use_adaptive_sampling = True
    scene.cycles.adaptive_threshold = 0.025
    scene.cycles.use_denoising = True
    try:
        scene.cycles.denoiser = 'OPENIMAGEDENOISE'
    except Exception:
        pass
    scene.cycles.max_bounces = 6
    scene.cycles.diffuse_bounces = 3
    scene.cycles.glossy_bounces = 4
    scene.cycles.transmission_bounces = 4
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 800
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'
    scene.view_settings.view_transform = 'AgX'
    for look_name in ('AgX - Medium High Contrast', 'Medium High Contrast'):
        try:
            scene.view_settings.look = look_name
            break
        except Exception:
            pass
    scene.view_settings.exposure = 0.0
    print('CYCLES DEVICE =', chosen, flush=True)


def set_world_sky(top_hex, horizon_hex, strength=1.0, bottom_hex=0x06090f):
    w = bpy.data.worlds.new('SkyWorld')
    bpy.context.scene.world = w
    w.use_nodes = True
    nt = w.node_tree
    nt.nodes.clear()
    geo = nt.nodes.new('ShaderNodeNewGeometry')
    vneg = nt.nodes.new('ShaderNodeVectorMath')
    vneg.operation = 'SCALE'
    vneg.inputs['Scale'].default_value = -1.0
    sep = nt.nodes.new('ShaderNodeSeparateXYZ')
    mn = nt.nodes.new('ShaderNodeMapRange')
    mn.inputs['From Min'].default_value = -0.03
    mn.inputs['From Max'].default_value = 0.60
    mn.inputs['To Min'].default_value = 0.0
    mn.inputs['To Max'].default_value = 1.0
    mn.clamp = True
    ramp = nt.nodes.new('ShaderNodeValToRGB')
    cr = ramp.color_ramp
    cr.elements[0].position = 0.0
    cr.elements[0].color = srgb_hex(horizon_hex)
    e1 = cr.elements.new(0.45)
    e1.color = srgb_hex(0x1c3a68)
    cr.elements[1].position = 1.0
    cr.elements[1].color = srgb_hex(top_hex)
    bg = nt.nodes.new('ShaderNodeBackground')
    bg.inputs['Strength'].default_value = strength
    out = nt.nodes.new('ShaderNodeOutputWorld')
    nt.links.new(geo.outputs['Incoming'], vneg.inputs[0])
    nt.links.new(vneg.outputs['Vector'], sep.inputs[0])
    nt.links.new(sep.outputs['Z'], mn.inputs['Value'])
    nt.links.new(mn.outputs['Result'], ramp.inputs['Fac'])
    nt.links.new(ramp.outputs['Color'], bg.inputs['Color'])
    nt.links.new(bg.outputs['Background'], out.inputs['Surface'])


def add_sun(elev_deg, azim_deg, energy, color=(1.0, 0.76, 0.5), angle_deg=6.0):
    ld = bpy.data.lights.new('SunKey', 'SUN')
    ld.energy = energy
    ld.color = color
    ld.angle = math.radians(angle_deg)
    ob = bpy.data.objects.new('SunKey', ld)
    bpy.context.scene.collection.objects.link(ob)
    # Direction TO sun from azim (0=+X east, 90=+Y north): point sun -Z along -toSun
    el = math.radians(elev_deg)
    az = math.radians(azim_deg)
    to_sun = Vector((math.cos(el) * math.cos(az), math.cos(el) * math.sin(az), math.sin(el)))
    ob.rotation_euler = (-to_sun).to_track_quat('-Z', 'Y').to_euler()
    ob.location = E(0, 600, 0)
    ob.visible_camera = False
    return ob


def glass_material(mname, mode='windows', warm=True, win_strength=0.55):
    mat = bpy.data.materials.get(mname)
    if mat is None:
        return
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new('ShaderNodeOutputMaterial')
    bsdf = nt.nodes.new('ShaderNodeBsdfPrincipled')
    bsdf.inputs['Roughness'].default_value = 0.16
    bsdf.inputs['Metallic'].default_value = 0.35
    bsdf.inputs['Base Color'].default_value = (0.035, 0.07, 0.11, 1.0)
    bsdf.inputs['Emission Strength'].default_value = win_strength

    if mode == 'show':
        # Gentle vertical flowing gradient with strong saturation (avoid white-out under AgX)
        geom = nt.nodes.new('ShaderNodeNewGeometry')
        sep = nt.nodes.new('ShaderNodeSeparateXYZ')
        mn = nt.nodes.new('ShaderNodeMapRange')
        mn.inputs['From Min'].default_value = 0.0
        mn.inputs['From Max'].default_value = 650.0
        mn.clamp = True
        nt.links.new(geom.outputs['Position'], sep.inputs[0])
        nt.links.new(sep.outputs['Z'], mn.inputs['Value'])
        ramp = nt.nodes.new('ShaderNodeValToRGB')
        cr = ramp.color_ramp
        cr.elements[0].position = 0.0
        cr.elements[0].color = (0.85, 0.015, 0.01, 1)     # China red
        e1 = cr.elements.new(0.22)
        e1.color = (0.98, 0.26, 0.01, 1)                 # gold
        e2 = cr.elements.new(0.45)
        e2.color = (0.01, 0.22, 0.95, 1)                # sapphire
        e3 = cr.elements.new(0.7)
        e3.color = (0.62, 0.01, 0.42, 1)                # magenta
        cr.elements[1].position = 1.0
        cr.elements[1].color = (0.01, 0.62, 0.26, 1)     # jade
        nt.links.new(mn.outputs['Result'], ramp.inputs['Fac'])
        # Modulate brightness in horizontal ribbons so facade reads as media LED
        wave = nt.nodes.new('ShaderNodeTexWave')
        wave.wave_type = 'BANDS'
        wave.bands_direction = 'Z'
        wave.inputs['Scale'].default_value = 0.085
        wave.inputs['Distortion'].default_value = 3.0
        wave.inputs['Detail'].default_value = 1.5
        nt.links.new(geom.outputs['Position'], wave.inputs['Vector'])
        mix_col = nt.nodes.new('ShaderNodeMix')
        mix_col.data_type = 'RGBA'
        mix_col.blend_type = 'MULTIPLY'
        mix_col.inputs['Factor'].default_value = 0.28
        nt.links.new(ramp.outputs['Color'], mix_col.inputs[6])
        nt.links.new(wave.outputs['Color'], mix_col.inputs[7])
        nt.links.new(mix_col.outputs[2], bsdf.inputs['Emission Color'])
        bsdf.inputs['Emission Strength'].default_value = 0.95
        # Mix glass reflections with LED emission
        mix_sh = nt.nodes.new('ShaderNodeMixShader')
        mix_sh.inputs[0].default_value = 0.86
        glass2 = nt.nodes.new('ShaderNodeBsdfPrincipled')
        glass2.inputs['Base Color'].default_value = (0.05, 0.09, 0.14, 1)
        glass2.inputs['Roughness'].default_value = 0.12
        glass2.inputs['Metallic'].default_value = 0.6
        nt.links.new(glass2.outputs['BSDF'], mix_sh.inputs[1])
        nt.links.new(bsdf.outputs['BSDF'], mix_sh.inputs[2])
        nt.links.new(mix_sh.outputs['Shader'], out.inputs['Surface'])
        return

    # Windows: Brick texture with generous dark mullions
    geom = nt.nodes.new('ShaderNodeNewGeometry')
    sep = nt.nodes.new('ShaderNodeSeparateXYZ')
    comb = nt.nodes.new('ShaderNodeCombineXYZ')
    add = nt.nodes.new('ShaderNodeMath')
    add.operation = 'ADD'
    nt.links.new(geom.outputs['Position'], sep.inputs[0])
    nt.links.new(sep.outputs['X'], add.inputs[0])
    nt.links.new(sep.outputs['Y'], add.inputs[1])
    nt.links.new(add.outputs[0], comb.inputs['X'])
    nt.links.new(sep.outputs['Z'], comb.inputs['Y'])
    brick = nt.nodes.new('ShaderNodeTexBrick')
    brick.offset = 0.5
    brick.inputs['Scale'].default_value = 0.25
    brick.inputs['Mortar Size'].default_value = 0.26
    brick.inputs['Mortar Smooth'].default_value = 0.08
    brick.inputs['Bias'].default_value = -0.15
    brick.inputs['Brick Width'].default_value = 0.85
    brick.inputs['Row Height'].default_value = 1.0
    brick.inputs['Color1'].default_value = (1.0, 0.68, 0.32, 1) if warm else (0.45, 0.72, 1.0, 1)
    brick.inputs['Color2'].default_value = (0.55, 0.80, 1.0, 1) if warm else (0.7, 0.85, 1.0, 1)
    brick.inputs['Mortar'].default_value = (0.01, 0.015, 0.025, 1)
    nt.links.new(comb.outputs['Vector'], brick.inputs['Vector'])
    nt.links.new(brick.outputs['Color'], bsdf.inputs['Emission Color'])
    bsdf.inputs['Emission Strength'].default_value = win_strength
    nt.links.new(bsdf.outputs['BSDF'], out.inputs['Surface'])


def heritage_material(name, hex_col, lit_k=0.10):
    mat = bpy.data.materials.get(name)
    if mat is None:
        return
    nt = mat.node_tree
    bsdf = nt.nodes.get('Principled BSDF')
    if bsdf is None:
        return
    col = srgb_hex(hex_col)
    bsdf.inputs['Base Color'].default_value = col
    bsdf.inputs['Roughness'].default_value = 0.82
    bsdf.inputs['Metallic'].default_value = 0.0
    bsdf.inputs['Emission Color'].default_value = (col[0], col[1] * 0.86, col[2] * 0.62, 1)
    bsdf.inputs['Emission Strength'].default_value = lit_k


def emissive_material(name, hex_col, strength):
    mat = bpy.data.materials.get(name)
    if mat is None:
        return
    bsdf = mat.node_tree.nodes.get('Principled BSDF')
    if bsdf is not None:
        bsdf.inputs['Emission Color'].default_value = srgb_hex(hex_col)
        bsdf.inputs['Emission Strength'].default_value = strength


def add_box_mat(name, center, size, color_hex, rough=0.75, metal=0.0, emit=0.0, windows=False, win_emit=0.26):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=center)
    ob = bpy.context.active_object
    ob.name = name
    ob.scale = (size[0], size[1], size[2])
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    mat = bpy.data.materials.new(name + '_mat')
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get('Principled BSDF')
    col = srgb_hex(color_hex)
    bsdf.inputs['Base Color'].default_value = col
    bsdf.inputs['Roughness'].default_value = rough
    bsdf.inputs['Metallic'].default_value = metal
    if windows:
        # Detailed facade brick pattern on cube (world position)
        geom = mat.node_tree.nodes.new('ShaderNodeNewGeometry')
        sep = mat.node_tree.nodes.new('ShaderNodeSeparateXYZ')
        comb = mat.node_tree.nodes.new('ShaderNodeCombineXYZ')
        add = mat.node_tree.nodes.new('ShaderNodeMath')
        add.operation = 'ADD'
        mat.node_tree.links.new(geom.outputs['Position'], sep.inputs[0])
        mat.node_tree.links.new(sep.outputs['X'], add.inputs[0])
        mat.node_tree.links.new(sep.outputs['Y'], add.inputs[1])
        mat.node_tree.links.new(add.outputs[0], comb.inputs['X'])
        mat.node_tree.links.new(sep.outputs['Z'], comb.inputs['Y'])
        brick = mat.node_tree.nodes.new('ShaderNodeTexBrick')
        brick.inputs['Scale'].default_value = 0.22
        brick.inputs['Mortar Size'].default_value = 0.32
        brick.inputs['Brick Width'].default_value = 0.75
        brick.inputs['Row Height'].default_value = 1.0
        brick.inputs['Color1'].default_value = (0.82, 0.60, 0.30, 1)
        brick.inputs['Color2'].default_value = (0.34, 0.56, 0.85, 1)
        brick.inputs['Mortar'].default_value = (0.015, 0.02, 0.03, 1)
        brick.inputs['Mortar Size'].default_value = 0.38
        brick.inputs['Bias'].default_value = -0.42
        mat.node_tree.links.new(comb.outputs['Vector'], brick.inputs['Vector'])
        mat.node_tree.links.new(brick.outputs['Color'], bsdf.inputs['Base Color'])
        mat.node_tree.links.new(brick.outputs['Color'], bsdf.inputs['Emission Color'])
        bsdf.inputs['Emission Strength'].default_value = win_emit
    elif emit > 0:
        bsdf.inputs['Emission Color'].default_value = col
        bsdf.inputs['Emission Strength'].default_value = emit
    ob.data.materials.append(mat)
    return ob


def add_water_plane(name, x0, x1, y0, y1, z, rough=0.06):
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=((x0 + x1) / 2, (y0 + y1) / 2, z))
    ob = bpy.context.active_object
    ob.name = name
    ob.scale = (x1 - x0, y1 - y0, 1.0)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    mat = bpy.data.materials.new(name + '_mat')
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes.get('Principled BSDF')
    bsdf.inputs['Base Color'].default_value = (0.006, 0.014, 0.024, 1.0)
    bsdf.inputs['Roughness'].default_value = rough
    bsdf.inputs['Metallic'].default_value = 0.15
    if 'IOR' in bsdf.inputs:
        bsdf.inputs['IOR'].default_value = 1.333
    noise = nt.nodes.new('ShaderNodeTexNoise')
    noise.inputs['Scale'].default_value = 0.45
    noise.inputs['Detail'].default_value = 5.0
    noise.inputs['Roughness'].default_value = 0.68
    bump = nt.nodes.new('ShaderNodeBump')
    bump.inputs['Strength'].default_value = 0.16
    bump.inputs['Distance'].default_value = 0.28
    nt.links.new(noise.outputs['Fac'], bump.inputs['Height'])
    nt.links.new(bump.outputs['Normal'], bsdf.inputs['Normal'])
    ob.data.materials.append(mat)
    return ob


def place_lm(key):
    spec = SPEC[key]
    fn = bl.BUILDERS[key]
    mb, _info = fn(spec) if fn.__code__.co_argcount == 1 else fn()
    obj = mb.to_object()
    ex, ey, ez = float(spec['x']), float(spec.get('y', 0.0)), float(spec['z'])
    yaw = float(spec.get('yaw', 0.0))
    obj.location = (ex, -ez, ey)
    obj.rotation_euler = (0.0, 0.0, yaw)
    return obj


def add_area(loc, target, energy, size=40.0, color=(1.0, 0.72, 0.34), spread_deg=110.0):
    ld = bpy.data.lights.new('AreaLight', 'AREA')
    ld.shape = 'DISK'
    ld.size = size
    ld.energy = energy
    ld.color = color
    if hasattr(ld, 'spread'):
        ld.spread = math.radians(spread_deg)
    ob = bpy.data.objects.new('AreaLight', ld)
    bpy.context.scene.collection.objects.link(ob)
    ob.location = loc
    ob.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat('-Z', 'Y').to_euler()
    ob.visible_camera = False
    return ob


def add_point(loc, energy, color=(1.0, 0.55, 0.22), radius=1.5):
    ld = bpy.data.lights.new('PointGlowArea', 'AREA')
    ld.shape = 'DISK'
    ld.size = max(1.0, radius * 1.4)
    ld.energy = energy * 2.2
    ld.color = color
    if hasattr(ld, 'spread'):
        ld.spread = math.radians(140.0)
    ob = bpy.data.objects.new('PointGlowArea', ld)
    bpy.context.scene.collection.objects.link(ob)
    ob.location = loc
    ob.rotation_euler = (0.0, 0.0, 0.0)
    ob.visible_camera = False
    return ob


def add_camera(eye, look):
    cd = bpy.data.cameras.new('Cam')
    cd.sensor_fit = 'VERTICAL'
    cd.sensor_height = 36.0
    cd.lens = 36.0 / (2.0 * math.tan(math.radians(55.0) / 2.0))
    cd.clip_start = 0.3
    cd.clip_end = 30000.0
    ob = bpy.data.objects.new('Cam', cd)
    bpy.context.scene.collection.objects.link(ob)
    ob.location = eye
    ob.rotation_euler = (Vector(look) - Vector(eye)).to_track_quat('-Z', 'Y').to_euler()
    bpy.context.scene.camera = ob
    return ob


def E(ex, ey, ez):
    return (ex, -ez, ey)


def render_to(name, exposure=0.0):
    bpy.context.scene.view_settings.exposure = exposure
    path = os.path.join(OUT, name + '.png')
    bpy.context.scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    print('CONCEPT WRITTEN', path, flush=True)


# ===========================================================================
# 1. Lujiazui LED show (camera = view 0)
# ===========================================================================
bl.clean_scene()
setup_cycles(80)
set_world_sky(0x071226, 0x233d66, strength=1.6)
add_sun(28, 65, 0.35, (0.42, 0.56, 0.95), angle_deg=12.0)  # cool moon/sky directional fill
for k in ('shanghai_tower', 'swfc', 'jinmao', 'oriental_pearl', 'aurora_led'):
    place_lm(k)
glass_material('glass-silver', 'show')
glass_material('glass-lm', 'windows', warm=True, win_strength=0.6)
glass_material('glass-gold', 'windows', warm=True, win_strength=0.65)
glass_material('showled-lm', 'show')
emissive_material('lm-pearl', 0xe84478, 0.95)
emissive_material('lm-crown', 0xffd070, 2.2)
emissive_material('lm-gold', 0xf0b83c, 0.22)
emissive_material('lm-bronze', 0x3f9e78, 0.12)
heritage_material('bund-heritage', 0xd9cdb8, 0.10)

add_water_plane('Huangpu', -360, 355, -2600, 2400, -0.15, rough=0.045)
add_box_mat('PuxiBank', E(-1900, -1.5, 0), (3060, 5200, 2.8), 0x141920, rough=0.85)
add_box_mat('PudongBank', E(1960, -1.5, 0), (3200, 5200, 2.8), 0x161e28, rough=0.8)
for i, (cx, cz, w, d, h) in enumerate([
    (120, -680, 75, 65, 210), (240, -780, 68, 70, 240), (160, -520, 62, 60, 165),
    (780, 520, 65, 62, 165), (920, 620, 70, 70, 220), (1440, 260, 66, 70, 205),
    (1400, -120, 72, 64, 190), (560, -900, 60, 60, 175), (1200, -680, 78, 70, 245),
]):
    add_box_mat('ContextTower%d' % i, E(cx, h / 2, cz), (w, d, h), 0x1c2c40, rough=0.25, metal=0.3, windows=True)
for zz in range(-600, 601, 160):
    add_point(E(345, 10, zz), 2200, (1.0, 0.62, 0.25), radius=2.0)
cam1 = add_camera(E(-358, 62, -150), E(1020, 235, 50))
deps = bpy.context.evaluated_depsgraph_get()
org = Vector(E(-358, 62, -150))
direction = (cam1.matrix_world.to_3x3() @ Vector((0.0, 0.44, -1.0))).normalized()
ok, loc, norm, idx, ob_hit, mat = bpy.context.scene.ray_cast(deps, org, direction)
print('TOP RAY HIT:', ob_hit.name if ok and ob_hit else 'WORLD', loc if ok else None, flush=True)
render_to('concept-1-lujiazui-show', exposure=0.05)

# ===========================================================================
# 2. Bund heritage golden hour blue-hour (camera = view 1)
# ===========================================================================
bl.clean_scene()
setup_cycles(80)
set_world_sky(0x274a7c, 0xe89c72, strength=1.3)
add_sun(7, 285, 1.1, (1.0, 0.62, 0.30), angle_deg=8.0)  # low warm sunset from west behind Bund
for k in ('bund_customs', 'bund_peace', 'bund_hsbc', 'bund_boc'):
    place_lm(k)
tune_win = glass_material('glass-lm', 'windows', warm=True, win_strength=0.55)
heritage_material('bund-heritage', 0xe0d2b8, 0.16)
heritage_material('lm-stone', 0xd8ccb6, 0.12)
heritage_material('lm-white', 0xf1efe8, 0.08)
heritage_material('lm-stone-dark', 0x9c9488, 0.06)
emissive_material('lm-bronze', 0x4e9a7c, 0.18)

add_water_plane('Huangpu', -360, 355, -2600, 2400, -0.15, rough=0.05)
add_box_mat('PuxiBank', E(-1900, -1.5, 0), (3060, 5200, 2.8), 0x2a3038, rough=0.75)
add_box_mat('PudongBank', E(1960, -1.5, 0), (3200, 5200, 2.8), 0x232c36, rough=0.75)
for i, zpos in enumerate(range(-780, 760, 86)):
    if abs(zpos - (-46)) < 62 or abs(zpos - (-365)) < 62 or abs(zpos - 35) < 68 or abs(zpos - (-265)) < 48:
        continue
    h = 26 + ((i * 7) % 18)
    add_box_mat('BundBlock%d' % i, E(-458, h / 2, zpos), (50, 68, h), 0xd8cab0, rough=0.85, windows=True)
# Soft wide golden floodlights washing Bund facades evenly
for zz in range(-760, 760, 130):
    add_area(E(-365, 18, zz), E(-450, 42, zz), 65000, size=55.0, color=(1.0, 0.70, 0.32), spread_deg=115.0)
for i, (px, pz, ph) in enumerate([(-1280, -520, 220), (-1360, -280, 290), (-1450, -40, 190), (-1320, 210, 250), (-1400, 460, 225), (-1500, -740, 310)]):
    add_box_mat('PuxiBgt%d' % i, E(px, ph / 2, pz), (56, 62, ph), 0x1a2838, rough=0.3, windows=True)
add_camera(E(155, 32, -120), E(-420, 55, -60))
render_to('concept-2-bund-heritage', exposure=0.15)

# ===========================================================================
# 3. Waibaidu bridge blue hour (camera = view 3)
# ===========================================================================
bl.clean_scene()
setup_cycles(80)
set_world_sky(0x10264c, 0x4a6b96, strength=1.25)
add_sun(8, 105, 0.75, (1.0, 0.64, 0.36), angle_deg=9.0)
add_sun(38, 250, 0.35, (0.42, 0.62, 1.0), angle_deg=14.0)
bridge = place_lm('waibaidu')
place_lm('oriental_pearl')
glass_material('glass-lm', 'windows', warm=True, win_strength=0.65)
emissive_material('lm-pearl', 0xe84478, 1.1)
mat_steel = bpy.data.materials.get('lm-steel')
if mat_steel:
    b = mat_steel.node_tree.nodes.get('Principled BSDF')
    b.inputs['Metallic'].default_value = 0.42
    b.inputs['Roughness'].default_value = 0.36

# Bridge yaw: local +X along (cos yaw, -sin yaw) in engine xz; local Z lateral
yaw = float(SPEC['waibaidu']['yaw'])
ux, uz = math.cos(yaw), -math.sin(yaw)   # along bridge span
vx, vz = math.sin(yaw), math.cos(yaw)    # across bridge width
cx0, cz0 = -405.8, -786.6

def bridge_box(name, along, lat, yc, span_l, wid_l, h, hex_col, rough=0.85, windows=False):
    wx = cx0 + ux * along + vx * lat
    wz = cz0 + uz * along + vz * lat
    ob = add_box_mat(name, E(wx, yc, wz), (span_l, wid_l, h), hex_col, rough=rough, windows=windows)
    ob.rotation_euler = (0.0, 0.0, yaw)
    return ob

# Bridge local X is bridge SPAN (crosses creek from along=-60 to along=+60).
# Creek flows along local Z (wid_l), so channel is narrow in along (x in [-33,+33]) and long in lat.
bridge_box('CreekWater', 0, 0, -0.25, 66.0, 2600.0, 0.3, 0x0e1c2c, rough=0.045)
bridge_box('BankWestSpan', -340.0, 0, -1.2, 614.0, 2600.0, 2.4, 0x1c232c)
bridge_box('BankEastSpan', 340.0, 0, -1.2, 614.0, 2600.0, 2.4, 0x1c232c)
# Keep camera side (lat around -242) free of tall boxes near the sightline; buildings sit on far bank & flanks
bridge_box('BroadwayBase', 86.0, 92.0, 14.0, 78.0, 48.0, 26.0, 0x7a4c3a, windows=True)
bridge_box('BroadwayMid', 86.0, 92.0, 39.0, 64.0, 38.0, 26.0, 0x845341, windows=True)
bridge_box('BroadwayTop', 86.0, 92.0, 61.0, 44.0, 28.0, 20.0, 0x8c5a46, windows=True)
for k_i, along in enumerate((-310, -245, -180, 170, 235, 305)):
    hh = 30 + (k_i * 11) % 28
    bridge_box('FarBankBldg%d' % k_i, float(along), 118.0, hh / 2, 48.0, 40.0, hh, 0x303842, windows=True)
for k_i, latv in enumerate((-310, 260, 340)):
    hh = 26 + k_i * 12
    bridge_box('SideBldg%d' % k_i, -150.0, float(latv), hh / 2, 42.0, 40.0, hh, 0x3a3430, windows=True)
for lx in (-44, -16, 16, 44):
    add_point(E(cx0 + ux * lx, 15, cz0 + uz * lx), 2600, (1.0, 0.66, 0.28), radius=2.0)
for i, (cx, cz, h) in enumerate([(880, -120, 190), (980, -260, 240), (1080, -380, 160), (760, -60, 135)]):
    add_box_mat('Bgt%d' % i, E(cx, h / 2, cz), (58, 60, h), 0x162433, rough=0.3, windows=True)
add_camera(E(-635, 28, -868), E(-350, 22, -742))
render_to('concept-3-waibaidu-bluehour', exposure=0.05)

# ===========================================================================
# ===========================================================================
# 4. Yuyuan Huxinting lanterns & zigzag bridge (camera = view 5)
# ===========================================================================
bl.clean_scene()
setup_cycles(80)
set_world_sky(0x0a1832, 0x2a4870, strength=1.5)
add_sun(30, 140, 0.65, (0.5, 0.66, 1.0), angle_deg=12.0)
place_lm('huxinting')
heritage_material('lm-stone', 0xbfb4a2, 0.08)
heritage_material('lm-white', 0xd6cdbc, 0.10)
emissive_material('lm-warm-light', 0xffb85c, 1.0)
emissive_material('lm-lantern', 0xff2e18, 3.0)
emissive_material('lm-gold', 0xe8b038, 0.35)
add_water_plane('PondWater', -330, -160, -1150, -950, 0.20, rough=0.045)
add_area(E(-245.5, 28, 1055), E(-245.5, 5, 1055), 26000, size=32.0, color=(1.0, 0.68, 0.34), spread_deg=120.0)
for dx, dz in [(-18, -14), (18, -14), (-18, 14), (18, 14), (0, -30), (0, 30)]:
    add_point(E(-245.5 + dx, 7.0, 1055.1 + dz), 850, (1.0, 0.32, 0.12), radius=1.2)
add_camera(E(-286, 23, 1096), E(-245, 11, 1055))
render_to('concept-4-huxinting-lanterns', exposure=0.25)

# ===========================================================================
# 5. Jing'an Temple golden roofs at blue hour (camera = view 7)
# ===========================================================================
bl.clean_scene()
setup_cycles(80)
set_world_sky(0x142c54, 0x887268, strength=1.25)
add_sun(14, 75, 1.05, (1.0, 0.62, 0.28), angle_deg=10.0)   # warm western low sun on gold roofs
add_sun(40, 270, 0.45, (0.45, 0.62, 1.0), angle_deg=14.0)  # cool sky fill
place_lm('jingan_temple')
heritage_material('lm-red', 0xa82c24, 0.22)
heritage_material('lm-stone', 0x9e9482, 0.04)
heritage_material('lm-white', 0xc0b6a6, 0.05)
emissive_material('lm-warm-light', 0xffb04c, 0.85)
mat_gold = bpy.data.materials.get('lm-gold')
if mat_gold:
    b = mat_gold.node_tree.nodes.get('Principled BSDF')
    b.inputs['Base Color'].default_value = srgb_hex(0xf0bc3e)
    b.inputs['Metallic'].default_value = 0.45
    b.inputs['Roughness'].default_value = 0.30
    b.inputs['Emission Color'].default_value = srgb_hex(0xe89c22)
    b.inputs['Emission Strength'].default_value = 0.22
add_box_mat('TempleCourt', E(-4704, -0.3, 1415), (360, 400, 0.3), 0x2b2926, rough=0.85)
# Surrounding Jing'an CBD high-rises framing the golden temple
for i, (cx, cz, w, d, h) in enumerate([
    (-4900, 1280, 65, 70, 210), (-4510, 1260, 70, 72, 245), (-5020, 1450, 62, 66, 175),
    (-4380, 1430, 72, 68, 195), (-4860, 1180, 66, 62, 230), (-4540, 1650, 68, 64, 165),
]):
    add_box_mat('JinganBgt%d' % i, E(cx, h / 2, cz), (w, d, h), 0x1a2838, rough=0.25, windows=True)
for dx, dz in [(-56, -40), (56, -40), (-56, 0), (56, 0), (-56, 40), (56, 40), (0, -66), (0, 66)]:
    add_area(E(-4703.8 + dx, 4.0, 1408.7 + dz), E(-4703.8 + dx * 0.55, 28, 1408.7 + dz * 0.55),
             52000, size=24.0, color=(1.0, 0.58, 0.16), spread_deg=110.0)
add_camera(E(-4704, 42, 1550), E(-4704, 26, 1409))
render_to('concept-5-jingan-goldroof', exposure=0.25)

print('ALL 5 CONCEPTS DONE', flush=True)
