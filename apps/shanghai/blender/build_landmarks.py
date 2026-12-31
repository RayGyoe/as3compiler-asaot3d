# build_landmarks.py -- parametric Blender builders for the 15 Shanghai landmarks.
#
# Run via:
#   blender.exe --background --factory-startup --python build_landmarks.py -- \
#       --out-glb <dir> --manifest <dir>/manifest.json
#
# Outputs pure GLB per landmark (no Draco / meshopt), engine local coordinates baked into
# vertex positions (via P() in sh_models), plus manifest.json with canonical bounding spans.

import bpy
import json
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

from sh_models import (
    MeshBuilder, P, MAT_DEFS, circle_ring, box_ring, rounded_tri_ring,
    loft, prism, box, cyl, sphere, beam, curved_roof, pyramid_roof, ring_box,
    lerp, vadd
)


def poly_eave(mb, sides, cx, cz, r_in, r_out, y_top, y_eave, lift, mat, thickness=0.45, phase=math.pi / 8):
    """Polygonal upturned Chinese eave skirt (八角/六角攒尖檐或重檐下层檐口)."""
    for i in range(sides):
        # Subdivide each sector into 4 along perimeter so curve is smooth and corners lift precisely
        for sub in range(4):
            f0 = (i + sub / 4.0) / sides
            f1 = (i + (sub + 1) / 4.0) / sides
            a0 = 2 * math.pi * f0 + phase
            a1 = 2 * math.pi * f1 + phase

            def pt(r, y, ang, corner_k):
                # corner_k peaks at sector vertices (frac = 0 or 1)
                return (cx + r * math.cos(ang), y, cz + r * math.sin(ang))

            # Inner points (r_in) and outer points (r_out) at fractional sector angles
            s0 = sub / 4.0
            s1 = (sub + 1) / 4.0
            corner0 = (abs(s0 - 0.5) * 2.0) ** 3.0
            corner1 = (abs(s1 - 0.5) * 2.0) ** 3.0
            p_in0 = (cx + r_in * math.cos(a0), y_top, cz + r_in * math.sin(a0))
            p_in1 = (cx + r_in * math.cos(a1), y_top, cz + r_in * math.sin(a1))
            p_out0 = (cx + r_out * math.cos(a0), y_eave + lift * corner0, cz + r_out * math.sin(a0))
            p_out1 = (cx + r_out * math.cos(a1), y_eave + lift * corner1, cz + r_out * math.sin(a1))
            mx = math.cos(0.5 * (a0 + a1))
            mz = math.sin(0.5 * (a0 + a1))
            mb.quad(p_in0, p_in1, p_out1, p_out0, mat, (mx * 0.5, 1.0, mz * 0.5))
            # Underside soffit so eaves read from street level (FrontSide safe)
            q_in0 = (p_in0[0], p_in0[1] - thickness, p_in0[2])
            q_in1 = (p_in1[0], p_in1[1] - thickness, p_in1[2])
            q_out0 = (p_out0[0], p_out0[1] - thickness, p_out0[2])
            q_out1 = (p_out1[0], p_out1[1] - thickness, p_out1[2])
            mb.quad(q_in0, q_in1, q_out1, q_out0, 'lm-tile', (0.0, -1.0, 0.0))
    # Top ring cap fan around r_in
    ring_in = [(cx + r_in * math.cos(2 * math.pi * i / (sides * 4) + phase), y_top,
                cz + r_in * math.sin(2 * math.pi * i / (sides * 4) + phase)) for i in range(sides * 4)]
    center = (cx, y_top, cz)
    for i in range(len(ring_in)):
        mb.tri(center, ring_in[i], ring_in[(i + 1) % len(ring_in)], mat, (0, 1, 0))


def tower_shanghai_tower():
    mb = MeshBuilder('shanghai_tower')
    H = 632.0
    base_r = 39.0
    zones = 9
    zone_h = (H - 18.0) / zones
    base_ring = rounded_tri_ring(1.0, 36)
    rings = []
    n_levels = 72
    for lv in range(n_levels + 1):
        y = 2.0 + (H - 14.0 - 2.0) * lv / n_levels
        frac = (y - 2.0) / (H - 16.0)
        # Zone setbacks: radius steps inward slightly at each of 9 zones + continuous taper
        z_idx = min(zones - 1, int(y / zone_h))
        setback = 1.0 - z_idx * 0.026 - frac * 0.20
        r = base_r * max(0.56, setback)
        phi = math.radians(120.0) * (y / H)  # iconic 120-degree twist
        c, s = math.cos(phi), math.sin(phi)
        ring = []
        for (lx, lz) in base_ring:
            rx, rz = lx * r, lz * r
            wx = rx * c - rz * s
            wz = rx * s + rz * c
            ring.append((wx, y, wz))
        rings.append(ring)
    loft(mb, rings, 'glass-silver', period_v=16.0, period_u=12.0, cap_top=False, cap_bottom=False, smooth_sides=False)
    # 3 helical silver mega-fins along the lobe ridges make the 120-degree twist unmistakable
    for li in (0, 12, 24):
        for lv in range(0, n_levels - 2, 2):
            pa = rings[lv][li]
            pb = rings[lv + 2][li]
            a = (pa[0] * 1.012, pa[1], pa[2] * 1.012)
            b = (pb[0] * 1.012, pb[1], pb[2] * 1.012)
            beam(mb, a, b, 0.62, 'lm-silver', sides=4, group=0)

    # Silver zone divisional rings + crown lattice
    for zi in range(1, zones + 1):
        y = zi * zone_h + 1.0
        frac = (y - 2.0) / (H - 16.0)
        setback = 1.0 - min(zones - 1, zi) * 0.026 - frac * 0.20
        r = base_r * max(0.56, setback) * 1.015 + 0.4
        phi = math.radians(120.0) * (y / H)
        c, s = math.cos(phi), math.sin(phi)
        inner = []
        outer = []
        for (lx, lz) in base_ring:
            rx, rz = lx * r * 0.96, lz * r * 0.96
            ox, oz = lx * r * 1.035, lz * r * 1.035
            inner.append((rx * c - rz * s, y, rx * s + rz * c))
            outer.append((ox * c - oz * s, y + 1.8, ox * s + oz * c))
        for i in range(len(base_ring)):
            j = (i + 1) % len(base_ring)
            mx = outer[i][0]
            mz = outer[i][2]
            mb.quad(inner[i], inner[j], outer[j], outer[i], 'lm-silver', (mx, 0.3, mz))

    # Crown above 618 m: silver lantern tiers + glowing parapet band + spire to 632
    top = rings[-1]
    r_top = 24.0
    crown_rings = []
    for (y, rr) in [(H - 14.0, 22.0), (H - 6.0, 23.5), (H - 2.0, 21.0)]:
        phi = math.radians(120.0)
        c, s = math.cos(phi), math.sin(phi)
        crown_rings.append([(lx * rr * c - lz * rr * s, y, lx * rr * s + lz * rr * c) for (lx, lz) in base_ring])
    loft(mb, crown_rings, 'lm-silver', 10.0, 10.0, cap_top=True, cap_bottom=False)
    ring_box(mb, 0, 0, H - 7.5, H - 5.8, 23.8, 22.5, 36, 'lm-crown')
    cyl(mb, 0, H - 3.0, 0, 2.2, 0.4, H + 4.0, 10, 'lm-silver')
    return mb, {'scaleMode': 'tower'}


def tower_swfc():
    mb = MeshBuilder('swfc')
    # Square tower tapering inward toward top; canonical 58 x 58 m base
    # Aperture (开瓶器) open through along local X: y in [396, 456], z in [-22, +22]
    H0 = 370.0
    rings = []
    for (y, hx, hz) in [(0, 29.5, 29.5), (180, 27.2, 27.2), (370, 24.8, 24.8)]:
        r = box_ring(hx, hz, 3.4)
        rings.append([(p[0], y, p[1]) for p in r])
    loft(mb, rings, 'glass-silver', period_v=15.2, period_u=11.4, cap_top=True, cap_bottom=False)
    # Four continuous silver corner mega-columns framing the shaft from 0 to 492
    for sx in (-1, 1):
        for sz in (-1, 1):
            beam(mb, (sx * 28.4, 0.0, sz * 28.4), (sx * 27.0, 370.0, sz * 27.0), 1.35, 'lm-silver', sides=4, group=0)
            beam(mb, (sx * 26.8, 370.0, sz * 26.8), (sx * 22.2, 492.0, sz * 22.2), 1.35, 'lm-silver', sides=4, group=0)
    box(mb, 0, 370.2, 0, 50.2, 1.8, 50.2, 'lm-silver')

    # Lower diagonal megastructure braces (subtle silver cross strips on +-Z faces)
    for zsign in (-1.0, 1.0):
        zz = zsign * 29.6
        beam(mb, (-24, 10, zz), (22, 170, zsign * 27.5), 0.55, 'lm-silver', sides=4)
        beam(mb, (24, 10, zz), (-22, 170, zsign * 27.5), 0.55, 'lm-silver', sides=4)
        beam(mb, (-22, 172, zsign * 27.4), (20, 360, zsign * 25.0), 0.55, 'lm-silver', sides=4)
        beam(mb, (22, 172, zsign * 27.4), (-20, 360, zsign * 25.0), 0.55, 'lm-silver', sides=4)

    # Upper body around wind tunnel opening: 4 corner columns + bottom sill band + top crown lintel
    # Outer taper continues from hx=24.8 at 370 to hx=23.0 at 492
    def hx_at(y):
        return 24.8 - (y - 370.0) / (492.0 - 370.0) * 1.8

    # Bottom sill solid block 370..394 (below opening)
    box(mb, 0, 382.0, 0, 49.0, 24.0, 47.0, 'glass-silver', period_v=15.2, period_u=11.4)
    # Top crown solid band 458..492
    box(mb, 0, 475.0, 0, 46.8, 34.0, 45.2, 'glass-silver', period_v=15.2, period_u=11.4)
    box(mb, 0, 492.5, 0, 47.4, 1.4, 45.8, 'lm-silver')

    # Side piers flanking opening on +-Z sides (y = 394..458), thickness in Z from |z|=22.5 to outer hx
    for yseg0, yseg1 in [(394.0, 426.0), (426.0, 458.0)]:
        ym = 0.5 * (yseg0 + yseg1)
        h = yseg1 - yseg0
        hxm = hx_at(ym)
        z_in = 22.2
        z_out = hxm - 0.4
        zc = 0.5 * (z_in + z_out)
        zt = z_out - z_in
        for zsign in (-1.0, 1.0):
            box(mb, 0, ym, zsign * zc, hxm * 2.0 - 0.4, h, zt, 'glass-silver', period_v=15.2, period_u=11.4)
            # Structural diagonal brace on outer side face of pier
            box(mb, hxm - 0.2, ym, zsign * zc, 0.9, h, zt * 0.35, 'lm-silver')
            box(mb, -hxm + 0.2, ym, zsign * zc, 0.9, h, zt * 0.35, 'lm-silver')

    # Opening inner reveal frames (silver rim around aperture opening on +-X faces)
    for xsign in (-1.0, 1.0):
        xf = xsign * (hx_at(426) - 0.1)
        # Vertical aperture jambs
        beam(mb, (xf, 394.0, -22.4), (xf, 458.0, -22.4), 0.55, 'lm-silver', sides=4)
        beam(mb, (xf, 394.0, 22.4), (xf, 458.0, 22.4), 0.55, 'lm-silver', sides=4)
        beam(mb, (xf, 394.0, -22.4), (xf, 394.0, 22.4), 0.55, 'lm-silver', sides=4)
        beam(mb, (xf, 458.0, -22.4), (xf, 458.0, 22.4), 0.55, 'lm-silver', sides=4)
    return mb, {'scaleMode': 'building'}


def tower_jinmao():
    mb = MeshBuilder('jinmao')
    # Pagoda-form stepped tower: 13 tiers tapering upward with protruding silver eave slabs
    # Base podium
    box(mb, 0, 9.0, 0, 74, 18, 74, 'lm-stone', period_v=18.0, period_u=12.0)
    box(mb, 0, 20.0, 0, 66, 4, 66, 'bund-heritage', period_v=18.0, period_u=12.0)

    # 13 octagonal square tiers from y=24 to y=332
    n_tiers = 13
    y = 24.0
    for t in range(n_tiers):
        f = t / (n_tiers - 1)
        r = 34.0 * (1.0 - f) + 14.5 * f
        h = 23.0 - 9.0 * f
        # Chamfered square (octagonal) tower segment: glass band + corner stone piers
        r_ring = box_ring(r, r, r * 0.28)
        r_ring_top = box_ring(r * 0.985, r * 0.985, r * 0.28)
        rb = [(p[0], y, p[1]) for p in r_ring]
        rt = [(p[0], y + h - 1.2, p[1]) for p in r_ring_top]
        loft(mb, [rb, rt], 'glass-lm', period_v=12.0, period_u=8.4, cap_top=False, cap_bottom=False)
        # Protruding eave cornice slab with chamfered square outline
        rc0 = box_ring(r + 2.0, r + 2.0, r * 0.28)
        rc1 = box_ring(r * 0.99 + 1.8, r * 0.99 + 1.8, r * 0.28)
        e0 = [(p[0], y + h - 1.4, p[1]) for p in rc0]
        e1 = [(p[0], y + h, p[1]) for p in rc1]
        loft(mb, [e0, e1], 'lm-silver', 10, 10, cap_top=True, cap_bottom=False)
        # 8 corner stone ribs
        for k in range(8):
            ang = math.pi * 2.0 * k / 8.0 + math.pi / 8.0
            rr = r * 1.09
            beam(mb, (rr * math.cos(ang), y, rr * math.sin(ang)),
                 (rr * 0.98 * math.cos(ang), y + h - 1.4, rr * 0.98 * math.sin(ang)), 0.75, 'lm-stone', sides=4)
        y += h + 0.5

    # Upper pagoda lantern crown stages + spire to 420.5 m
    top_y = y
    stages = [(9.6, 14.0), (7.6, 12.0), (5.8, 11.0), (4.2, 10.0)]
    for (r, h) in stages:
        rr = box_ring(r, r, r * 0.25)
        rb = [(p[0], top_y, p[1]) for p in rr]
        rt = [(p[0], top_y + h, p[1]) for p in rr]
        loft(mb, [rb, rt], 'glass-lm', 10, 10, cap_top=False, cap_bottom=False)
        rc = box_ring(r + 1.4, r + 1.4, r * 0.25)
        e0 = [(p[0], top_y + h - 0.8, p[1]) for p in rc]
        e1 = [(p[0], top_y + h + 0.6, p[1]) for p in rc]
        loft(mb, [e0, e1], 'lm-gold', 10, 10, cap_top=True, cap_bottom=False)
        top_y += h + 0.8

    # Remaining height up to 420.5 is the spire
    rem = max(18.0, 420.5 - top_y)
    cyl(mb, 0, top_y, 0, 4.2, 2.2, top_y + rem * 0.45, 8, 'lm-silver')
    cyl(mb, 0, top_y + rem * 0.45, 0, 2.2, 0.35, 420.5, 8, 'lm-silver')
    ring_box(mb, 0, 0, top_y + rem * 0.43, top_y + rem * 0.46, 3.6, 1.8, 16, 'lm-crown')
    return mb, {'scaleMode': 'tower'}


def tower_oriental_pearl():
    mb = MeshBuilder('oriental_pearl')
    # Base podium ring
    cyl(mb, 0, 0, 0, 46, 42, 3.0, 32, 'lm-stone', group=0, cap_top=True)

    # Three inclined mega-columns from ground radius 44 to lower sphere bottom (r=18 at y=64)
    for k in range(3):
        ang = math.pi * 2 * k / 3 + math.pi / 6
        p_bot = (math.cos(ang) * 45.0, 2.0, math.sin(ang) * 45.0)
        p_top = (math.cos(ang) * 17.5, 67.0, math.sin(ang) * 17.5)
        beam(mb, p_bot, p_top, 4.6, 'lm-stone', sides=10, group=20 + k)
        # Secondary diagonal strut beside main column
        ang2 = ang + 0.13
        p_b2 = (math.cos(ang2) * 48.0, 2.0, math.sin(ang2) * 48.0)
        beam(mb, p_b2, (math.cos(ang) * 24.0, 50.0, math.sin(ang) * 24.0), 2.0, 'lm-silver', sides=8)

    # Lower sphere: center y=96, radius 26 (iconic pink/magenta sphere)
    sphere(mb, 0, 96, 0, 26.0, 25.5, 26.0, 'lm-pearl', lat=20, lon=36, group=50)
    ring_box(mb, 0, 0, 92.5, 99.5, 27.3, 24.0, 36, 'glass-lm')
    ring_box(mb, 0, 0, 91.5, 92.6, 27.8, 24.0, 36, 'lm-silver')
    ring_box(mb, 0, 0, 99.4, 100.5, 27.8, 24.0, 36, 'lm-silver')

    # Three vertical shafts from lower sphere top (y~118) to upper sphere bottom (y~262)
    for k in range(3):
        ang = math.pi * 2 * k / 3 + math.pi / 2
        x, z = math.cos(ang) * 10.5, math.sin(ang) * 10.5
        cyl(mb, x, 114.0, z, 5.2, 4.6, 268.0, 14, 'lm-stone', group=70 + k)
        # Vertical silver ribs on shafts
        for j in range(3):
            a2 = ang + j * 2.1
            beam(mb, (x + math.cos(a2) * 5.1, 118, z + math.sin(a2) * 5.1),
                 (x + math.cos(a2) * 4.6, 264, z + math.sin(a2) * 4.6), 0.35, 'lm-silver', sides=4)

    # Upper sphere: center y=285, radius 23
    sphere(mb, 0, 285, 0, 23.0, 22.6, 23.0, 'lm-pearl', lat=20, lon=36, group=80)
    ring_box(mb, 0, 0, 282.2, 287.8, 24.3, 21.5, 36, 'glass-lm')
    ring_box(mb, 0, 0, 281.2, 282.3, 24.8, 21.5, 36, 'lm-silver')
    ring_box(mb, 0, 0, 287.7, 288.8, 24.8, 21.5, 36, 'lm-silver')

    # Space capsule sphere at y=350 (r=8.5) + mast to 468
    sphere(mb, 0, 350, 0, 8.6, 8.4, 8.6, 'lm-pearl', lat=14, lon=24, group=90)
    ring_box(mb, 0, 0, 348.5, 351.5, 9.3, 8.0, 24, 'glass-lm')
    cyl(mb, 0, 306, 0, 4.2, 3.4, 343.0, 12, 'lm-stone', group=95)
    cyl(mb, 0, 357, 0, 3.2, 1.9, 405.0, 12, 'lm-silver', group=96)
    cyl(mb, 0, 405, 0, 1.9, 0.8, 448.0, 10, 'lm-silver', group=97)
    cyl(mb, 0, 448, 0, 0.8, 0.18, 468.0, 8, 'lm-silver', group=98)
    # Red aviation beacon at tip
    sphere(mb, 0, 467.5, 0, 0.9, 1.1, 0.9, 'lm-lantern', lat=6, lon=10, group=99)
    # Small antenna crossbars
    for yy in (382, 398, 416, 432):
        beam(mb, (-2.6, yy, 0), (2.6, yy, 0), 0.18, 'lm-silver', sides=4)
    return mb, {'scaleMode': 'tower'}


def bridge_waibaidu(spec):
    mb = MeshBuilder('waibaidu')
    L = float(spec.get('p1', 120.0))
    W = float(spec.get('p2', 22.0))
    truss_h = float(spec.get('p3', 13.5))
    halfL = L * 0.5

    # Deck slab (local y=0 is driving surface; placed at world y=5.4)
    box(mb, 0, -0.7, 0, L, 1.4, W, 'lm-asphalt')
    # Sidewalk curbs + railings
    for zsign in (-1.0, 1.0):
        box(mb, 0, 0.22, zsign * (W * 0.5 - 0.5), L, 0.45, 0.5, 'lm-stone')
        beam(mb, (-halfL, 1.25, zsign * (W * 0.5 - 0.3)), (halfL, 1.25, zsign * (W * 0.5 - 0.3)), 0.12, 'lm-steel', sides=4)

    # Two-span Parker truss with TWO peaks (at x = +-L/4) and valley over central pier (x=0)
    def top_y(x):
        ax = abs(x)
        u = ax / halfL  # 0 at center valley, 1 at end
        # Peaks at u=0.5 (x=+-L/4), valley u=0 slightly lower, ends u=1 slightly lower
        peak_pos = 0.52
        if u <= peak_pos:
            t = u / peak_pos
            return 9.2 + (truss_h - 9.2) * math.sin(t * math.pi * 0.5)
        else:
            t = (u - peak_pos) / (1.0 - peak_pos)
            return truss_h - (truss_h - 6.8) * (t ** 1.15)

    n_panels = 16
    xs = [-halfL + L * i / n_panels for i in range(n_panels + 1)]
    for zsign in (-1.0, 1.0):
        z = zsign * (W * 0.5 - 1.2)
        for i in range(n_panels + 1):
            x = xs[i]
            ty = top_y(x)
            # Vertical post
            beam(mb, (x, 0.6, z), (x, ty, z), 0.34, 'lm-steel', sides=4)
            # Lateral portal frame overhead connecting two trusses at every second panel
            if i % 2 == 0:
                beam(mb, (x, ty - 0.1, z), (x, ty - 0.1, -z), 0.28, 'lm-steel', sides=4)
                beam(mb, (x, ty - 1.8, z), (x, ty - 0.1, -z), 0.18, 'lm-steel', sides=4)
                beam(mb, (x, ty - 1.8, z), (x, ty - 0.1, -z) if z < 0 else (x, ty - 0.1, -z), 0.0, 'lm-steel', sides=3) if False else None
            # Diagonal web members
            if i < n_panels:
                nx = xs[i + 1]
                ny = top_y(nx)
                if i < n_panels / 2:
                    beam(mb, (x, 0.6, z), (nx, ny, z), 0.26, 'lm-steel', sides=4)
                else:
                    beam(mb, (x, ty, z), (nx, 0.6, z), 0.26, 'lm-steel', sides=4)
            if i < n_panels:
                nx = xs[i + 1]
                ny = top_y(nx)
                beam(mb, (x, 0.6, z), (nx, 0.6, z), 0.44, 'lm-steel', sides=4)  # bottom chord
                beam(mb, (x, ty, z), (nx, ny, z), 0.42, 'lm-steel', sides=4)    # top chord

    # Central river pier + two abutment piers (extend well below water since placed at y=5.4)
    box(mb, 0, -4.5, 0, 5.5, 8.0, W + 2.4, 'lm-stone-dark')
    for xend in (-halfL + 2.0, halfL - 2.0):
        box(mb, xend, -3.8, 0, 5.0, 7.0, W + 1.0, 'lm-stone')
    return mb, {'scaleMode': 'bridge', 'deckSurfaceLocalY': 0.0}


def bridge_nanpu(spec):
    mb = MeshBuilder('nanpu')
    L = float(spec.get('p1', 940.0))
    W = float(spec.get('p2', 30.5))
    py_h = float(spec.get('p3', 108.0))
    halfL = L * 0.5

    # Steel/concrete box girder (deck surface at local y=0, placed at world y=30)
    box(mb, 0, -1.35, 0, L, 2.7, W, 'lm-stone-dark')
    box(mb, 0, 0.05, 0, L, 0.12, W - 1.0, 'lm-asphalt')
    for zsign in (-1.0, 1.0):
        box(mb, 0, 0.55, zsign * (W * 0.5 - 0.25), L, 1.1, 0.45, 'lm-stone')  # parapet wall

    pylon_x = 211.0
    leg_z = W * 0.5 + 2.2
    for xside in (-1.0, 1.0):
        px = xside * pylon_x
        # Twin H-tower legs (tapering from base 6.5 m wide to top 4.5 m) from riverbed -34 to top py_h
        for zsign in (-1.0, 1.0):
            lz = zsign * leg_z
            loft(mb, [
                [(px + lx, -34.0, lz + lzz) for (lx, lzz) in box_ring(3.6, 3.6)],
                [(px + lx, 24.0, lz + lzz) for (lx, lzz) in box_ring(3.2, 3.2)],
                [(px + lx, py_h, lz + lzz) for (lx, lzz) in box_ring(2.4, 2.4)]
            ], 'lm-stone', 24.0, 16.0, cap_top=True, cap_bottom=False)
        # Under-deck cross strut (y=-6) and high portal beams (y=py_h-20 and cap at py_h-2)
        box(mb, px, -6.0, 0, 5.2, 5.0, leg_z * 2.0, 'lm-stone')
        box(mb, px, py_h - 22.0, 0, 4.4, 5.5, leg_z * 2.0, 'lm-stone')
        box(mb, px, py_h - 2.0, 0, 5.0, 4.0, leg_z * 2.0 + 1.2, 'lm-silver')

        # Double cable planes fanning from tower to main span (inner side) and side span (outer side)
        n_cables = 11
        for zsign in (-1.0, 1.0):
            cz = zsign * (W * 0.5 - 0.7)
            for k in range(n_cables):
                f = k / (n_cables - 1)
                anchor_dy = py_h - 8.0 - f * (py_h - 44.0)  # top anchor near tower top, lower anchors lower
                reach = 18.0 + f * 178.0  # horizontal fan reach along deck from pylon
                # Inner (toward center 0) anchor
                x_in = px - xside * reach
                if abs(x_in) < halfL - 4:
                    beam(mb, (px, py_h - 6.0 - f * 12.0, cz), (x_in, 1.2, cz), 0.17, 'lm-cable', sides=4)
                # Outer (away from center) side-span anchor
                x_out = px + xside * (reach * 0.85)
                if abs(x_out) < halfL - 4:
                    beam(mb, (px, py_h - 6.0 - f * 12.0, cz), (x_out, 1.2, cz), 0.17, 'lm-cable', sides=4)

    # Approach viaduct piers (concrete bents under outer bridge sections)
    for px in (-420, -350, -280, 280, 350, 420):
        for zsign in (-1.0, 1.0):
            cyl(mb, px, -33.0, zsign * (W * 0.32), 2.2, 1.9, -2.6, 8, 'lm-stone-dark', group=0)
    return mb, {'scaleMode': 'bridge', 'deckSurfaceLocalY': 0.0}


def lm_bund_customs(spec):
    mb = MeshBuilder('bund_customs')
    # Local +X is river-facing front. Main building block front face at local x = +21.
    # Frontage Z ~ 56 m, depth X ~ 42 m, classical 3-part composition up to y=34, clock tower to 79.
    depth = 42.0
    front_x = 21.0
    half_f = 28.0  # half frontage along Z
    x_c = front_x - depth * 0.5

    # Granite plinth and rusticated ground storey
    box(mb, x_c, 0.8, 0, depth + 1.6, 1.6, half_f * 2 + 1.6, 'lm-stone-dark')
    box(mb, x_c, 5.8, 0, depth, 8.4, half_f * 2, 'bund-heritage', period_v=14.0, period_u=11.0)
    # Main 3-storey shaft (y=10..33)
    box(mb, x_c, 21.5, 0, depth - 0.8, 23.0, half_f * 2 - 1.0, 'bund-heritage', period_v=15.0, period_u=10.8)
    # Engaged giant pilasters along the river facade (front +X)
    for k in range(9):
        zz = -half_f + 4.0 + k * ((half_f * 2 - 8.0) / 8.0)
        box(mb, front_x + 0.2, 21.5, zz, 1.1, 23.0, 1.5, 'lm-white')
    # Horizontal belt cornices and grand crowning cornice + balustrade parapet
    box(mb, x_c, 10.0, 0, depth + 1.6, 0.9, half_f * 2 + 1.8, 'lm-white')
    box(mb, x_c, 33.6, 0, depth + 2.4, 1.4, half_f * 2 + 2.4, 'lm-white')
    box(mb, x_c, 35.0, 0, depth + 0.6, 1.4, half_f * 2 + 0.6, 'bund-heritage')
    # Balustrade posts along front parapet
    for k in range(22):
        zz = -half_f + 1.5 + k * (half_f * 2 - 3.0) / 21.0
        box(mb, front_x - 0.3, 36.1, zz, 0.7, 1.4, 0.7, 'lm-white')

    # Clock tower (钟楼): set slightly forward of building center, rises from y=34 to 79
    tx = 5.0
    tz = 0.0
    # Tower base transition block 34..41
    box(mb, tx, 37.8, tz, 20.5, 7.6, 20.5, 'bund-heritage', period_v=12, period_u=10)
    box(mb, tx, 41.4, tz, 22.0, 1.0, 22.0, 'lm-white')
    # Tower shaft 41.5..55
    box(mb, tx, 48.2, tz, 17.6, 13.6, 17.6, 'bund-heritage', period_v=12, period_u=10)
    for sx in (-1, 1):
        for sz in (-1, 1):
            box(mb, tx + sx * 8.4, 48.2, tz + sz * 8.4, 1.5, 13.6, 1.5, 'lm-white')
    # Clock stage 55..66 with corner columns and entablature
    box(mb, tx, 60.5, tz, 16.0, 11.0, 16.0, 'lm-stone')
    for sx in (-1, 1):
        for sz in (-1, 1):
            cyl(mb, tx + sx * 7.5, 55.0, tz + sz * 7.5, 0.95, 0.85, 66.0, 8, 'lm-white', group=0)
    box(mb, tx, 66.3, tz, 18.0, 1.3, 18.0, 'lm-white')

    # Four illuminated clock faces (on +-X and +-Z faces of clock stage at y=60.6)
    clock_faces = [
        ((1, 0, 0), (tx + 8.0, 60.6, tz)),
        ((-1, 0, 0), (tx - 8.0, 60.6, tz)),
        ((0, 0, 1), (tx, 60.6, tz + 8.0)),
        ((0, 0, -1), (tx, 60.6, tz - 8.0)),
    ]
    for (nx, ny, nz), center in clock_faces:
        # Disc polygon (12-gon) in plane perpendicular to (nx, 0, nz), radius 3.3 m
        ux, uz = -nz, nx
        # Solid capped disc beam protruding 0.28 m proud of the 8.0 m half-width wall
        beam(mb, (center[0] - nx * 0.45, center[1], center[2] - nz * 0.45),
             (center[0] + nx * 0.28, center[1], center[2] + nz * 0.28), 3.25, 'lm-crown', sides=20, group=0)
        # Dark clock hands placed 0.35 m outward of disc face so never occluded
        c0 = (center[0] + nx * 0.34, center[1], center[2] + nz * 0.34)
        beam(mb, c0, (c0[0] + ux * 1.1, c0[1] + 2.0, c0[2] + uz * 1.1), 0.16, 'dark-hands' if False else 'lm-tile', sides=4)
        beam(mb, c0, (c0[0] - ux * 1.5, c0[1] + 1.4, c0[2] - uz * 1.5), 0.14, 'lm-tile', sides=4)

    # Copper-green cupola (copper dome + lantern + spire) from y=66.8 up to 79
    loft(mb, [
        [(tx + x * 7.4, 66.8, tz + z * 7.4) for (x, z) in box_ring(1, 1, 0.3)],
        [(tx + x * 5.4, 72.0, tz + z * 5.4) for (x, z) in box_ring(1, 1, 0.3)],
    ], 'lm-bronze', cap_top=True, cap_bottom=False)
    pyramid_roof(mb, tx, tz, 5.2, 5.2, 72.0, 77.8, 'lm-bronze')
    cyl(mb, tx, 77.2, tz, 0.9, 0.15, 79.2, 8, 'lm-silver')
    return mb, {'scaleMode': 'building'}


def lm_bund_peace(spec):
    mb = MeshBuilder('bund_peace')
    # Sassoon House: frontage along Z 46 m, front face at local x = +20, depth extending back to x = -72
    front_x = 20.0
    half_z = 23.0
    depth = 88.0
    x_c = front_x - depth * 0.5
    # Main 9-storey stone block
    box(mb, x_c, 3.8, 0, depth, 7.6, half_z * 2, 'bund-heritage', period_v=14, period_u=10)
    box(mb, x_c, 20.0, 0, depth - 0.8, 24.8, half_z * 2 - 0.6, 'bund-heritage', period_v=15, period_u=10)
    # Strong horizontal cornice bands
    for yy in (7.8, 18.0, 32.6):
        box(mb, x_c, yy, 0, depth + 1.6, 0.9, half_z * 2 + 1.8, 'lm-white')
    # Upper setback tower block supporting pyramid roof
    tx = front_x - 19.0
    box(mb, tx, 39.2, 0, 32.0, 12.4, 32.0, 'bund-heritage', period_v=12, period_u=10)
    box(mb, tx, 45.6, 0, 34.0, 1.0, 34.0, 'lm-white')
    # Iconic oxidised copper pyramid roof (19 m tall, steep pyramid, 65 m apex)
    pyramid_roof(mb, tx, 0, 15.5, 15.5, 46.0, 64.6, 'lm-bronze')
    # Dormer windows on pyramid front/back slopes
    for (sx, sz) in ((1, 0), (-1, 0), (0, 1), (0, -1)):
        for f in (0.28, 0.55):
            yy = 46.0 + (64.6 - 46.0) * f
            off = 15.5 * (1.0 - f)
            cx_d = tx + sx * off * 0.85
            cz_d = sz * off * 0.85
            box(mb, cx_d, yy, cz_d, 2.2 if sx == 0 else 3.4, 2.4, 3.4 if sx == 0 else 2.2, 'lm-stone')
    sphere(mb, tx, 64.9, 0, 0.9, 0.9, 0.9, 'lm-gold', lat=8, lon=12, group=5)
    return mb, {'scaleMode': 'building'}


def lm_bund_hsbc(spec):
    mb = MeshBuilder('bund_hsbc')
    # HSBC Building (1923): grand classical palazzo, frontage Z ~ 80 m, depth X ~ 60 m.
    # Front river facade at local x = +28 with 8 giant Corinthian columns + central green dome.
    depth = 56.0
    half_z = 39.0
    x_c = 0.0
    # Plinth and rusticated ground arcade storey
    box(mb, x_c, 1.0, 0, depth + 3.0, 2.0, half_z * 2 + 3.0, 'lm-stone-dark')
    box(mb, x_c, 6.2, 0, depth + 1.2, 8.4, half_z * 2 + 1.2, 'bund-heritage', period_v=14, period_u=12)
    # Recessed dark arched entrance portals along ground front
    for zz in (-18.0, -9.0, 0.0, 9.0, 18.0):
        box(mb, 28.4, 5.8, zz, 0.8, 7.0, 4.4, 'glass-dark')

    # Main shaft body (slightly recessed behind colonnade)
    box(mb, x_c - 1.0, 19.0, 0, depth - 2.0, 17.6, half_z * 2, 'bund-heritage', period_v=16, period_u=12)

    # Eight giant columns along front river facade (local +X at x = +27.6)
    for k in range(8):
        zz = -half_z + 5.0 + k * ((half_z * 2 - 10.0) / 7.0)
        # Column base plinth
        box(mb, 27.8, 10.8, zz, 3.0, 0.9, 3.0, 'lm-white')
        # Column shaft (12-sided, tapering slightly, Corinthian capital flare at top)
        cyl(mb, 27.8, 11.2, zz, 1.25, 1.05, 26.6, 12, 'lm-white', group=10 + k)
        cyl(mb, 27.8, 26.4, zz, 1.05, 1.55, 27.6, 12, 'lm-white', group=0)
        box(mb, 27.8, 27.8, zz, 2.8, 0.5, 2.8, 'lm-white')

    # Grand entablature, cornice and balustrade crowning the colonnade
    box(mb, x_c + 0.5, 29.4, 0, depth + 3.4, 2.8, half_z * 2 + 3.4, 'bund-heritage', period_v=12, period_u=12)
    box(mb, x_c + 0.5, 31.2, 0, depth + 4.8, 1.0, half_z * 2 + 4.8, 'lm-white')
    box(mb, x_c, 32.5, 0, depth + 1.6, 1.6, half_z * 2 + 1.6, 'lm-stone')
    # Dome drum (octagonal colonnade drum) + large copper dome + lantern cupola
    cyl(mb, -2.0, 33.0, 0, 14.8, 14.8, 36.2, 16, 'lm-stone', group=0)
    for k in range(16):
        a = 2 * math.pi * k / 16
        cyl(mb, -2.0 + math.cos(a) * 14.4, 36.0, math.sin(a) * 14.4, 0.65, 0.55, 39.2, 6, 'lm-white', group=40 + k)
    cyl(mb, -2.0, 38.8, 0, 15.2, 14.6, 40.2, 24, 'lm-stone', group=0)
    # Dome (ellipsoid embedded in drum so only upper hemisphere shows above y=40)
    sphere(mb, -2.0, 40.0, 0, 13.8, 10.5, 13.8, 'lm-bronze', lat=16, lon=32, group=80)
    # Ribbed golden lantern on dome apex
    cyl(mb, -2.0, 49.4, 0, 3.0, 2.4, 51.6, 8, 'lm-stone', group=0)
    pyramid_roof(mb, -2.0, 0, 2.8, 2.8, 51.5, 53.8, 'lm-bronze')
    return mb, {'scaleMode': 'building'}


def lm_bund_boc(spec):
    mb = MeshBuilder('bund_boc')
    # Bank of China Bund: Art Deco vertical lines + Chinese green pyramidal roof, height ~67 m
    front_x = 12.5
    depth = 25.0
    x_c = front_x - depth * 0.5
    half_z = 15.0
    box(mb, x_c, 5.0, 0, depth + 1.2, 10.0, half_z * 2 + 1.2, 'lm-stone-dark')
    box(mb, x_c, 31.0, 0, depth, 42.0, half_z * 2, 'bund-heritage', period_v=16.5, period_u=10.8)
    # Vertical pilaster ribs running full height on front +X face
    for k in range(8):
        zz = -half_z + 2.2 + k * (half_z * 2 - 4.4) / 7.0
        box(mb, front_x + 0.35, 31.0, zz, 0.8, 42.0, 0.9, 'lm-stone')
    # Geometric frieze bands and stepped Art Deco setbacks
    box(mb, x_c, 44.5, 0, depth + 1.0, 1.1, half_z * 2 + 1.0, 'lm-bronze')
    box(mb, x_c, 52.2, 0, depth + 1.4, 1.2, half_z * 2 + 1.4, 'lm-stone')
    box(mb, x_c, 54.8, 0, depth - 4.0, 4.2, half_z * 2 - 5.0, 'bund-heritage', period_v=10, period_u=8)
    # Chinese glazed-green square pyramidal roof with golden finial
    pyramid_roof(mb, x_c, 0, (depth - 4.5) * 0.5, (half_z * 2 - 5.5) * 0.5, 56.8, 66.4, 'lm-bronze')
    cyl(mb, x_c, 66.0, 0, 0.8, 0.2, 68.0, 8, 'lm-gold')
    return mb, {'scaleMode': 'building'}


def lm_aurora_led(spec):
    mb = MeshBuilder('aurora_led')
    # Aurora Plaza (震旦国际大楼): champagne-gold curtain wall slab facing Huangpu with giant LED screen
    # Local +X faces west toward Huangpu (yaw from PCA rotates accordingly; we orient front +X)
    depth = 34.0
    half_z = 24.0
    # Tapered gold glass tower body up to y=172
    r0 = box_ring(17.0, 24.0, 3.0)
    r1 = box_ring(15.5, 22.0, 3.0)
    rb = [(p[0], 0, p[1]) for p in r0]
    rt = [(p[0], 172.0, p[1]) for p in r1]
    loft(mb, [rb, rt], 'glass-gold', period_v=16.0, period_u=11.0, cap_top=True, cap_bottom=False)

    # Vertical silver ribs on corners and sides
    for sx in (-1, 1):
        for sz in (-1, 1):
            beam(mb, (sx * 16.8, 0, sz * 22.8), (sx * 15.4, 172, sz * 21.0), 0.65, 'lm-silver', sides=4)
    # Crown mechanical penthouse + sloped silver cap to 185 m
    box(mb, 0, 177.5, 0, 27.0, 11.0, 40.0, 'glass-gold', period_v=12, period_u=10)
    pyramid_roof(mb, 0, 0, 13.8, 20.4, 182.8, 185.0, 'lm-silver')
    ring_box(mb, 0, 0, 171.2, 172.8, 24.0, 20.0, 4, 'lm-crown') if False else None

    # Giant LED media facade on the +X (river-facing) wall: showled-lm triggers uShowK=2 show
    # Panel from y=58 to y=158, width Z 39 m
    box(mb, 16.8, 112.0, 0, 3.2, 110.0, 40.0, 'showled-lm')
    # Silver frame border around LED screen
    box(mb, 18.35, 167.2, 0, 0.7, 1.6, 41.4, 'lm-silver')
    box(mb, 18.35, 56.8, 0, 0.7, 1.6, 41.4, 'lm-silver')
    box(mb, 18.35, 112.0, -20.5, 0.7, 112.0, 1.2, 'lm-silver')
    box(mb, 18.35, 112.0, 20.5, 0.7, 112.0, 1.2, 'lm-silver')
    return mb, {'scaleMode': 'building'}


def lm_whitelan(spec):
    mb = MeshBuilder('whitelan')
    # Sinar Mas Plaza / White Magnolia (白玉兰广场): glass office tower + white magnolia petals crown to 320 m
    # Tapered chamfered-rectangular tower body up to y=276
    r0 = box_ring(29.0, 22.0, 4.0)
    r1 = box_ring(25.0, 19.5, 3.5)
    loft(mb, [[(p[0], 0, p[1]) for p in r0], [(p[0], 276.0, p[1]) for p in r1]], 'glass-lm',
         period_v=15.2, period_u=11.0, cap_top=True, cap_bottom=False)
    # Vertical silver corner fins
    for sx in (-1, 1):
        for sz in (-1, 1):
            beam(mb, (sx * 28.8, 0, sz * 21.8), (sx * 24.8, 276, sz * 19.3), 0.7, 'lm-silver', sides=4)

    # Six white magnolia petal shells rising from y=270 to 320 m, curling outward and peaking in points
    n_petals = 6
    for k in range(n_petals):
        phi0 = 2 * math.pi * k / n_petals
        nu, nv = 8, 10

        def petal_pt(u, v):
            # u in [0,1] across petal width, v in [0,1] up petal
            ang_half = 0.40  # half angular width (~23 deg) of each petal
            ang = phi0 + (u - 0.5) * 2.0 * ang_half
            # Pointed petal peak height: top edge rises to 320 at u=0.5, sides at ~293
            y_top_local = 294.0 + 26.0 * (1.0 - (2.0 * u - 1.0) ** 2)
            y = 268.0 + (y_top_local - 268.0) * v
            # Base radius follows tower top (~24 m) and curls outward toward petal tip (radius +7 m at tip)
            rr = 23.5 + 7.5 * (v ** 2.0)
            # Slight inward cup curve at middle width so petal wraps cylindrical form
            cup = 2.2 * (1.0 - (2.0 * u - 1.0) ** 2) * v
            r_eff = rr + cup
            return (r_eff * math.cos(ang), y, r_eff * math.sin(ang))

        for j in range(nv):
            v0, v1 = j / nv, (j + 1) / nv
            for i in range(nu):
                u0, u1 = i / nu, (i + 1) / nu
                a = petal_pt(u0, v0)
                b = petal_pt(u1, v0)
                c = petal_pt(u1, v1)
                d = petal_pt(u0, v1)
                mx = 0.25 * (a[0] + b[0] + c[0] + d[0])
                mz = 0.25 * (a[2] + b[2] + c[2] + d[2])
                hint = (mx, 2.0, mz)
                mb.quad(a, b, c, d, 'lm-white', hint, group=200 + k)
                # Inner shell face (reversed winding via inward hint so FrontSide renders inside too)
                off = 0.45
                def inner(p):
                    l = math.hypot(p[0], p[2]) or 1.0
                    return (p[0] * (1 - off / l), p[1], p[2] * (1 - off / l))
                mb.quad(inner(a), inner(b), inner(c), inner(d), 'lm-white', (-hint[0], -hint[1], -hint[2]), group=300 + k)

    # Inner glass lantern core under petals up to y=296
    r_core = box_ring(21.0, 16.5, 3.0)
    loft(mb, [[(p[0], 270, p[1]) for p in r_core], [(p[0], 296, p[1]) for p in r_core]], 'glass-lm', 12, 10, cap_top=True, cap_bottom=False)
    return mb, {'scaleMode': 'building'}


def lm_jingan_temple(spec):
    mb = MeshBuilder('jingan_temple')
    # Jing'an Temple layout: local +X is SOUTH front (toward Nanjing West Rd).
    # Frontage along Z, depth along X. Compound spans local X in [-86, +86], local Z in [-86, +86].
    # Stone terrace courtyard base
    box(mb, 0, 0.6, 0, 160.0, 1.2, 160.0, 'lm-stone')
    # Vermilion perimeter walls with dark tiled coping (leave gap at front gate local x=+86, z in [-14,14])
    for zsign in (-1.0, 1.0):
        # Side walls run along X from -86 to +86 at z = +-86
        box(mb, 0, 3.2, zsign * 80.0, 160.0, 5.2, 1.8, 'lm-red')
        box(mb, 0, 6.0, zsign * 80.0, 162.0, 0.9, 3.2, 'lm-tile')
    # Back wall at local x = -86
    box(mb, -80.0, 3.2, 0, 1.8, 5.2, 160.0, 'lm-red')
    box(mb, -80.0, 6.0, 0, 3.2, 0.9, 162.0, 'lm-tile')
    # Front wall segments flanking gate
    for zsign in (-1.0, 1.0):
        box(mb, 80.0, 3.2, zsign * 47.0, 1.8, 5.2, 64.0, 'lm-red')
        box(mb, 80.0, 6.0, zsign * 47.0, 3.2, 0.9, 65.0, 'lm-tile')

    def hall(hx_center, hz_center, half_x, half_z, col_h, podium_h, roof_rise, overhang, two_tier=False):
        # White marble terrace podium + stairs block on front (+X)
        box(mb, hx_center, podium_h * 0.5 + 1.0, hz_center, half_x * 2 + 5.0, podium_h, half_z * 2 + 5.0, 'lm-white')
        box(mb, hx_center + half_x + 4.0, podium_h * 0.5 + 0.8, hz_center, 4.5, podium_h, half_z * 0.8, 'lm-stone')
        base_y = podium_h + 1.0
        # Vermilion column ring (perimeter columns at 4.5 m spacing)
        nx = max(3, int(round(half_x * 2 / 4.5)))
        nz = max(4, int(round(half_z * 2 / 4.5)))
        for i in range(nx + 1):
            xx = hx_center - half_x + (half_x * 2) * i / nx
            for s in (-1, 1):
                cyl(mb, xx, base_y, hz_center + s * half_z, 0.55, 0.50, base_y + col_h, 8, 'lm-red', group=0)
        for j in range(1, nz):
            zz = hz_center - half_z + (half_z * 2) * j / nz
            for s in (-1, 1):
                cyl(mb, hx_center + s * half_x, base_y, zz, 0.55, 0.50, base_y + col_h, 8, 'lm-red', group=0)
        # Inset body with dark timber/lattice walls (glowing warm interior hint at night via panels)
        box(mb, hx_center, base_y + col_h * 0.5, hz_center, half_x * 2 - 3.0, col_h, half_z * 2 - 3.0, 'lm-tile')
        # Warm glowing lattice door/window band along front columns
        box(mb, hx_center + half_x - 1.3, base_y + col_h * 0.48, hz_center, 0.4, col_h * 0.72, half_z * 2 - 5.0, 'lm-warm-light')

        if two_tier:
            # Lower skirt eave + upper clerestory body + grand upper roof (重檐歇山顶)
            curved_roof(mb, hx_center, hz_center, half_x + 0.6, half_z + 0.6,
                        base_y + col_h, roof_rise * 0.42, 2.0, 'lm-gold', ridge_axis='z', overhang=overhang, steps=6)
            mid_y = base_y + col_h + roof_rise * 0.38
            box(mb, hx_center, mid_y + 3.2, hz_center, half_x * 2 - 5.5, 6.4, half_z * 2 - 6.0, 'lm-red')
            box(mb, hx_center + half_x - 2.6, mid_y + 3.2, hz_center, 0.4, 4.4, half_z * 2 - 8.5, 'lm-warm-light')
            # Gold lattice balustrade band around upper story
            curved_roof(mb, hx_center, hz_center, half_x - 1.6, half_z - 1.8,
                        mid_y + 6.2, roof_rise, 2.6, 'lm-gold', ridge_axis='z', overhang=overhang - 0.5, steps=8)
        else:
            curved_roof(mb, hx_center, hz_center, half_x, half_z, base_y + col_h, roof_rise, 1.9,
                        'lm-gold', ridge_axis='z', overhang=overhang, steps=7)

    # 1. Shanmen Gate (山门殿) at front x = +64
    hall(64.0, 0.0, 8.5, 17.0, 8.5, 1.6, 7.0, 3.4, two_tier=False)
    # Gold name plaque above central gate door
    box(mb, 64.0 + 7.5, 9.0, 0.0, 0.6, 2.0, 5.6, 'lm-gold')

    # 2. Hall of Heavenly Kings (天王殿) at x = +24
    hall(24.0, 0.0, 11.0, 24.0, 10.0, 2.0, 8.5, 3.8, two_tier=False)

    # 3. Grand Buddha Hall (大雄宝殿) at x = -20 (hero hall, double-eave golden roof)
    hall(-20.0, 0.0, 17.0, 28.0, 11.5, 3.4, 10.0, 4.4, two_tier=True)

    # 4. Rear Dharma Hall + High Scripture Pavilion (法堂高阁) rising to 58 m at x = -62
    box(mb, -62.0, 3.5, 0, 26.0, 4.0, 40.0, 'lm-white')
    hall(-62.0, 0.0, 12.0, 20.0, 11.0, 4.0, 7.5, 3.6, two_tier=False)
    # Stacked golden pavilion tiers above rear hall to 58 m
    tier_y = 24.0
    for t in range(4):
        shrink = 1.0 - t * 0.15
        rx, rz = 10.5 * shrink, 15.5 * shrink
        box(mb, -62.0, tier_y + 3.6, 0, rx * 2 - 2.0, 7.2, rz * 2 - 2.0, 'lm-red')
        curved_roof(mb, -62.0, 0.0, rx - 0.8, rz - 0.8, tier_y + 6.6, 3.2, 1.5, 'lm-gold', ridge_axis='z', overhang=2.8, steps=5)
        tier_y += 7.8
    pyramid_roof(mb, -62.0, 0.0, 7.0, 10.5, tier_y - 1.2, 56.5, 'lm-gold')
    cyl(mb, -62.0, 55.8, 0, 1.1, 0.3, 58.5, 8, 'lm-gold', group=0)

    # Side halls (东西配殿) with ridge along X (running depth-wise along flanks)
    for zsign in (-1.0, 1.0):
        for hx in (30.0, -22.0):
            # Simpler side hall bodies + ridge-along-X roofs
            box(mb, hx, 2.0, zsign * 54.0, 30.0, 2.0, 18.0, 'lm-stone')
            box(mb, hx, 6.5, zsign * 54.0, 26.0, 7.0, 14.0, 'lm-red')
            curved_roof(mb, hx, zsign * 54.0, 14.0, 7.8, 10.0, 6.2, 1.4, 'lm-gold', ridge_axis='x', overhang=2.8, steps=6)

    # Bell and Drum towers (钟楼 / 鼓楼) near front courtyard corners (x=+56, z=+-56)
    for zsign in (-1.0, 1.0):
        tx, tz = 59.0, zsign * 63.0
        box(mb, tx, 3.5, tz, 18.0, 5.0, 18.0, 'lm-stone')
        for level, (yy, sz_body, r_roof) in enumerate([(6.0, 12.0, 9.5), (15.5, 9.0, 7.5)]):
            box(mb, tx, yy + 4.0, tz, sz_body, 8.0, sz_body, 'lm-red')
            poly_eave(mb, 4, tx, tz, sz_body * 0.52, r_roof, yy + 8.2, yy + 6.2, 1.3, 'lm-gold', phase=math.pi / 4)
        # Third-tier red drum/bell story supporting the crowning pyramid roof (no floating roofs!)
        box(mb, tx, 26.6, tz, 7.6, 6.4, 7.6, 'lm-red')
        pyramid_roof(mb, tx, tz, 5.6, 5.6, 29.8, 35.8, 'lm-gold')
        cyl(mb, tx, 35.4, tz, 0.6, 0.15, 37.5, 8, 'lm-gold', group=0)

    return mb, {'scaleMode': 'building'}


def lm_wukang(spec):
    mb = MeshBuilder('wukang')
    # Wukang Mansion: ship-bow wedge plan, red brick facade + continuous white cement stringcourses.
    ring2 = []
    # Slender rounded bow around nose centre (x=22.2, radius ~3.5)
    for k in range(11):
        a = -1.25 + 2.50 * k / 10.0
        ring2.append((22.2 + 3.8 * math.cos(a), 3.6 * math.sin(a)))
    ring2.append((-21.0, 16.8))
    ring2.append((-24.0, 15.2))
    ring2.append((-24.0, -15.2))
    ring2.append((-21.0, -16.8))

    n_floors = 8
    floor_h = 2.75
    for f in range(n_floors):
        y0 = f * floor_h
        y1 = y0 + floor_h
        inset = 0.0 if f < 6 else (0.035 if f == 6 else 0.085)
        sxk = 1.0 - inset
        r2 = [(x * sxk, z * sxk) for (x, z) in ring2]
        r0 = [(x, y0, z) for (x, z) in r2]
        r1 = [(x, y1, z) for (x, z) in r2]
        loft(mb, [r0, r1], 'brick-facade', period_v=16.5, period_u=4.8, cap_top=False, cap_bottom=False)
        # White stringcourse: proportional outward scale of ring (never self-intersects at bow!)
        rw = [(x * 1.025 + 0.12, y1 - 0.12, z * 1.05) for (x, z) in r2]
        rwt = [(x * 1.025 + 0.12, y1 + 0.18, z * 1.05) for (x, z) in r2]
        loft(mb, [rw, rwt], 'lm-white', period_v=10, period_u=10, cap_top=True, cap_bottom=False)

    # Wrought-iron French balconies on the curved bow on floors 2, 4, 6
    for f in (1, 3, 5):
        yb = f * floor_h + 0.2
        for (bx, bz) in [(24.8, -1.6), (25.7, 0.0), (24.8, 1.6)]:
            box(mb, bx, yb + 0.4, bz, 1.1, 0.8, 1.0, 'lm-white')

    # Ground grey stone base plinth
    loft(mb, [[(x * 1.02, 0, z * 1.03) for (x, z) in ring2],
              [(x * 1.02, 0.9, z * 1.03) for (x, z) in ring2]],
         'lm-stone-dark', 10, 10, cap_top=False, cap_bottom=False)

    # Cornice and dark slate mansard roof to ~27.5 m
    top_ring = [(x * 0.915, 22.0, z * 0.915) for (x, z) in ring2]
    eave_r = [(x * 1.04 + 0.1, 21.9, z * 1.06) for (x, z) in ring2]
    corn_r = [(x * 1.04 + 0.1, 22.5, z * 1.06) for (x, z) in ring2]
    loft(mb, [eave_r, corn_r], 'lm-white', 10, 10, cap_top=True, cap_bottom=False)
    roof_in = [(x * 0.74 - 2.5, 26.8, z * 0.62) for (x, z) in ring2]
    loft(mb, [corn_r, roof_in], 'lm-tile', period_v=12, period_u=10, cap_top=True, cap_bottom=False)

    # Dormer windows on mansard slope + brick chimney stacks on roof deck
    for zz in (-7.0, -2.5, 2.5, 7.0):
        box(mb, 16.0, 24.3, zz, 2.6, 2.6, 1.6, 'lm-stone')
    for (cx, cz, hh) in [(-8, -5, 2.6), (-4, 6, 2.8), (5, -2, 2.2), (-13, 2, 3.0), (1, 5, 2.2)]:
        box(mb, cx, 26.8 + hh * 0.5, cz, 1.5, hh, 1.1, 'lm-brick')
    return mb, {'scaleMode': 'building'}


def lm_huxinting(spec):
    mb = MeshBuilder('huxinting')
    # Huxinting Teahouse + Nine-Turn Bridge + pond water disc.
    # Pond water disc at y=0.12 merges into global river-water material (shimmer + reflections).
    cyl(mb, 0, -0.2, 0, 40.0, 40.0, 0.12, 48, 'river-water', group=0, cap_top=True, cap_bottom=False)
    ring_box(mb, 0, 0, 0.04, 0.65, 41.8, 39.4, 48, 'lm-stone')  # pond stone coping rim

    # Stone island platform
    cyl(mb, 0, 0.05, 0, 10.8, 10.2, 1.6, 8, 'lm-stone-dark', group=0)
    cyl(mb, 0, 1.6, 0, 10.5, 10.2, 2.0, 8, 'lm-stone', group=0)

    # Lower storey: red columns + dark timber walls + warm lit lattice windows
    r_cols = 7.8
    for k in range(8):
        a = 2 * math.pi * k / 8 + math.pi / 8
        cyl(mb, math.cos(a) * r_cols, 2.0, math.sin(a) * r_cols, 0.38, 0.34, 6.6, 8, 'lm-red', group=0)
        # Carved white balustrade panels between columns (美人靠栏杆)
        a2 = 2 * math.pi * (k + 0.5) / 8 + math.pi / 8
        box(mb, math.cos(a2) * r_cols, 2.65, math.sin(a2) * r_cols, 0.35, 1.3, 5.2, 'lm-white', yaw=-a2)
    cyl(mb, 0, 2.0, 0, 5.8, 5.8, 6.5, 8, 'lm-tile', group=0)
    for k in range(8):
        a = 2 * math.pi * (k + 0.5) / 8 + math.pi / 8
        box(mb, math.cos(a) * 5.85, 4.6, math.sin(a) * 5.85, 0.3, 2.6, 3.6, 'lm-warm-light', yaw=-a)

    # Lower octagonal upturned eave (黛青瓦)
    poly_eave(mb, 8, 0, 0, 5.6, 10.6, 8.2, 6.2, 1.45, 'lm-tile', thickness=0.5)
    # Upper storey (二层飞檐茶楼)
    for k in range(8):
        a = 2 * math.pi * k / 8 + math.pi / 8
        cyl(mb, math.cos(a) * 5.0, 7.4, math.sin(a) * 5.0, 0.32, 0.28, 11.2, 8, 'lm-red', group=0)
    cyl(mb, 0, 7.4, 0, 4.4, 4.2, 11.1, 8, 'lm-tile', group=0)
    ring_box(mb, 0, 0, 7.4, 8.4, 5.6, 5.1, 8, 'lm-white')  # balcony railing ring
    for k in range(8):
        a = 2 * math.pi * (k + 0.5) / 8 + math.pi / 8
        box(mb, math.cos(a) * 4.45, 9.4, math.sin(a) * 4.45, 0.28, 2.0, 2.9, 'lm-warm-light', yaw=-a)

    # Upper octagonal roof + finial to y=17.5
    poly_eave(mb, 8, 0, 0, 1.2, 7.8, 14.2, 10.8, 1.35, 'lm-tile', thickness=0.45)
    cyl(mb, 0, 14.0, 0, 1.25, 0.5, 16.2, 8, 'lm-gold', group=0)
    sphere(mb, 0, 16.5, 0, 0.75, 0.85, 0.75, 'lm-gold', lat=8, lon=12, group=55)
    cyl(mb, 0, 17.2, 0, 0.35, 0.05, 18.2, 6, 'lm-gold', group=0)

    # Nine-turn bridges (九曲桥): two zig-zag stone walkways from island (+-X) winding to pond banks
    for sdir in (1.0, -1.0):
        # Path polyline in local (x, z), starting at island edge x=+-10 out to x=+-40 shore
        path = [
            (sdir * 10.2, 0.0), (sdir * 16.0, 0.0), (sdir * 16.0, 7.5), (sdir * 23.0, 7.5),
            (sdir * 23.0, -5.5), (sdir * 30.5, -5.5), (sdir * 30.5, 4.5), (sdir * 36.5, 4.5), (sdir * 41.2, 0.4)
        ]
        for i in range(len(path) - 1):
            a, b = path[i], path[i + 1]
            seg_len = math.hypot(b[0] - a[0], b[1] - a[1])
            mx, mz = 0.5 * (a[0] + b[0]), 0.5 * (a[1] + b[1])
            # yaw so local +X of box aligns with segment direction: (cos yaw, -sin yaw) = (dx, dz)/len
            dx, dz = (b[0] - a[0]) / seg_len, (b[1] - a[1]) / seg_len
            yaw = math.atan2(-dz, dx)
            box(mb, mx, 0.85, mz, seg_len + 1.2, 0.55, 2.8, 'lm-stone', yaw=yaw)
            # Low stone balustrades along both sides (offset perpendicular in local Z -> rotate local z offset)
            c, s = math.cos(yaw), math.sin(yaw)
            for side in (-1.0, 1.0):
                ox = (side * 1.35) * s
                oz = (side * 1.35) * c
                box(mb, mx + ox, 1.45, mz + oz, seg_len + 0.6, 0.8, 0.25, 'lm-stone', yaw=yaw)
            # Bridge support piers down into pond
            cyl(mb, a[0], -0.2, a[1], 0.32, 0.3, 0.7, 6, 'lm-stone-dark', group=0)
        # Red lanterns on bridge entry stone posts near shore
        ex, ez = path[-1]
        box(mb, ex, 1.7, ez + 1.8, 0.5, 2.4, 0.5, 'lm-red')
        sphere(mb, ex, 3.2, ez + 1.8, 0.55, 0.7, 0.55, 'lm-lantern', lat=8, lon=12, group=60 + int(sdir + 2))

    return mb, {'scaleMode': 'landmark'}


BUILDERS = {
    'shanghai_tower': tower_shanghai_tower,
    'swfc': tower_swfc,
    'jinmao': tower_jinmao,
    'oriental_pearl': tower_oriental_pearl,
    'waibaidu': bridge_waibaidu,
    'nanpu': bridge_nanpu,
    'bund_customs': lm_bund_customs,
    'bund_peace': lm_bund_peace,
    'bund_hsbc': lm_bund_hsbc,
    'bund_boc': lm_bund_boc,
    'aurora_led': lm_aurora_led,
    'whitelan': lm_whitelan,
    'jingan_temple': lm_jingan_temple,
    'wukang': lm_wukang,
    'huxinting': lm_huxinting,
}


def clean_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    global _mat_cache
    from sh_models import _mat_cache as mc
    mc.clear()
    # Also clear name-keyed cache reference in sh_models module dict
    import sh_models
    sh_models._mat_cache.clear()


def export_glb(obj, path):
    # Deselect all, select only target
    for o in bpy.context.view_layer.objects:
        o.select_set(False)
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj

    props = set(bpy.ops.export_scene.gltf.get_rna_type().properties.keys())
    kwargs = {}
    want = {
        'filepath': path,
        'export_format': 'GLB',
        'use_selection': True,
        'export_yup': True,
        'export_apply': True,
        'export_normals': True,
        'export_texcoords': True,
        'export_materials': 'EXPORT',
        'export_cameras': False,
        'export_lights': False,
        'export_extras': False,
        'export_draco_mesh_compression_enable': False,
    }
    for k, v in want.items():
        if k in props:
            kwargs[k] = v
    if 'export_materials' in props:
        pass
    bpy.ops.export_scene.gltf(**kwargs)
    return len(kwargs)


def main():
    argv = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else []
    out_glb = os.path.abspath(argv[argv.index('--out-glb') + 1]) if '--out-glb' in argv else os.path.join(HERE, 'out_glb')
    manifest_path = os.path.abspath(argv[argv.index('--manifest') + 1]) if '--manifest' in argv else os.path.join(out_glb, 'manifest.json')
    meta_path = os.path.abspath(argv[argv.index('--meta') + 1]) if '--meta' in argv else os.path.join(HERE, '..', '..', '..', 'assets', 'shanghai', 'meta.json')
    os.makedirs(out_glb, exist_ok=True)

    with open(meta_path, 'r', encoding='utf-8') as f:
        meta = json.load(f)
    spec_map = {l['key']: l for l in meta['landmarks']}

    manifest = {}
    for key, fn in BUILDERS.items():
        clean_scene()
        spec = spec_map.get(key, {})
        mb, info = fn(spec) if fn.__code__.co_argcount == 1 else fn()
        obj = mb.to_object()
        xs = [v[0] for v in mb.verts]
        ys = [v[1] for v in mb.verts]
        zs = [v[2] for v in mb.verts]
        canon_x = max(xs) - min(xs)
        canon_z = max(zs) - min(zs)
        canon_y = max(ys) - min(0.0, min(ys))

        glb_path = os.path.join(out_glb, key + '.glb')
        export_glb(obj, glb_path)
        manifest[key] = {
            'glb': os.path.basename(glb_path),
            'tris': len(mb.faces),
            'verts': len(mb.verts),
            'materials': mb.mats,
            'canonX': round(canon_x, 3),
            'canonY': round(canon_y, 3),
            'canonZ': round(canon_z, 3),
            'scaleMode': info.get('scaleMode', 'building'),
            'deckSurfaceLocalY': info.get('deckSurfaceLocalY', 0.0),
        }
        print('BUILT %-18s tris=%-7d verts=%-7d mats=%d canon=(%.1f, %.1f, %.1f) mode=%s' % (
            key, len(mb.faces), len(mb.verts), len(mb.mats), canon_x, canon_y, canon_z, info.get('scaleMode')), flush=True)

    with open(manifest_path, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print('MANIFEST WRITTEN', manifest_path, flush=True)


if __name__ == '__main__':
    main()
