# sh_models.py -- shared parametric modelling toolkit for Shanghai landmarks.
#
# COORDINATE CONTRACT (never deviate):
#   Modelling is written in ENGINE LOCAL coordinates:
#     x = local front direction (+X facade normal for Bund buildings, span axis for bridges)
#     y = height above model ground (y=0)
#     z = lateral axis (frontage direction)
#   Blender's world space maps via P(x, y, z) = (x, -z, y) -- a pure rotation with det=+1:
#     Blender X -> East/engine +x, Blender Y -> North (engine -z), Blender Z -> Up/engine +y.
#   When exported with export_yup=True, glTF coords are (bx, bz, -by) = (x, y, z) = engine coords!
#   Also, in Blender's own map view: (bx, by) is simply (east, north) so top-down cameras read naturally.
#
# MeshBuilder:
#   * accumulates triangles per named material slot
#   * welds vertices WITHIN a smoothing group (so cylinders/spheres are smooth inside and crisp
#     against flat caps or adjacent primitives)
#   * orients every face against an explicit outward hint vector (cross(b-a,c-a) dot hint >= 0)
#   * generates UVs in TEXTURE PERIOD units for vertical/loft faces (u along arc length, v = y/periodV)

import bpy
import math
import mathutils

# Material table: name -> (base_hex_rgb_srgb, roughness, metallic, emission_hex_or_None, emission_strength, double_sided)
# Names matter for the AS3 runtime:
#   'bund-heritage' -> warm golden architectural uplight in CityNative (uUplift = 1)
#   contains 'glass' -> curtain-wall probe + curtain-wall LED show (uShowK = 1)
#   contains 'showled' -> full-panel LED media facade show (uShowK = 2)
MAT_DEFS = {
    'brick-facade': (0x9e4a38, 0.8, 0.0, None, 0.0, False),
    'bund-heritage': (0xd9cdb8, 0.80, 0.0, None, 0.0, False),
    'lm-stone':      (0xcfc7b8, 0.85, 0.0, None, 0.0, False),
    'lm-stone-dark': (0x8d867a, 0.88, 0.0, None, 0.0, False),
    'lm-white':      (0xf1efe8, 0.55, 0.0, None, 0.0, False),
    'glass-lm':      (0x5c8094, 0.20, 0.0, None, 0.0, False),  # runtime binds facade texture + probe
    'glass-gold':    (0xc9a25c, 0.24, 0.0, None, 0.0, False),  # name contains 'glass'
    'glass-dark':    (0x2c4254, 0.18, 0.0, None, 0.0, False),
    'lm-silver':     (0xc4ccd4, 0.32, 0.65, None, 0.0, False),
    'lm-steel':      (0x65777a, 0.48, 0.55, None, 0.0, False), # Waibaidu grey-green painted steel
    'lm-cable':      (0xdde2e8, 0.42, 0.35, None, 0.0, False),
    'lm-gold':       (0xe6b43c, 0.26, 0.78, None, 0.0, False), # temple golden roof tiles
    'lm-bronze':     (0x4e8a74, 0.52, 0.45, None, 0.0, False), # oxidised copper green (Peace, HSBC)
    'lm-pearl':      (0xb54c6e, 0.36, 0.30, None, 0.0, False), # Oriental Pearl mauve-magenta spheres
    'lm-red':        (0x9c2420, 0.72, 0.0, None, 0.0, False),  # temple columns / shikumen accents
    'lm-brick':      (0x9b4b35, 0.86, 0.0, None, 0.0, False),  # Wukang red brick
    'lm-tile':       (0x2d363b, 0.62, 0.1, None, 0.0, False),  # Jiangnan dark grey roof tiles
    'showled-lm':    (0x101820, 0.35, 0.1, None, 0.0, False),  # LED media facade -> uShowK = 2
    'lm-warm-light': (0xffd58a, 0.40, 0.0, (1.0, 0.72, 0.28), 3.0, False),
    'lm-lantern':    (0xff3b22, 0.45, 0.0, (1.0, 0.22, 0.08), 2.6, False),
    'lm-crown':      (0xffe6b0, 0.30, 0.0, (1.0, 0.82, 0.45), 2.4, False),
    'river-water':   (0x1d3336, 0.12, 0.0, None, 0.0, False),  # maps to shared river water material
    'lm-trunk':      (0x5b4636, 0.95, 0.0, None, 0.0, False),
    'lm-foliage':    (0x6f8b3d, 0.88, 0.0, None, 0.0, False),
    'lm-asphalt':    (0x33373c, 0.90, 0.0, None, 0.0, False),
}


def hex_to_srgb01(h):
    return ((h >> 16 & 255) / 255.0, (h >> 8 & 255) / 255.0, (h & 255) / 255.0)


def srgb_to_lin(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def P(x, y, z):
    return (float(x), float(-z), float(y))


def vadd(a, b): return (a[0] + b[0], a[1] + b[1], a[2] + b[2])
def vsub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def vscale(a, s): return (a[0] * s, a[1] * s, a[2] * s)
def vdot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
def vcross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def vlen(a): return math.sqrt(vdot(a, a))
def vnorm(a):
    l = vlen(a)
    return (0.0, 1.0, 0.0) if l < 1e-12 else (a[0] / l, a[1] / l, a[2] / l)
def lerp(a, b, t): return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


def rounded_tri_ring(r, n=36):
    # Rounded triangular cross-section (Shanghai Tower family): soft 3-lobed curve
    pts = []
    for i in range(n):
        t = 2.0 * math.pi * i / n
        rr = r * (0.90 + 0.11 * math.cos(3.0 * t))
        pts.append((rr * math.cos(t), rr * math.sin(t)))
    return pts


def circle_ring(rx, rz, n=32, phase=0.0):
    return [(rx * math.cos(phase + 2 * math.pi * i / n), rz * math.sin(phase + 2 * math.pi * i / n)) for i in range(n)]


def box_ring(hx, hz, chamfer=0.0):
    # Rectangular outline with optional 45-degree corner chamfer (eight-point polygon)
    if chamfer <= 0:
        return [(-hx, -hz), (hx, -hz), (hx, hz), (-hx, hz)]
    c = min(chamfer, hx * 0.8, hz * 0.8)
    return [(-hx + c, -hz), (hx - c, -hz), (hx, -hz + c), (hx, hz - c),
            (hx - c, hz), (-hx + c, hz), (-hx, hz - c), (-hx, -hz + c)]


def ring2world(cx, cz, ring2d, y):
    # ring2d entries are (lx, lz) in engine local coordinates
    return [(cx + p[0], y, cz + p[1]) for p in ring2d]


def shoelace_area_xz(pts):
    a = 0.0
    n = len(pts)
    for i in range(n):
        x1, _, z1 = pts[i]
        x2, _, z2 = pts[(i + 1) % n]
        a += x1 * z2 - x2 * z1
    return a * 0.5


def ear_clip_indices(poly_xz):
    # Simple O(n^2) ear clipping for convex or mildly concave planar polygons (n < 128).
    n = len(poly_xz)
    idx = list(range(n))
    tris = []
    guard = 0
    while len(idx) > 3 and guard < n * n:
        guard += 1
        m = len(idx)
        found = False
        for k in range(m):
            i0, i1, i2 = idx[(k - 1) % m], idx[k], idx[(k + 1) % m]
            ax, az = poly_xz[i0]
            bx, bz = poly_xz[i1]
            cx, cz = poly_xz[i2]
            cr = (bx - ax) * (cz - az) - (bz - az) * (cx - ax)
            # Accept convex ear for either winding
            if abs(cr) < 1e-8:
                continue
            inside = False
            for j in idx:
                if j in (i0, i1, i2):
                    continue
                px, pz = poly_xz[j]
                # barycentric test against triangle (i0, i1, i2)
                den = (bz - cz) * (ax - cx) + (cx - bx) * (az - cz)
                if abs(den) < 1e-10:
                    continue
                l1 = ((bz - cz) * (px - cx) + (cx - bx) * (pz - cz)) / den
                l2 = ((cz - az) * (px - cx) + (ax - cx) * (pz - cz)) / den
                l3 = 1.0 - l1 - l2
                if l1 >= -1e-6 and l2 >= -1e-6 and l3 >= -1e-6:
                    inside = True
                    break
            if inside:
                continue
            tris.append((i0, i1, i2))
            idx.pop(k)
            found = True
            break
        if not found:
            break
    if len(idx) == 3:
        tris.append((idx[0], idx[1], idx[2]))
    elif len(idx) > 3:
        for k in range(1, len(idx) - 1):
            tris.append((idx[0], idx[k], idx[k + 1]))
    return tris


class MeshBuilder:
    def __init__(self, name):
        self.name = name
        self.mats = []        # ordered unique material names
        self._mat_idx = {}
        self.verts = []       # engine-local (x, y, z) positions
        self._vmap = {}       # (posRounded, smoothGroup) -> vertex index
        self.faces = []       # triples of vertex indices
        self.uvs = []         # per-corner (u, v), parallel to flattened face corner list
        self.f_uvs = []       # per-face 3 uv tuples
        self.f_mat = []       # material index per face
        self.f_smooth = []    # smooth flag per face

    def mi(self, mat):
        if mat not in self._mat_idx:
            self._mat_idx[mat] = len(self.mats)
            self.mats.append(mat)
        return self._mat_idx[mat]

    def vid(self, p, group):
        key = (round(p[0], 4), round(p[1], 4), round(p[2], 4), group)
        v = self._vmap.get(key)
        if v is None:
            v = len(self.verts)
            self.verts.append((float(p[0]), float(p[1]), float(p[2])))
            self._vmap[key] = v
        return v

    def tri(self, a, b, c, mat, hint, uv0=None, uv1=None, uv2=None, group=0):
        n = vcross(vsub(b, a), vsub(c, a))
        flip = vdot(n, hint) < 0
        if flip:
            b, c = c, b
            uv1, uv2 = uv2, uv1
        ia = self.vid(a, group)
        ib = self.vid(b, group)
        ic = self.vid(c, group)
        self.faces.append((ia, ib, ic))
        self.f_mat.append(self.mi(mat))
        self.f_smooth.append(group > 0)
        if uv0 is None:
            # Generic projection fallback (world-scale metres scaled by 1/16)
            uv0 = (a[0] / 16.0, a[1] / 16.0 + a[2] / 16.0)
            uv1 = (b[0] / 16.0, b[1] / 16.0 + b[2] / 16.0)
            uv2 = (c[0] / 16.0, c[1] / 16.0 + c[2] / 16.0)
        self.f_uvs.append((uv0, uv1, uv2))

    def quad(self, a, b, c, d, mat, hint, uvs=None, group=0):
        # a,b,c,d in perimeter order (hint decides orientation)
        if uvs is None:
            uvs = [(0, 0), (1, 0), (1, 1), (0, 1)]
        self.tri(a, b, c, mat, hint, uvs[0], uvs[1], uvs[2], group)
        self.tri(a, c, d, mat, hint, uvs[0], uvs[2], uvs[3], group)

    def to_object(self, scene=None, collection=None):
        name = self.name
        mesh = bpy.data.meshes.new(name + "_mesh")
        # Convert each engine-local vertex through P() into Blender world (pure rotation)
        bverts = [P(v[0], v[1], v[2]) for v in self.verts]
        mesh.from_pydata(bverts, [], self.faces)
        assert len(mesh.polygons) == len(self.faces), (len(mesh.polygons), len(self.faces))

        for mname in self.mats:
            mesh.materials.append(make_material(mname))

        uvlayer = mesh.uv_layers.new(name='UVMap')
        for i, poly in enumerate(mesh.polygons):
            poly.material_index = self.f_mat[i]
            poly.use_smooth = self.f_smooth[i]
            fuv = self.f_uvs[i]
            nloops = len(poly.loop_indices)
            for k in range(min(3, nloops)):
                uvlayer.data[poly.loop_indices[k]].uv = fuv[k]

        mesh.update()
        obj = bpy.data.objects.new(name, mesh)
        if collection is not None:
            collection.objects.link(obj)
        else:
            (scene or bpy.context.scene).collection.objects.link(obj)
        return obj


_mat_cache = {}


def make_material(mname):
    if mname in _mat_cache:
        return _mat_cache[mname]
    d = MAT_DEFS.get(mname, (0xcccccc, 0.7, 0.0, None, 0.0, False))
    rgb_s = hex_to_srgb01(d[0])
    rgb_lin = tuple(srgb_to_lin(c) for c in rgb_s)
    mat = bpy.data.materials.new(mname)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    if bsdf is not None:
        bsdf.inputs["Base Color"].default_value = (rgb_lin[0], rgb_lin[1], rgb_lin[2], 1.0)
        bsdf.inputs["Roughness"].default_value = d[1]
        bsdf.inputs["Metallic"].default_value = d[2]
        if d[3] is not None and "Emission Color" in bsdf.inputs:
            er, eg, eb = d[3]
            bsdf.inputs["Emission Color"].default_value = (er, eg, eb, 1.0)
            bsdf.inputs["Emission Strength"].default_value = d[4]
        if "Coat Weight" in bsdf.inputs and ('glass' in mname):
            bsdf.inputs["Coat Weight"].default_value = 0.5
    mat.diffuse_color = (rgb_s[0], rgb_s[1], rgb_s[2], 1.0)
    _mat_cache[mname] = mat
    return mat


# ---------------------------------------------------------------- primitives


def loft(mb, rings, mat, period_v=16.0, period_u=12.0, cap_top=True, cap_bottom=True, smooth_sides=False):
    """Loft a stack of closed 3D rings [(x,y,z), ...] (all same length, ordered around).
    UVs on side faces use cumulative perimeter length / period_u and y / period_v."""
    if len(rings) < 2:
        return
    n = len(rings[0])
    for k in range(len(rings) - 1):
        r0 = rings[k]
        r1 = rings[k + 1]
        u_acc = 0.0
        cx = sum(p[0] for p in r0) / n
        cz = sum(p[2] for p in r0) / n
        for i in range(n):
            j = (i + 1) % n
            a0, a1 = r0[i], r0[j]
            b0, b1 = r1[i], r1[j]
            seg_len = math.hypot(a1[0] - a0[0], a1[2] - a0[2])
            # Outward hint in horizontal direction from ring center (correct for convex & star-shaped rings)
            mid_x = 0.25 * (a0[0] + a1[0] + b0[0] + b1[0])
            mid_z = 0.25 * (a0[2] + a1[2] + b0[2] + b1[2])
            hint = (mid_x - cx, 0.0, mid_z - cz)
            if abs(hint[0]) + abs(hint[2]) < 1e-6:
                hint = (1.0, 0.0, 0.0)
            u0 = u_acc / period_u
            u1 = (u_acc + seg_len) / period_u
            v0 = a0[1] / period_v
            v1 = b0[1] / period_v
            mb.quad(a0, a1, b1, b0, mat, hint,
                    [(u0, v0), (u1, v0), (u1, v1), (u0, v1)], group=(k * 1000 + 10) if smooth_sides else 0)
            u_acc += seg_len

    # Top cap
    if cap_top:
        top = rings[-1]
        cy = top[0][1]
        cpt = (sum(p[0] for p in top) / n, cy, sum(p[2] for p in top) / n)
        tris = ear_clip_indices([(p[0], p[2]) for p in top])
        for (i0, i1, i2) in tris:
            a, b, c = top[i0], top[i1], top[i2]
            mb.tri(a, b, c, mat, (0.0, 1.0, 0.0),
                   (a[0] * 0.04, a[2] * 0.04), (b[0] * 0.04, b[2] * 0.04), (c[0] * 0.04, c[2] * 0.04))
    if cap_bottom:
        bot = rings[0]
        tris = ear_clip_indices([(p[0], p[2]) for p in bot])
        for (i0, i1, i2) in tris:
            a, b, c = bot[i0], bot[i1], bot[i2]
            mb.tri(a, b, c, mat, (0.0, -1.0, 0.0))


def prism(mb, cx, cz, ring2d, y0, y1, mat, period_v=16.0, period_u=12.0, cap_top=True, cap_bottom=False, group=0):
    ring = [(cx + p[0], cz + p[1]) for p in ring2d]
    r0 = [(p[0], y0, p[1]) for p in ring]
    r1 = [(p[0], y1, p[1]) for p in ring]
    loft(mb, [r0, r1], mat, period_v, period_u, cap_top=cap_top, cap_bottom=cap_bottom, smooth_sides=(group > 0))


def box(mb, cx, cy, cz, sx, sy, sz, mat, yaw=0.0, period_v=16.0, period_u=12.0, group=0):
    """Box centered at (cx, cy, cz) with full sizes (sx, sy, sz), rotated by yaw around Y.
    Local +X maps to (cos yaw, 0, -sin yaw), local +Z maps to (sin yaw, 0, cos yaw)."""
    c = math.cos(yaw)
    s = math.sin(yaw)

    def tr(lx, ly, lz):
        return (cx + lx * c + lz * s, cy + ly, cz - lx * s + lz * c)

    hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5
    r2 = box_ring(hx, hz, 0.0)
    # Ring order in local (lx,lz) -> compute world bottom/top rings
    ring_bot = [tr(x, -hy, z) for (x, z) in r2]
    ring_top = [tr(x, hy, z) for (x, z) in r2]
    # Use explicit face quads via loft (handles orientation via outward hint)
    loft(mb, [ring_bot, ring_top], mat, period_v, period_u, cap_top=True, cap_bottom=False, smooth_sides=(group > 0))


def cyl(mb, cx, y0, cz, r0, r1, y1, sides, mat, group=10, cap_top=True, cap_bottom=True):
    r_a = circle_ring(r0, r0, sides)
    r_b = circle_ring(r1, r1, sides)
    rings = [[(cx + p[0], y0, cz + p[1]) for p in r_a], [(cx + p[0], y1, cz + p[1]) for p in r_b]]
    loft(mb, rings, mat, 20.0, 20.0, cap_top=cap_top, cap_bottom=cap_bottom, smooth_sides=(group > 0))


def sphere(mb, cx, cy, cz, rx, ry, rz, mat, lat=16, lon=28, group=7):
    # Smooth UV sphere with per-band smooth group and cap hard groups at poles
    for j in range(lat):
        th0 = math.pi * j / lat
        th1 = math.pi * (j + 1) / lat
        for i in range(lon):
            ph0 = 2 * math.pi * i / lon
            ph1 = 2 * math.pi * (i + 1) / lon

            def sp(th, ph):
                return (cx + rx * math.sin(th) * math.cos(ph), cy + ry * math.cos(th), cz + rz * math.sin(th) * math.sin(ph))

            p00, p01 = sp(th0, ph0), sp(th0, ph1)
            p10, p11 = sp(th1, ph0), sp(th1, ph1)
            mid_th, mid_ph = 0.5 * (th0 + th1), 0.5 * (ph0 + ph1)
            hint = (math.sin(mid_th) * math.cos(mid_ph) / max(rx, 1e-3), math.cos(mid_th) / max(ry, 1e-3), math.sin(mid_th) * math.sin(mid_ph) / max(rz, 1e-3))
            grp = group  # shared smoothing group across all bands for continuous spherical normals
            if j == 0:
                mb.tri(p00, p11, p10, mat, hint, group=grp)
            elif j == lat - 1:
                mb.tri(p00, p01, p10, mat, hint, group=grp)
            else:
                uvs = [(i / lon, j / lat), ((i + 1) / lon, j / lat), ((i + 1) / lon, (j + 1) / lat), (i / lon, (j + 1) / lat)]
                mb.quad(p00, p01, p11, p10, mat, hint, uvs, group=grp)


def beam(mb, p0, p1, radius, mat, sides=6, group=30):
    """Structural beam / cable / steel truss member between two 3D points."""
    d = vnorm(vsub(p1, p0))
    ref = (0.0, 1.0, 0.0) if abs(d[1]) < 0.9 else (1.0, 0.0, 0.0)
    u = vnorm(vcross(d, ref))
    v = vnorm(vcross(d, u))
    ring0, ring1 = [], []
    for i in range(sides):
        a = 2 * math.pi * i / sides
        off = vadd(vscale(u, math.cos(a) * radius), vscale(v, math.sin(a) * radius))
        ring0.append(vadd(p0, off))
        ring1.append(vadd(p1, off))
    loft(mb, [ring0, ring1], mat, 10.0, 10.0, cap_top=True, cap_bottom=False, smooth_sides=True)


def curved_roof(mb, cx, cz, half_x, half_z, eave_y, rise, corner_lift, mat, ridge_axis='z', overhang=2.4, thick=0.45, steps=8):
    """Chinese hip-and-gable (歇山/重檐) curved roof with sagging pitch (举折) and upturned corners (飞檐).
    Roof overhangs the wall footprint by `overhang` metres. Ridge runs along local `ridge_axis` ('z' or 'x').
    Modelled as 4 sloping curved roof surfaces + underside soffit, so from street level you see eave depth.
    """
    # Parameterize along ridge u in [-1,1] and slope s in [0,1] (0 at ridge, 1 at eave)
    # For ridge along z: ridge runs along z with half-length rz_len; hips converge toward x ends.
    ex = half_x + overhang
    ez = half_z + overhang
    if ridge_axis == 'z':
        # Ridge runs along Z, eaves on +-X sides slope down, hip ends on +-Z
        # Long eave strips on x = -ex .. 0 and 0 .. +ex
        for side in (-1.0, 1.0):
            for j in range(steps):
                t0 = j / steps
                t1 = (j + 1) / steps
                # At parameter t (0 ridge -> 1 eave): x extent and z half-length expand to hip corners
                def pt(side_s, t, zfrac):
                    x = side_s * ex * t
                    z = zfrac * (half_z * 0.42 + (ez - half_z * 0.42) * t)
                    sag = (1.0 - t) ** 0.78  # concave roof curve: steep near ridge, flattening to eave
                    y = eave_y + rise * ((1.0 - t) ** 1.55)  # 举折: steep at ridge, flattening toward eave
                    # corner lift increases near lateral corners zfrac=+-1 and eave t=1
                    lift = corner_lift * (abs(zfrac) ** 3.2) * (t ** 2.2)
                    return (cx + x, y + lift, cz + z)

                for k in range(8):
                    zf0 = -1.0 + 2.0 * k / 8.0
                    zf1 = -1.0 + 2.0 * (k + 1) / 8.0
                    a = pt(side, t0, zf0)
                    b = pt(side, t0, zf1)
                    c = pt(side, t1, zf1)
                    d = pt(side, t1, zf0)
                    hint = (side * 0.6, 1.0, 0.0)
                    mb.quad(a, b, c, d, mat, hint)
                    # underside soffit (offset down slightly)
                    a2 = (a[0], a[1] - thick, a[2])
                    b2 = (b[0], b[1] - thick, b[2])
                    c2 = (c[0], c[1] - thick, c[2])
                    d2 = (d[0], d[1] - thick, d[2])
                    mb.quad(a2, b2, c2, d2, 'lm-tile' if mat == 'lm-gold' else mat, (0.0, -1.0, 0.0))
        # Main ridge beam (正脊) and end ornaments (鸱吻)
        ridge_half = half_z * 0.42 + (ez - half_z * 0.42) * 0.02
        beam(mb, (cx, eave_y + rise + 0.4, cz - ridge_half), (cx, eave_y + rise + 0.4, cz + ridge_half), 0.55, mat, sides=6)
        for zsign in (-1.0, 1.0):
            beam(mb, (cx, eave_y + rise + 0.2, cz + zsign * (ridge_half - 0.4)),
                 (cx, eave_y + rise + 2.4, cz + zsign * (ridge_half + 0.7)), 0.55, mat, sides=6)
    else:
        # Ridge along X (symmetric swap of x/z roles)
        for side in (-1.0, 1.0):
            for j in range(steps):
                t0 = j / steps
                t1 = (j + 1) / steps

                def pt2(side_s, t, xfrac):
                    z = side_s * ez * t
                    x = xfrac * (half_x * 0.42 + (ex - half_x * 0.42) * t)
                    y = eave_y + rise * ((1.0 - t) ** 1.55) + corner_lift * (abs(xfrac) ** 3.2) * (t ** 2.2)
                    return (cx + x, y, cz + z)

                for k in range(8):
                    xf0 = -1.0 + 2.0 * k / 8.0
                    xf1 = -1.0 + 2.0 * (k + 1) / 8.0
                    a = pt2(side, t0, xf0)
                    b = pt2(side, t0, xf1)
                    c = pt2(side, t1, xf1)
                    d = pt2(side, t1, xf0)
                    hint = (0.0, 1.0, side * 0.6)
                    mb.quad(a, b, c, d, mat, hint)
                    a2 = (a[0], a[1] - thick, a[2])
                    b2 = (b[0], b[1] - thick, b[2])
                    c2 = (c[0], c[1] - thick, c[2])
                    d2 = (d[0], d[1] - thick, d[2])
                    mb.quad(a2, b2, c2, d2, 'lm-tile' if mat == 'lm-gold' else mat, (0.0, -1.0, 0.0))
        beam(mb, (cx - half_x * 0.42, eave_y + rise + 0.4, cz), (cx + half_x * 0.42, eave_y + rise + 0.4, cz), 0.55, mat, sides=6)


def pyramid_roof(mb, cx, cz, hx, hz, y0, y_top, mat):
    """Four-sided pyramidal roof (尖顶) with slightly concave edges optional."""
    corners = [(cx - hx, y0, cz - hz), (cx + hx, y0, cz - hz), (cx + hx, y0, cz + hz), (cx - hx, y0, cz + hz)]
    apex = (cx, y_top, cz)
    for i in range(4):
        a, b = corners[i], corners[(i + 1) % 4]
        mx, mz = (a[0] + b[0]) * 0.5 - cx, (a[2] + b[2]) * 0.5 - cz
        mb.tri(a, b, apex, mat, (mx, y_top - y0, mz))
    # Eave soffit cap
    for i in range(4):
        a, b = corners[i], corners[(i + 1) % 4]
        mb.tri((cx, y0, cz), a, b, mat, (0.0, -1.0, 0.0))


def ring_box(mb, cx, cz, y0, y1, outer_r, inner_r, sides, mat):
    """Ring wall / parapet band (e.g., crown ring, colonnade ring, observation gallery)."""
    for i in range(sides):
        t0 = 2 * math.pi * i / sides
        t1 = 2 * math.pi * (i + 1) / sides
        o0 = (cx + math.cos(t0) * outer_r, y0, cz + math.sin(t0) * outer_r)
        o1 = (cx + math.cos(t1) * outer_r, y0, cz + math.sin(t1) * outer_r)
        o0t = (o0[0], y1, o0[2])
        o1t = (o1[0], y1, o1[2])
        i0 = (cx + math.cos(t0) * inner_r, y0, cz + math.sin(t0) * inner_r)
        i1 = (cx + math.cos(t1) * inner_r, y0, cz + math.sin(t1) * inner_r)
        i0t = (i0[0], y1, i0[2])
        i1t = (i1[0], y1, i1[2])
        mb.quad(o0, o1, o1t, o0t, mat, (o0[0] - cx, 0, o0[2] - cz), group=60)
        mb.quad(i0, i1, i1t, i0t, mat, (cx - i0[0], 0, cz - i0[2]), group=60)
        mb.quad(o0t, o1t, i1t, i0t, mat, (0, 1, 0))
