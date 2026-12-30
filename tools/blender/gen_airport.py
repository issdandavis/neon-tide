"""Procedural airport buildings for NEON TIDE (Blender 4.3, headless).

    blender -b --python tools/blender/gen_airport.py -- [ids...] [--no-render]

Writes assets/models/landmarks/<id>.glb (terminal, tower, hangar, jetbridge, fuel_tank,
baggage_train, fuel_truck, windsock) and preview renders to .vibe/out/airport/.

Convention: X east, Y north (Godot -Z), Z up; the origin is the centre of the footprint on the
ground (z = 0).  Child objects that Godot animates: "radar" and "beacon" on the tower (spin about
Blender Z = Godot Y), "sock" on the windsock (pivot at the pole top, points along +Y = Godot -Z).
Materials are shared by name with the other model sets; Godot swaps "glow" and "neon" for
night-driven emissive shaders.
"""
import bpy
import bmesh
import math
import os
import sys
from mathutils import Vector, Matrix

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
PI = math.pi

MAT_DEFS = [
    # name, base colour, metallic, roughness, emission, emission strength, alpha
    ("concrete", (0.60, 0.59, 0.56), 0.0, 0.85, None, 0.0, 1.0),
    ("wall", (0.90, 0.89, 0.86), 0.05, 0.5, None, 0.0, 1.0),
    ("accent", (0.96, 0.42, 0.32), 0.1, 0.4, None, 0.0, 1.0),
    ("accent2", (0.08, 0.60, 0.64), 0.1, 0.4, None, 0.0, 1.0),
    ("roof", (0.92, 0.93, 0.95), 0.55, 0.38, None, 0.0, 1.0),
    ("metal", (0.56, 0.58, 0.61), 0.9, 0.34, None, 0.0, 1.0),
    ("dark", (0.05, 0.055, 0.06), 0.0, 0.5, None, 0.0, 1.0),
    ("window", (0.03, 0.07, 0.10), 0.4, 0.08, None, 0.0, 1.0),
    ("glass", (0.04, 0.09, 0.13), 0.0, 0.05, None, 0.0, 0.42),
    ("floor", (0.78, 0.76, 0.72), 0.0, 0.3, None, 0.0, 1.0),
    ("interior", (0.30, 0.29, 0.28), 0.0, 0.8, None, 0.0, 1.0),
    ("glow", (1.0, 0.93, 0.80), 0.0, 0.4, (1.0, 0.86, 0.62), 4.0, 1.0),
    ("neon", (1.0, 0.30, 0.55), 0.0, 0.4, (1.0, 0.22, 0.50), 5.0, 1.0),
    ("light_red", (0.8, 0.05, 0.05), 0.0, 0.3, (1.0, 0.06, 0.05), 6.0, 1.0),
    ("light_green", (0.05, 0.7, 0.2), 0.0, 0.3, (0.06, 1.0, 0.25), 6.0, 1.0),
    ("light_white", (1.0, 1.0, 1.0), 0.0, 0.3, (1.0, 0.95, 0.85), 6.0, 1.0),
    ("yellow", (0.95, 0.72, 0.08), 0.0, 0.5, None, 0.0, 1.0),
    ("wood", (0.50, 0.33, 0.18), 0.0, 0.6, None, 0.0, 1.0),
    ("tyre", (0.02, 0.02, 0.022), 0.0, 0.88, None, 0.0, 1.0),
    ("seat", (0.20, 0.30, 0.45), 0.0, 0.7, None, 0.0, 1.0),
]
M = {d[0]: i for i, d in enumerate(MAT_DEFS)}
CONCRETE, WALL, ACCENT, ACCENT2, ROOF, METAL, DARK, WINDOW, GLASS, FLOOR, INTERIOR, GLOW, NEON,     LIGHT_R, LIGHT_G, LIGHT_W, YELLOW, WOOD, TYRE, SEAT = range(len(MAT_DEFS))


def make_mats():
    out = []
    for name, col, metal, rough, emit, estr, alpha in MAT_DEFS:
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (col[0], col[1], col[2], 1.0)
        b.inputs["Metallic"].default_value = metal
        b.inputs["Roughness"].default_value = rough
        if emit is not None:
            b.inputs["Emission Color"].default_value = (emit[0], emit[1], emit[2], 1.0)
            b.inputs["Emission Strength"].default_value = estr
        if alpha < 1.0:
            b.inputs["Alpha"].default_value = alpha
            m.use_backface_culling = False
        else:
            m.use_backface_culling = True
        out.append(m)
    return out


# ------------------------------------------------------------------ geometry helpers

def merge(part, s, mat=None, smooth=True, closed=True, ref=None, inward=False):
    """Move a finished solid into part.  Closed solids are turned so their normals face outwards;
    open shells are turned so they face away from ref (or towards it when inward)."""
    if closed:
        if s.calc_volume(signed=True) < 0.0:
            bmesh.ops.reverse_faces(s, faces=s.faces[:])
    elif ref is not None:
        tot = 0.0
        r = Vector(ref)
        for f in s.faces:
            f.normal_update()
            tot += f.normal.dot(f.calc_center_median() - r) * f.calc_area()
        if (tot < 0.0) != inward:
            bmesh.ops.reverse_faces(s, faces=s.faces[:])
    for f in s.faces:
        f.smooth = smooth
        if mat is not None:
            f.material_index = mat
    me = bpy.data.meshes.new("tmp")
    s.to_mesh(me)
    s.free()
    part.from_mesh(me)
    bpy.data.meshes.remove(me)


def loft(part, rings, mat=0, mat_fn=None, cap0=True, cap1=True, closed=True, ref=None, inward=False,
         smooth=True):
    """Skin a list of rings (each a list of 3D points, same count)."""
    s = bmesh.new()
    vr = [[s.verts.new(p) for p in r] for r in rings]
    n = len(rings[0])
    for i in range(len(rings) - 1):
        for j in range(n if closed else n - 1):
            k = (j + 1) % n
            f = s.faces.new((vr[i][j], vr[i][k], vr[i + 1][k], vr[i + 1][j]))
            f.material_index = mat_fn(i, j) if mat_fn else mat
    if cap0:
        s.faces.new(vr[0][::-1]).material_index = mat_fn(0, -1) if mat_fn else mat
    if cap1:
        s.faces.new(vr[-1]).material_index = mat_fn(len(rings) - 2, -1) if mat_fn else mat
    merge(part, s, None, smooth, closed and cap0 and cap1, ref, inward)


def box(part, c, size, mat=0, bevel=0.0, rot=None):
    s = bmesh.new()
    bmesh.ops.create_cube(s, size=1.0)
    for v in s.verts:
        v.co.x *= size[0]
        v.co.y *= size[1]
        v.co.z *= size[2]
    if bevel > 0.0:
        bmesh.ops.bevel(s, geom=s.edges[:], offset=bevel, segments=1, affect='EDGES', clamp_overlap=True)
    m = Matrix.Translation(Vector(c))
    if rot is not None:
        m = m @ rot
    bmesh.ops.transform(s, matrix=m, verts=s.verts[:])
    merge(part, s, mat)


def strut(part, a, b, r0, r1, mat=METAL, segs=10, caps=True):
    """Cylinder / cone from a (radius r0) to b (radius r1)."""
    a, b = Vector(a), Vector(b)
    d = b - a
    s = bmesh.new()
    bmesh.ops.create_cone(s, cap_ends=caps, cap_tris=False, segments=segs, radius1=r0, radius2=r1,
                          depth=max(d.length, 1e-4))
    q = Vector((0.0, 0.0, 1.0)).rotation_difference(d.normalized())
    bmesh.ops.transform(s, matrix=Matrix.Translation((a + b) * 0.5) @ q.to_matrix().to_4x4(), verts=s.verts[:])
    merge(part, s, mat)


def ball(part, c, r, mat=METAL, segs=12):
    s = bmesh.new()
    bmesh.ops.create_uvsphere(s, u_segments=segs, v_segments=max(6, segs // 2), radius=r)
    bmesh.ops.transform(s, matrix=Matrix.Translation(Vector(c)), verts=s.verts[:])
    merge(part, s, mat)


def quads(part, faces, mat, ref=None, inward=False):
    """Flat polygons given as point lists; they face away from ref (or towards it when inward)."""
    s = bmesh.new()
    for pts in faces:
        s.faces.new([s.verts.new(p) for p in pts])
    merge(part, s, mat, False, False, ref, inward)


def wheel(part, c, r, w, hub=METAL):
    """Wheel with its axle along X."""
    cx, cy, cz = c
    rings = []
    for dx, rr in ((-0.5, 0.82), (-0.36, 1.0), (0.36, 1.0), (0.5, 0.82)):
        rings.append([(cx + dx * w, cy + rr * r * math.cos(2.0 * PI * k / 16), cz + rr * r * math.sin(2.0 * PI * k / 16))
                      for k in range(16)])
    loft(part, rings, TYRE)
    strut(part, (cx - w * 0.53, cy, cz), (cx + w * 0.53, cy, cz), r * 0.5, r * 0.5, hub, 10)


def ngon(z, r, n=12, phase=0.0):
    return [(r * math.cos(2.0 * PI * k / n + phase), r * math.sin(2.0 * PI * k / n + phase), z) for k in range(n)]


def finish(bm, name, mats, loc=(0.0, 0.0, 0.0)):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in mats:
        me.materials.append(m)
    me.set_sharp_from_angle(angle=math.radians(40.0))
    ob = bpy.data.objects.new(name, me)
    ob.location = loc
    bpy.context.scene.collection.objects.link(ob)
    return ob


# ------------------------------------------------------------------ terminal

def roof_z(x, y):
    """Underside of the terminal roof: an arch across the depth plus a wave along the length."""
    return 14.2 + 3.2 * (1.0 - (y / 30.0) ** 2) + 2.4 * math.cos(2.0 * PI * x / 96.0)


def build_terminal(mats):
    bm = bmesh.new()
    L, Y, ZT = 89.0, 21.0, 13.4
    box(bm, (0.0, 0.0, 0.2), (2 * L + 8.0, 2 * Y + 14.0, 0.4), CONCRETE)
    box(bm, (0.0, 0.0, 0.45), (2 * L - 0.4, 2 * Y - 0.4, 0.1), FLOOR)
    # glass walls with mullions, and the fascia band up to the roof
    for s in (-1.0, 1.0):
        quads(bm, [[(-L, s * Y, 0.4), (L, s * Y, 0.4), (L, s * Y, ZT), (-L, s * Y, ZT)]], GLASS)
        for k in range(31):
            box(bm, (-L + k * (2 * L / 30.0), s * Y, (0.4 + ZT) * 0.5), (0.22, 0.42, ZT - 0.4), DARK)
        for z in (0.55, 4.75, 8.95, ZT - 0.1):
            box(bm, (0.0, s * Y, z), (2 * L, 0.42, 0.22), DARK)
        segs = []
        for i in range(45):
            x0 = -L + i * (2 * L / 44.0)
            x1 = -L + (i + 1) * (2 * L / 44.0)
            segs.append([(x0, s * (Y + 0.1), ZT), (x1, s * (Y + 0.1), ZT),
                         (x1, s * (Y + 0.1), roof_z(x1, s * Y) + 0.05), (x0, s * (Y + 0.1), roof_z(x0, s * Y) + 0.05)])
        quads(bm, segs, WALL, ref=(0.0, 0.0, 15.0))
        quads(bm, segs, WALL, ref=(0.0, 0.0, 15.0), inward=True)
    # end walls
    for s in (-1.0, 1.0):
        segs = []
        for j in range(12):
            y0 = -Y + j * (2 * Y / 12.0)
            y1 = -Y + (j + 1) * (2 * Y / 12.0)
            segs.append([(s * L, y0, 0.4), (s * L, y1, 0.4), (s * L, y1, roof_z(s * L, y1) + 0.05),
                         (s * L, y0, roof_z(s * L, y0) + 0.05)])
        quads(bm, segs, WALL, ref=(0.0, 0.0, 8.0))
        quads(bm, segs, WALL, ref=(0.0, 0.0, 8.0), inward=True)
        box(bm, (s * (L + 0.06), 0.0, 6.2), (0.2, 30.0, 6.4), WINDOW)
        box(bm, (s * (L + 0.08), 0.0, 10.6), (0.2, 2 * Y, 1.1), ACCENT2)
    # roof shell
    rings = []
    for i in range(49):
        x = -96.0 + 4.0 * i
        top = [(x, -30.0 + 5.0 * j, roof_z(x, -30.0 + 5.0 * j) + 0.7) for j in range(13)]
        bot = [(x, 30.0 - 5.0 * j, roof_z(x, 30.0 - 5.0 * j)) for j in range(13)]
        rings.append(top + bot)

    def roof_mat(i, j):
        if j < 0 or j < 12:
            return ROOF
        if j == 12 or j == 25:
            return ACCENT
        return WALL
    loft(bm, rings, ROOF, roof_mat)
    # neon line along both eaves
    for s in (-1.0, 1.0):
        line = []
        for i in range(49):
            x = -96.0 + 4.0 * i
            z = roof_z(x, s * 30.0)
            line.append([(x, s * 30.0, z + 0.1), (x, s * 30.4, z + 0.1), (x, s * 30.4, z + 0.6), (x, s * 30.0, z + 0.6)])
        loft(bm, line, NEON)
    # V columns under the eaves
    for k in range(15):
        x = -84.0 + 12.0 * k
        for s in (-1.0, 1.0):
            base = (x, s * 26.5, 0.4)
            box(bm, (x, s * 26.5, 0.55), (1.6, 1.6, 0.3), CONCRETE)
            for dx in (-4.5, 4.5):
                strut(bm, base, (x + dx, s * 29.3, roof_z(x + dx, s * 29.3) + 0.1), 0.4, 0.26, METAL, 10)
    # interior: core, mezzanine, columns, desks, seats, lights
    box(bm, (0.0, 0.0, 6.9), (44.0, 12.0, 13.0), WALL)
    for i, x in enumerate((-15.0, -5.0, 5.0, 15.0)):
        for s in (-1.0, 1.0):
            box(bm, (x, s * 6.05, 2.4), (7.0, 0.2, 3.2), WINDOW)
            box(bm, (x, s * 6.12, 4.5), (7.0, 0.2, 0.7), ACCENT if i % 2 == 0 else ACCENT2)
    box(bm, (0.0, 0.0, 13.5), (44.2, 12.2, 0.3), ACCENT2)
    for s in (-1.0, 1.0):
        box(bm, (0.0, s * 16.5, 6.6), (2 * L, 9.0, 0.35), FLOOR)
        box(bm, (0.0, s * 12.0, 7.3), (2 * L, 0.1, 1.1), GLASS)
        box(bm, (0.0, s * 16.5, 6.34), (2 * L - 8.0, 0.3, 0.08), GLOW)
    for s in (-1.0, 1.0):
        box(bm, (s * 55.5, 0.0, 6.6), (67.0, 24.0, 0.35), FLOOR)
        box(bm, (s * 22.0, 0.0, 7.3), (0.1, 24.0, 1.1), GLASS)
        box(bm, (s * 55.5, 0.0, 6.34), (60.0, 0.3, 0.08), GLOW)
    for k in range(15):
        x = -84.0 + 12.0 * k
        for s in (-1.0, 1.0):
            strut(bm, (x, s * 12.0, 0.4), (x, s * 12.0, roof_z(x, s * 12.0) + 0.05), 0.45, 0.45, WALL, 12, caps=False)
    for s in (-1.0, 1.0):
        for x0 in (-78.0, 30.0):
            for i in range(9):
                x = x0 + 6.0 * i
                if s > 0.0:
                    for y in (9.5, 16.0):
                        box(bm, (x, y, 0.95), (4.2, 1.2, 1.1), INTERIOR)
                        box(bm, (x, y, 1.55), (4.3, 1.3, 0.1), ACCENT)
                else:
                    for y in (-9.5, -15.5):
                        box(bm, (x, y, 0.85), (3.2, 0.6, 0.1), SEAT)
                        box(bm, (x, y - 0.3, 1.15), (3.2, 0.1, 0.5), SEAT)
                        for dx in (-1.3, 1.3):
                            box(bm, (x + dx, y, 0.6), (0.1, 0.5, 0.4), METAL)
    for y in (-16.0, -8.0, 0.0, 8.0, 16.0):
        box(bm, (0.0, y, 12.9), (2 * L - 10.0, 0.45, 0.12), GLOW)
    # airside connectors for the jet bridges
    for x in (-60.0, 0.0, 60.0):
        box(bm, (x, -23.5, 3.2), (4.4, 5.0, 5.6), WALL)
        box(bm, (x, -23.5, 4.0), (4.5, 5.1, 1.4), WINDOW)
    return [finish(bm, "Terminal", mats)], 0.0


# ------------------------------------------------------------------ control tower

def build_tower(mats):
    bm = bmesh.new()
    box(bm, (0.0, 0.0, 3.5), (20.0, 15.0, 7.0), WALL)
    box(bm, (0.0, 0.0, 3.6), (20.2, 15.2, 1.6), WINDOW)
    box(bm, (0.0, 0.0, 7.15), (21.0, 16.0, 0.3), ROOF)
    box(bm, (0.0, 0.0, 0.15), (22.0, 17.0, 0.3), CONCRETE)
    loft(bm, [ngon(7.0, 3.5), ngon(38.0, 2.7)], WALL)
    for k in range(4):
        a = PI * 0.25 + k * PI * 0.5
        strut(bm, (3.45 * math.cos(a), 3.45 * math.sin(a), 9.0), (2.72 * math.cos(a), 2.72 * math.sin(a), 36.5),
              0.55, 0.5, WINDOW, 8)
    loft(bm, [ngon(38.0, 2.7), ngon(40.2, 5.4), ngon(41.0, 5.8)], WALL)
    loft(bm, [ngon(40.6, 7.0), ngon(40.9, 7.0)], METAL)
    for k in range(12):
        a = 2.0 * PI * k / 12
        strut(bm, (6.9 * math.cos(a), 6.9 * math.sin(a), 40.9), (6.9 * math.cos(a), 6.9 * math.sin(a), 42.0), 0.04, 0.04,
              METAL, 6)
        b = 2.0 * PI * (k + 1) / 12
        strut(bm, (6.9 * math.cos(a), 6.9 * math.sin(a), 42.0), (6.9 * math.cos(b), 6.9 * math.sin(b), 42.0), 0.04, 0.04,
              METAL, 6)
    loft(bm, [ngon(41.0, 5.8), ngon(41.4, 5.8)], DARK)
    loft(bm, [ngon(41.4, 5.6), ngon(45.4, 6.7)], GLASS, cap0=False, cap1=False, closed=True, ref=(0.0, 0.0, 43.0))
    for k in range(12):
        a = 2.0 * PI * k / 12
        strut(bm, (5.6 * math.cos(a), 5.6 * math.sin(a), 41.4), (6.7 * math.cos(a), 6.7 * math.sin(a), 45.4), 0.09, 0.09,
              DARK, 6)
    loft(bm, [ngon(45.4, 7.3), ngon(46.0, 7.3)], ROOF)
    loft(bm, [ngon(46.0, 2.2), ngon(47.6, 2.0)], WALL)
    strut(bm, (0.0, 0.0, 47.6), (0.0, 0.0, 53.5), 0.07, 0.04, METAL, 6)
    strut(bm, (1.2, 0.5, 47.6), (1.2, 0.5, 50.5), 0.05, 0.03, METAL, 6)
    strut(bm, (-1.0, -0.8, 47.6), (-1.0, -0.8, 49.8), 0.05, 0.03, METAL, 6)
    ball(bm, (0.0, 0.0, 53.6), 0.28, LIGHT_R)
    for s in (-1.0, 1.0):
        ball(bm, (s * 6.8, 0.0, 46.25), 0.2, LIGHT_R)
    # rotating radar bar
    rm = bmesh.new()
    strut(rm, (0.0, 0.0, 0.0), (0.0, 0.0, 1.0), 0.14, 0.14, METAL, 8)
    box(rm, (0.0, 0.0, 1.55), (5.2, 0.45, 1.1), METAL, bevel=0.08)
    box(rm, (0.0, 0.0, 1.55), (5.3, 0.12, 0.5), ACCENT2)
    # beacon
    bcn = bmesh.new()
    strut(bcn, (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), 0.16, 0.16, METAL, 8)
    ball(bcn, (0.0, 0.0, 0.8), 0.42, LIGHT_W)
    box(bcn, (0.0, 0.42, 0.8), (0.5, 0.12, 0.5), LIGHT_G)
    return [finish(bm, "Tower", mats), finish(rm, "radar", mats, (0.0, 0.0, 47.7)),
            finish(bcn, "beacon", mats, (0.0, 3.4, 46.0))], 0.0


# ------------------------------------------------------------------ hangar

def build_hangar(mats):
    bm = bmesh.new()
    W, D, Z0, Z1, T = 30.0, 23.0, 8.0, 18.0, 0.5
    N = 24
    DOOR_W, DOOR_H = 22.0, 12.0

    def arc(i, inset=0.0):
        a = PI * (1.0 - i / float(N))
        return ((W - inset) * math.cos(a), Z0 + (Z1 - Z0 - inset) * math.sin(a))
    outer = [arc(i) for i in range(N + 1)]
    inner = [arc(i, T) for i in range(N + 1)]
    ring = lambda y: [(x, y, z) for (x, z) in outer] + [(x, y, z) for (x, z) in reversed(inner)]
    loft(bm, [ring(-D), ring(D)], ROOF)
    for s in (-1.0, 1.0):
        box(bm, (s * (W - 0.3), 0.0, Z0 * 0.5), (0.6, 2 * D, Z0), WALL)
        box(bm, (s * (W + 0.02), 0.0, 5.2), (0.1, 2 * D - 6.0, 1.6), WINDOW)
        box(bm, (s * (W + 0.03), 0.0, 7.3), (0.1, 2 * D, 0.8), ACCENT)
    # back wall and the front wall above the door (both faces)
    back = [[(inner[i][0], D - 0.3, 0.0), (inner[i + 1][0], D - 0.3, 0.0), (inner[i + 1][0], D - 0.3, inner[i + 1][1]),
             (inner[i][0], D - 0.3, inner[i][1])] for i in range(N)]
    quads(bm, back, WALL, ref=(0.0, D - 10.0, 5.0))
    quads(bm, back, WALL, ref=(0.0, D - 10.0, 5.0), inward=True)
    front = []
    for i in range(N):
        xm = (inner[i][0] + inner[i + 1][0]) * 0.5
        zb = 0.0 if abs(xm) > DOOR_W else DOOR_H
        if min(inner[i][1], inner[i + 1][1]) > zb + 0.05:
            front.append([(inner[i][0], -D + 0.3, zb), (inner[i + 1][0], -D + 0.3, zb),
                          (inner[i + 1][0], -D + 0.3, inner[i + 1][1]), (inner[i][0], -D + 0.3, inner[i][1])])
    quads(bm, front, WALL, ref=(0.0, -D + 10.0, 5.0))
    quads(bm, front, WALL, ref=(0.0, -D + 10.0, 5.0), inward=True)
    box(bm, (0.0, -D + 0.05, DOOR_H + 0.3), (2 * DOOR_W + 0.6, 0.5, 0.6), ACCENT)
    for s in (-1.0, 1.0):
        box(bm, (s * (DOOR_W + 0.3), -D + 0.05, DOOR_H * 0.5), (0.6, 0.5, DOOR_H), ACCENT)
        # sliding doors, half open
        box(bm, (s * 26.0, -D - 0.1, DOOR_H * 0.5), (8.0, 0.25, DOOR_H), ACCENT)
        box(bm, (s * 26.0, -D - 0.25, 6.6), (8.0, 0.06, 0.9), WALL)
        box(bm, (s * 22.0, -D - 0.45, DOOR_H * 0.5), (8.0, 0.25, DOOR_H), WALL)
        box(bm, (s * 22.0, -D - 0.6, 6.6), (8.0, 0.06, 0.9), ACCENT2)
        box(bm, (s * 20.0, -D - 0.6, 9.2), (2.4, 0.06, 1.4), WINDOW)
    # floor, guide lines
    box(bm, (0.0, 0.0, 0.04), (2 * W, 2 * D, 0.08), DARK)
    box(bm, (0.0, -D + 5.0, 0.09), (0.3, 10.0, 0.02), YELLOW)
    box(bm, (0.0, 0.0, 0.09), (2 * DOOR_W, 0.3, 0.02), YELLOW)
    # trusses and lights
    for y in (-18.0, -9.0, 0.0, 9.0, 18.0):
        for i in range(12):
            a, b = arc(i * 2, T + 0.35), arc(i * 2 + 2, T + 0.35)
            strut(bm, (a[0], y, a[1]), (b[0], y, b[1]), 0.22, 0.22, METAL, 6, caps=False)
        strut(bm, (-W + 0.6, y, Z0), (W - 0.6, y, Z0), 0.18, 0.18, METAL, 6)
        for x in (-15.0, 0.0, 15.0):
            zc = Z0 + (Z1 - Z0) * math.sqrt(max(0.0, 1.0 - (x / W) ** 2)) - 1.5
            box(bm, (x, y, zc), (3.0, 0.7, 0.2), GLOW)
    # a little clutter
    box(bm, (-24.0, 14.0, 0.9), (1.8, 1.8, 1.8), WOOD)
    box(bm, (-22.0, 15.6, 0.6), (1.2, 1.2, 1.2), WOOD)
    box(bm, (-25.2, 16.4, 0.5), (1.0, 1.0, 1.0), ACCENT)
    box(bm, (24.0, 12.0, 1.2), (3.0, 1.2, 2.4), ACCENT2)
    box(bm, (24.0, 16.0, 0.5), (4.0, 1.2, 1.0), INTERIOR)
    for (x, y) in ((22.0, 4.0), (23.1, 5.0), (22.2, 5.8)):
        strut(bm, (x, y, 0.0), (x, y, 1.0), 0.4, 0.4, ACCENT, 12)
    return [finish(bm, "Hangar", mats)], 0.0


# ------------------------------------------------------------------ jet bridge (reaches out along -Y)

def build_jetbridge(mats):
    bm = bmesh.new()
    box(bm, (0.0, -2.0, 3.2), (4.4, 4.0, 5.6), WALL)
    box(bm, (0.0, -2.0, 4.0), (4.5, 4.1, 1.4), WINDOW)
    box(bm, (0.0, -14.0, 1.75), (2.8, 20.0, 0.3), WALL)
    box(bm, (0.0, -14.0, 4.45), (3.0, 20.0, 0.25), ROOF)
    for s in (-1.0, 1.0):
        box(bm, (s * 1.35, -14.0, 2.35), (0.12, 20.0, 0.9), WALL)
        box(bm, (s * 1.42, -14.0, 2.2), (0.05, 20.0, 0.25), ACCENT)
        quads(bm, [[(s * 1.35, -24.0, 2.8), (s * 1.35, -4.0, 2.8), (s * 1.35, -4.0, 4.33), (s * 1.35, -24.0, 4.33)]], GLASS)
        for i in range(9):
            box(bm, (s * 1.38, -4.0 - 2.5 * i, 3.55), (0.1, 0.12, 1.5), DARK)
        for y in (-18.0, -23.0):
            box(bm, (s * 1.2, y, 0.95), (0.3, 0.3, 1.5), METAL)
            wheel(bm, (s * 1.2, y, 0.4), 0.4, 0.3, DARK)
    box(bm, (0.0, -6.0, 0.9), (1.6, 1.6, 1.8), METAL)
    box(bm, (0.0, -25.5, 3.1), (3.6, 3.2, 3.0), WALL)
    for s in (-1.0, 1.0):
        box(bm, (s * 1.82, -25.5, 3.5), (0.06, 2.2, 1.2), WINDOW)
    box(bm, (0.0, -27.3, 2.9), (3.0, 0.5, 2.6), TYRE)
    ball(bm, (0.0, -27.2, 4.75), 0.14, LIGHT_W)
    return [finish(bm, "JetBridge", mats)], 0.0


# ------------------------------------------------------------------ fuel tank

def build_fuel_tank(mats):
    bm = bmesh.new()
    box(bm, (0.0, 0.0, 0.15), (11.0, 11.0, 0.3), CONCRETE)
    n = 32
    loft(bm, [ngon(0.3, 4.5, n), ngon(11.0, 4.5, n), ngon(11.6, 4.0, n), ngon(12.1, 2.6, n), ngon(12.4, 0.6, n)], WALL)
    loft(bm, [ngon(7.4, 4.53, n), ngon(8.4, 4.53, n)], ACCENT2, cap0=False, cap1=False, closed=True, ref=(0.0, 0.0, 7.9))
    a = 0.6
    ca, sa = math.cos(a), math.sin(a)
    for d in (-0.3, 0.3):
        x, y = 4.62 * ca - d * sa, 4.62 * sa + d * ca
        strut(bm, (x, y, 0.3), (x, y, 11.6), 0.05, 0.05, METAL, 6)
    for k in range(28):
        z = 0.7 + 0.4 * k
        strut(bm, (4.62 * ca + 0.3 * sa, 4.62 * sa - 0.3 * ca, z), (4.62 * ca - 0.3 * sa, 4.62 * sa + 0.3 * ca, z),
              0.03, 0.03, METAL, 5)
    for k in range(16):
        a0, a1 = 2.0 * PI * k / 16, 2.0 * PI * (k + 1) / 16
        strut(bm, (4.3 * math.cos(a0), 4.3 * math.sin(a0), 12.2), (4.3 * math.cos(a1), 4.3 * math.sin(a1), 12.2),
              0.04, 0.04, METAL, 5)
        if k % 2 == 0:
            strut(bm, (4.3 * math.cos(a0), 4.3 * math.sin(a0), 11.2), (4.3 * math.cos(a0), 4.3 * math.sin(a0), 12.2),
                  0.04, 0.04, METAL, 5)
    strut(bm, (4.5, 0.0, 1.0), (6.6, 0.0, 1.0), 0.25, 0.25, METAL, 10)
    box(bm, (6.7, 0.0, 0.8), (0.8, 0.8, 1.0), ACCENT)
    ball(bm, (0.0, 0.0, 12.6), 0.18, LIGHT_R)
    return [finish(bm, "FuelTank", mats)], 0.0


# ------------------------------------------------------------------ apron vehicles

def build_baggage_train(mats):
    bm = bmesh.new()
    box(bm, (0.0, 0.0, 0.65), (1.5, 2.8, 0.7), YELLOW, bevel=0.06)
    box(bm, (0.0, 1.0, 1.15), (1.4, 0.9, 0.4), YELLOW, bevel=0.05)
    box(bm, (0.0, -0.3, 1.2), (1.1, 0.6, 0.3), DARK)
    box(bm, (0.0, -0.75, 1.35), (1.1, 0.12, 0.6), DARK)
    strut(bm, (0.0, 0.35, 1.2), (0.0, 0.15, 1.7), 0.04, 0.04, DARK, 6)
    strut(bm, (-0.3, 0.15, 1.7), (0.3, 0.15, 1.7), 0.035, 0.035, DARK, 6)
    for s in (-1.0, 1.0):
        strut(bm, (s * 0.65, -0.95, 1.0), (s * 0.65, -0.95, 2.05), 0.04, 0.04, METAL, 6)
        ball(bm, (s * 0.5, 1.42, 0.8), 0.1, LIGHT_W, 8)
        for y in (-0.9, 0.9):
            wheel(bm, (s * 0.75, y, 0.33), 0.33, 0.22, DARK)
    strut(bm, (-0.65, -0.95, 2.05), (0.65, -0.95, 2.05), 0.04, 0.04, METAL, 6)
    box(bm, (0.0, 0.0, 1.02), (1.52, 2.82, 0.06), DARK)
    seed = 7
    cols = [ACCENT, ACCENT2, DARK, SEAT, WOOD, WALL]
    for c in range(3):
        y = -3.4 - 3.0 * c
        box(bm, (0.0, y, 0.55), (1.5, 2.4, 0.12), METAL)
        for e in (-1.0, 1.0):
            box(bm, (0.0, y + e * 1.15, 0.95), (1.5, 0.06, 0.8), METAL)
            for sx in (-1.0, 1.0):
                wheel(bm, (sx * 0.65, y + e * 0.8, 0.2), 0.2, 0.14, DARK)
        strut(bm, (0.0, y + 1.2, 0.4), (0.0, y + 1.95, 0.4), 0.04, 0.04, DARK, 6)
        for k in range(5):
            seed = (seed * 1103515245 + 12345) % 2147483648
            w = 0.55 + 0.5 * ((seed >> 8) % 100) / 100.0
            h = 0.35 + 0.45 * ((seed >> 16) % 100) / 100.0
            d = 0.6 + 0.5 * ((seed >> 4) % 100) / 100.0
            px = -0.35 + 0.7 * (((seed >> 12) % 100) / 100.0)
            py = y - 0.8 + 1.6 * (((seed >> 20) % 100) / 100.0)
            box(bm, (px, py, 0.61 + h * 0.5 + (0.3 if k == 4 else 0.0)), (w, d, h), cols[seed % len(cols)], bevel=0.04)
    return [finish(bm, "BaggageTrain", mats)], 0.0


def build_fuel_truck(mats):
    bm = bmesh.new()
    box(bm, (0.0, 0.0, 0.75), (2.2, 9.6, 0.3), DARK)
    box(bm, (0.0, 3.6, 1.75), (2.3, 2.2, 1.9), WALL, bevel=0.1)
    box(bm, (0.0, 4.72, 2.05), (2.0, 0.06, 0.9), WINDOW)
    for s in (-1.0, 1.0):
        box(bm, (s * 1.16, 3.8, 2.05), (0.05, 1.2, 0.8), WINDOW)
        box(bm, (s * 0.8, 4.72, 1.2), (0.3, 0.06, 0.2), LIGHT_W)
        box(bm, (s * 0.9, -4.82, 1.0), (0.3, 0.06, 0.2), LIGHT_R)
        wheel(bm, (s * 1.0, 3.4, 0.5), 0.5, 0.35, DARK)
        wheel(bm, (s * 1.0, -2.6, 0.5), 0.5, 0.35, DARK)
        wheel(bm, (s * 1.0, -3.8, 0.5), 0.5, 0.35, DARK)
    strut(bm, (0.0, -4.4, 2.0), (0.0, 2.2, 2.0), 1.15, 1.15, METAL, 20)
    n = 20
    band = lambda y: [(1.17 * math.cos(2.0 * PI * k / n), y, 2.0 + 1.17 * math.sin(2.0 * PI * k / n)) for k in range(n)]
    loft(bm, [band(-4.0), band(1.8)], ACCENT, cap0=False, cap1=False, closed=True, ref=(0.0, -1.1, 2.0))
    box(bm, (0.0, -1.1, 3.2), (0.8, 3.0, 0.12), DARK)
    return [finish(bm, "FuelTruck", mats)], 0.0


# ------------------------------------------------------------------ windsock

def build_windsock(mats):
    bm = bmesh.new()
    box(bm, (0.0, 0.0, 0.1), (0.6, 0.6, 0.2), CONCRETE)
    strut(bm, (0.0, 0.0, 0.0), (0.0, 0.0, 6.5), 0.08, 0.06, METAL, 8)
    ball(bm, (0.0, 0.0, 6.7), 0.1, LIGHT_R, 8)
    sm = bmesh.new()
    n = 12
    rings = []
    for k in range(6):
        y = 0.25 + 0.75 * k
        r = 0.45 - 0.058 * k
        rings.append([(r * math.cos(2.0 * PI * j / n), y, r * math.sin(2.0 * PI * j / n)) for j in range(n)])
    loft(sm, rings, ACCENT, lambda i, j: ACCENT if i % 2 == 0 else WALL, cap0=False, cap1=False, closed=True,
         ref=(0.0, 2.0, 0.0))
    for j in range(n):
        a0, a1 = 2.0 * PI * j / n, 2.0 * PI * (j + 1) / n
        strut(sm, (0.47 * math.cos(a0), 0.25, 0.47 * math.sin(a0)), (0.47 * math.cos(a1), 0.25, 0.47 * math.sin(a1)),
              0.025, 0.025, METAL, 5)
    return [finish(bm, "Windsock", mats), finish(sm, "sock", mats, (0.0, 0.0, 6.3))], 0.0


BUILDERS = {
    "terminal": build_terminal,
    "tower": build_tower,
    "hangar": build_hangar,
    "jetbridge": build_jetbridge,
    "fuel_tank": build_fuel_tank,
    "baggage_train": build_baggage_train,
    "fuel_truck": build_fuel_truck,
    "windsock": build_windsock,
}


def setup_preview(ground_z, size):
    s = bpy.context.scene
    s.render.engine = 'CYCLES'
    s.cycles.samples = 40
    s.cycles.use_denoising = True
    s.render.resolution_x = 960
    s.render.resolution_y = 540
    w = bpy.data.worlds.new("w")
    s.world = w
    w.use_nodes = True
    nt = w.node_tree
    sky = nt.nodes.new('ShaderNodeTexSky')
    sky.sky_type = 'NISHITA'
    sky.sun_elevation = math.radians(38.0)
    sky.sun_rotation = math.radians(140.0)
    nt.links.new(sky.outputs[0], nt.nodes['Background'].inputs[0])
    nt.nodes['Background'].inputs[1].default_value = 0.07
    g = bmesh.new()
    bmesh.ops.create_grid(g, x_segments=1, y_segments=1, size=size)
    me = bpy.data.meshes.new("ground")
    g.to_mesh(me)
    g.free()
    gm = bpy.data.materials.new("ground")
    gm.use_nodes = True
    b = gm.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.16, 0.16, 0.17, 1.0)
    b.inputs["Roughness"].default_value = 0.6
    me.materials.append(gm)
    ob = bpy.data.objects.new("ground", me)
    ob.location = (0.0, 0.0, ground_z)
    s.collection.objects.link(ob)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    s.collection.objects.link(cam)
    s.camera = cam
    cam.data.clip_end = 20000.0
    return cam


def render_views(cam, out_dir, wid, lo, hi):
    s = bpy.context.scene
    c = (lo + hi) * 0.5
    ln = (hi - lo).length
    views = [
        ("side", (c.x + ln * 1.5 + 2.0, c.y + 0.5, c.z + 0.4), c, 60),
        ("q34", (c.x + ln * 0.8 + 1.0, c.y + ln * 0.95 + 1.0, c.z + ln * 0.45 + 0.6), c, 60),
        ("rear", (c.x - ln * 0.75 - 1.0, c.y - ln * 0.95 - 1.0, c.z + ln * 0.4 + 0.6), c, 60),
    ]
    for name, pos, tgt, lens in views:
        cam.data.lens = lens
        cam.data.clip_start = 0.05
        cam.location = pos
        d = Vector(tgt) - Vector(pos)
        cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
        s.render.filepath = os.path.join(out_dir, "%s_%s.png" % (wid, name))
        bpy.ops.render.render(write_still=True)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    render = "--no-render" not in argv
    ids = [a for a in argv if not a.startswith("--")] or list(BUILDERS.keys())
    out_models = os.path.join(ROOT, "assets", "models", "landmarks")
    out_prev = os.path.join(ROOT, ".vibe", "out", "airport")
    os.makedirs(out_models, exist_ok=True)
    os.makedirs(out_prev, exist_ok=True)
    for wid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        mats = make_mats()
        objs, ground_z = BUILDERS[wid](mats)
        tris = 0
        lo = Vector((1e9, 1e9, 1e9))
        hi = Vector((-1e9, -1e9, -1e9))
        for o in objs:
            if o.type != 'MESH':
                continue
            o.data.calc_loop_triangles()
            tris += len(o.data.loop_triangles)
            for v in o.data.vertices:
                for k in range(3):
                    lo[k] = min(lo[k], v.co[k] + o.location[k])
                    hi[k] = max(hi[k], v.co[k] + o.location[k])
        if render:
            cam = setup_preview(ground_z, max(60.0, (hi - lo).length * 3.0))
            render_views(cam, out_prev, wid, lo, hi)
            for o in list(bpy.context.scene.objects):
                if o not in objs:
                    bpy.data.objects.remove(o)
        for o in bpy.context.scene.objects:
            o.select_set(o in objs)
        path = os.path.join(out_models, wid + ".glb")
        bpy.ops.export_scene.gltf(filepath=path, export_format='GLB', use_selection=True, export_yup=True,
                                  export_apply=False, export_materials='EXPORT', export_normals=True,
                                  export_cameras=False, export_lights=False, export_animations=False)
        print("AIRPORT %s tris=%d size=%.0f kB box=(%.2f, %.2f, %.2f) z=[%.2f, %.2f]" % (
            wid, tris, os.path.getsize(path) / 1024.0, hi.x - lo.x, hi.y - lo.y, hi.z - lo.z, lo.z, hi.z))


if __name__ == "__main__":
    main()
