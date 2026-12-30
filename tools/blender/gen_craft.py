"""Procedural aircraft and boat generator for NEON TIDE (Blender 4.3, headless).

    blender -b --python tools/blender/gen_craft.py -- [ids...] [--no-render]

Writes assets/models/aircraft/<id>.glb (plane_prop, plane_jet, helicopter, boat_speed, boat_cabin,
boat_ski) and preview renders to .vibe/out/craft/.

Convention: nose / bow towards +Y, up +Z, right +X (after the glTF Y-up export the nose points to -Z
in Godot).  The origin is the body origin the physics classes use; wheels and skids touch
z = -gear_height, a boat's waterline is z = -0.3.  Child objects: "propeller" (spins about its local Y
here = local Z in Godot), "rotor_main" (local Z here = local Y in Godot), "rotor_tail" (local X);
empties "seat_0", "seat_1" (hip points) and "exit" (where the pilot steps out).
"""
import bpy
import bmesh
import math
import os
import sys
from mathutils import Vector, Matrix

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
PI = math.pi

(WHITE, ACCENT, ACCENT2, GLASS, METAL, DARK, TYRE, LIGHT_R, LIGHT_G, LIGHT_W, INTERIOR, CHROME, WOOD,
 SEAT) = range(14)


def make_mats(paint, accent, accent2):
    # name, base colour, metallic, roughness, emission, emission strength, alpha
    defs = [
        ("paint", paint, 0.15, 0.30, None, 0.0, 1.0),
        ("paint2", accent, 0.15, 0.32, None, 0.0, 1.0),
        ("paint3", accent2, 0.15, 0.32, None, 0.0, 1.0),
        ("glass", (0.03, 0.06, 0.09), 0.0, 0.05, None, 0.0, 0.42),
        ("metal", (0.56, 0.58, 0.61), 0.9, 0.34, None, 0.0, 1.0),
        ("dark", (0.035, 0.035, 0.04), 0.0, 0.6, None, 0.0, 1.0),
        ("tyre", (0.02, 0.02, 0.022), 0.0, 0.88, None, 0.0, 1.0),
        ("light_red", (0.8, 0.05, 0.05), 0.0, 0.3, (1.0, 0.06, 0.05), 5.0, 1.0),
        ("light_green", (0.05, 0.7, 0.2), 0.0, 0.3, (0.06, 1.0, 0.25), 5.0, 1.0),
        ("light_white", (1.0, 1.0, 1.0), 0.0, 0.3, (1.0, 0.95, 0.85), 7.0, 1.0),
        ("interior", (0.15, 0.16, 0.18), 0.0, 0.8, None, 0.0, 1.0),
        ("chrome", (0.82, 0.82, 0.84), 1.0, 0.12, None, 0.0, 1.0),
        ("wood", (0.46, 0.29, 0.15), 0.0, 0.55, None, 0.0, 1.0),
        ("seat", (0.86, 0.82, 0.74), 0.0, 0.7, None, 0.0, 1.0),
    ]
    out = []
    for name, col, metal, rough, emit, estr, alpha in defs:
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

def sgn(v):
    return -1.0 if v < 0.0 else 1.0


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


def ring(y, rx, rz, cz, n=24, p=2.0, cx=0.0):
    """Superellipse in the XZ plane at depth y (p = 2 ellipse, larger = boxier)."""
    pts = []
    for k in range(n):
        a = 2.0 * PI * k / n
        c, sn = math.cos(a), math.sin(a)
        pts.append((cx + rx * sgn(c) * abs(c) ** (2.0 / p), y, cz + rz * sgn(sn) * abs(sn) ** (2.0 / p)))
    return pts


PROFILE = [(0.0, 0.0), (0.06, 0.36), (0.28, 0.6), (0.62, 0.46), (1.0, 0.07), (1.0, -0.07), (0.62, -0.3),
           (0.28, -0.4), (0.06, -0.3)]


def airfoil(x, y_le, z, chord, thick):
    """Wing section in the plane x = const: leading edge at y_le, chord towards -Y."""
    return [(x, y_le - u * chord, z + v * thick) for (u, v) in PROFILE]


def fin_ring(z, y_le, chord, thick, x=0.0):
    """Fin section in the plane z = const (thickness along X)."""
    return [(x + v * thick, y_le - u * chord, z) for (u, v) in PROFILE]


def wing(part, secs, mat=WHITE, mat_fn=None):
    """secs: (x, y_le, z, chord, thick) from one tip to the other."""
    loft(part, [airfoil(*s) for s in secs], mat, mat_fn)


def fin(part, secs, mat=WHITE, mat_fn=None, x=0.0):
    """secs: (z, y_le, chord, thick) from the base to the top; x is the centre plane."""
    loft(part, [fin_ring(s[0], s[1], s[2], s[3], x) for s in secs], mat, mat_fn)


def box(part, c, size, mat=WHITE, bevel=0.0, rot=None):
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


def tube_y(part, y0, y1, r0, r1, x, z, mat=METAL, segs=16):
    strut(part, (x, y0, z), (x, y1, z), r0, r1, mat, segs)


def post(part, x, y, z0, z1, r0, r1, mat=METAL, segs=14):
    strut(part, (x, y, z0), (x, y, z1), r0, r1, mat, segs)


def cyl_x(part, x0, x1, r, y, z, mat=METAL, segs=16):
    strut(part, (x0, y, z), (x1, y, z), r, r, mat, segs)


def ball(part, c, r, mat=METAL, scale=(1.0, 1.0, 1.0), segs=16):
    s = bmesh.new()
    bmesh.ops.create_uvsphere(s, u_segments=segs, v_segments=max(8, segs // 2), radius=r)
    for v in s.verts:
        v.co.x *= scale[0]
        v.co.y *= scale[1]
        v.co.z *= scale[2]
    bmesh.ops.transform(s, matrix=Matrix.Translation(Vector(c)), verts=s.verts[:])
    merge(part, s, mat)


def wheel(part, c, r, w, hub=METAL):
    """Wheel with its axle along X."""
    cx, cy, cz = c
    rings = []
    for dx, rr in ((-0.5, 0.82), (-0.36, 1.0), (0.36, 1.0), (0.5, 0.82)):
        rings.append([(cx + dx * w, cy + rr * r * math.cos(2.0 * PI * k / 18), cz + rr * r * math.sin(2.0 * PI * k / 18))
                      for k in range(18)])
    loft(part, rings, TYRE)
    cyl_x(part, cx - w * 0.53, cx + w * 0.53, r * 0.5, cy, cz, hub, 12)


def polyline(part, pts, r, mat=METAL, segs=8):
    for i in range(len(pts) - 1):
        strut(part, pts[i], pts[i + 1], r, r, mat, segs)
    for p in pts:
        ball(part, p, r, mat, segs=8)


def blade(part, rings, mat=DARK, tip_mat=None):
    """Propeller blade: rings are lists of (span, chord, thickness, twist_deg) along +Z, mirrored to -Z."""
    for zs in (1.0, -1.0):
        rr = []
        for span, chord, th, tw in rings:
            pts = []
            ct, st = math.cos(math.radians(tw)), math.sin(math.radians(tw))
            for u, v in ((0.5, 0.0), (0.2, 0.5), (-0.35, 0.5), (-0.5, 0.0), (-0.35, -0.5), (0.2, -0.5)):
                x0, y0 = u * chord, v * th
                pts.append((x0 * ct - y0 * st, x0 * st + y0 * ct, span * zs))
            rr.append(pts)
        loft(part, rr, mat, (lambda i, j: tip_mat if (tip_mat is not None and i == len(rings) - 2) else mat))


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


def empty(name, loc):
    e = bpy.data.objects.new(name, None)
    e.empty_display_size = 0.2
    e.location = loc
    bpy.context.scene.collection.objects.link(e)
    return e


def cabin_shell(part, secs, n, mat_fn, inset=0.035):
    """Inner wall of a glazed cabin, so the far side is seen through the windows."""
    inner = [(s[0], max(s[1] - inset, 0.02), max(s[2] - inset, 0.02), s[3], s[4]) for s in secs]
    rings = [ring(s[0], s[1], s[2], s[3], n, s[4]) for s in inner]
    loft(part, rings, INTERIOR, mat_fn, cap0=False, cap1=False, closed=True, ref=(0.0, 0.0, 0.0), inward=True)


# ------------------------------------------------------------------ Duster 250 (prop plane)

def build_plane_prop(mats):
    bm = bmesh.new()
    N = 28
    # y, rx, rz, cz, p
    secs = [
        (3.74, 0.40, 0.42, -0.08, 2.4),
        (3.10, 0.54, 0.50, -0.04, 2.4),
        (2.05, 0.61, 0.54, 0.00, 2.8),
        (1.25, 0.65, 0.74, 0.14, 3.2),
        (-0.35, 0.64, 0.74, 0.14, 3.2),
        (-1.30, 0.50, 0.58, 0.14, 2.6),
        (-2.60, 0.28, 0.38, 0.17, 2.2),
        (-3.70, 0.14, 0.24, 0.22, 2.0),
        (-4.28, 0.05, 0.12, 0.26, 2.0),
    ]

    def fus(i, j):
        if j < 0:
            return DARK if i == 0 else WHITE
        if i == 2 and 2 <= j <= 11:
            return GLASS                       # windshield
        if i == 3 and j in (0, 1, 12, 13):
            return GLASS                       # side windows
        if i in (1, 2) and 5 <= j <= 8:
            return DARK                        # anti-glare panel on the cowling
        if j in (27, 14) and 1 <= i <= 7:
            return ACCENT                      # cheat line
        return WHITE

    loft(bm, [ring(s[0], s[1], s[2], s[3], N, s[4]) for s in secs], WHITE, fus)
    cabin_shell(bm, secs[2:5], N, fus)
    # engine cowl
    box(bm, (0.21, 3.75, -0.10), (0.20, 0.05, 0.15), DARK, bevel=0.01)
    box(bm, (-0.21, 3.75, -0.10), (0.20, 0.05, 0.15), DARK, bevel=0.01)
    strut(bm, (0.26, 3.0, -0.50), (0.30, 2.55, -0.66), 0.045, 0.045, METAL)
    # wing: flat centre section, dihedral outside, accent tips
    wsec = [(-5.5, 1.25, 1.08, 1.15, 0.12), (-4.3, 1.36, 1.03, 1.26, 0.15), (-0.62, 1.60, 0.93, 1.70, 0.22),
            (0.62, 1.60, 0.93, 1.70, 0.22), (4.3, 1.36, 1.03, 1.26, 0.15), (5.5, 1.25, 1.08, 1.15, 0.12)]
    wing(bm, wsec, WHITE, lambda i, j: ACCENT if i in (0, 4) else WHITE)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 0.60, 0.85, -0.42), (sx * 2.70, 0.80, 0.93), 0.045, 0.04, WHITE)
        ball(bm, (sx * 5.5, 0.95, 1.09), 0.05, LIGHT_R if sx < 0 else LIGHT_G)
        box(bm, (sx * 2.95, 0.55, 0.86), (1.9, 0.5, 0.02), ACCENT2)          # flap
    ball(bm, (-2.0, 1.50, 1.00), 0.07, LIGHT_W)
    strut(bm, (-3.2, 1.2, 0.92), (-3.2, 1.55, 0.90), 0.012, 0.012, METAL, 6)
    # tail
    wing(bm, [(-1.75, -3.66, 0.31, 0.60, 0.06), (0.0, -3.45, 0.30, 0.98, 0.09), (1.75, -3.66, 0.31, 0.60, 0.06)],
         WHITE, lambda i, j: ACCENT if j in (3, 5) else WHITE)
    fin(bm, [(0.30, -3.20, 1.10, 0.11), (0.95, -3.60, 0.78, 0.09), (1.46, -3.92, 0.52, 0.06)], WHITE,
        lambda i, j: ACCENT if j in (3, 5) else WHITE)
    ball(bm, (0.0, -4.0, 1.49), 0.045, LIGHT_R)
    post(bm, 0.0, -0.7, 0.88, 1.12, 0.012, 0.008, DARK, 6)
    post(bm, 0.0, -2.2, 0.52, 0.80, 0.012, 0.008, DARK, 6)
    # landing gear (wheels touch z = -1.55)
    strut(bm, (0.0, 3.1, -0.48), (0.0, 3.1, -1.14), 0.05, 0.045, METAL)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 0.085, 3.1, -1.12), (sx * 0.085, 3.1, -1.36), 0.02, 0.02, METAL, 6)
    wheel(bm, (0.0, 3.1, -1.36), 0.19, 0.11)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 0.52, -0.95, -0.44), (sx * 2.34, -1.2, -1.22), 0.07, 0.05, WHITE)
        wheel(bm, (sx * 2.42, -1.2, -1.31), 0.24, 0.15)
        ball(bm, (sx * 2.42, -1.12, -1.26), 0.5, ACCENT, scale=(0.26, 0.86, 0.40))
        box(bm, (sx * 0.72, 0.45, -0.66), (0.16, 0.34, 0.03), METAL)       # step
    # cabin floor and seats (seen through the windows)
    box(bm, (0.0, 0.45, -0.48), (1.16, 2.2, 0.05), INTERIOR)
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.33, 0.45, -0.30), (0.46, 0.46, 0.12), SEAT, bevel=0.03)
        box(bm, (sx * 0.33, 0.20, 0.02), (0.44, 0.10, 0.56), SEAT, bevel=0.03)
    box(bm, (0.0, 1.22, 0.05), (1.14, 0.20, 0.34), INTERIOR, bevel=0.04)
    cyl_x(bm, -0.02, 0.02, 0.17, 0.98, 0.12, DARK, 14)                     # control yoke
    strut(bm, (-0.33, 1.12, 0.12), (-0.33, 0.99, 0.12), 0.02, 0.02, DARK, 6)

    body = finish(bm, "Body", mats)
    # propeller: hub at the nose, blades in the XZ plane
    pb = bmesh.new()
    tube_y(pb, 0.0, 0.30, 0.20, 0.03, 0.0, 0.0, ACCENT2, 16)
    blade(pb, [(0.10, 0.10, 0.05, 40.0), (0.30, 0.17, 0.035, 28.0), (0.65, 0.15, 0.02, 16.0),
               (0.92, 0.11, 0.012, 10.0), (0.97, 0.05, 0.008, 8.0)], DARK, ACCENT)
    prop = finish(pb, "propeller", mats, (0.0, 3.78, -0.08))
    objs = [body, prop, empty("seat_0", (-0.33, 0.55, -0.10)), empty("seat_1", (0.33, 0.55, -0.10)),
            empty("exit", (-1.7, 0.4, -1.55))]
    return objs, -1.55


# ------------------------------------------------------------------ Vector X (jet)

def build_plane_jet(mats):
    bm = bmesh.new()
    N = 32
    secs = [
        (8.48, 0.05, 0.05, -0.22, 2.0),
        (8.05, 0.40, 0.36, -0.18, 2.0),
        (7.30, 0.72, 0.66, -0.10, 2.1),
        (6.40, 0.95, 0.90, -0.02, 2.3),
        (5.40, 1.05, 1.02, 0.02, 2.5),
        (4.20, 1.08, 1.06, 0.03, 2.6),
        (-2.80, 1.08, 1.06, 0.03, 2.6),
        (-4.40, 0.92, 0.94, 0.10, 2.4),
        (-6.20, 0.56, 0.62, 0.26, 2.2),
        (-7.80, 0.26, 0.32, 0.40, 2.0),
        (-8.50, 0.06, 0.10, 0.46, 2.0),
    ]

    def fus(i, j):
        if j < 0:
            return METAL if i == len(secs) - 2 else WHITE
        if i in (2, 3) and 3 <= j <= 12:
            return GLASS                       # cockpit glazing
        if j in (31, 16) and 1 <= i <= 8:
            return ACCENT                      # cheat line
        if j in (30, 17) and 2 <= i <= 7:
            return ACCENT2
        return WHITE

    loft(bm, [ring(s[0], s[1], s[2], s[3], N, s[4]) for s in secs], WHITE, fus)
    cabin_shell(bm, secs[2:6], N, fus)
    for y in (3.3, 2.2, 1.1, 0.0, -1.1):
        for sx in (-1.0, 1.0):
            cyl_x(bm, sx * 1.06, sx * 1.095, 0.20, y, 0.34, GLASS, 16)
            cyl_x(bm, sx * 1.045, sx * 1.07, 0.245, y, 0.34, METAL, 16)
    # wings: swept, with winglets
    wsec = [(-6.5, -3.05, -0.12, 0.80, 0.08), (-5.6, -2.50, -0.22, 1.25, 0.14), (-1.0, 1.40, -0.62, 3.60, 0.36),
            (1.0, 1.40, -0.62, 3.60, 0.36), (5.6, -2.50, -0.22, 1.25, 0.14), (6.5, -3.05, -0.12, 0.80, 0.08)]
    wing(bm, wsec, WHITE, lambda i, j: ACCENT if i in (0, 4) else WHITE)
    for sx in (-1.0, 1.0):
        loft(bm, [airfoil(sx * 6.5, -3.05, -0.12, 0.80, 0.08), airfoil(sx * 6.62, -3.70, 0.85, 0.42, 0.05)], ACCENT2)
        ball(bm, (sx * 6.52, -3.2, -0.10), 0.06, LIGHT_R if sx < 0 else LIGHT_G)
        ball(bm, (sx * 0.9, 1.42, -0.60), 0.08, LIGHT_W)
    ball(bm, (0.0, 0.6, -0.86), 1.0, WHITE, scale=(1.22, 2.9, 0.42))            # wing root fairing
    # engines on pylons
    for sx in (-1.0, 1.0):
        rings = [ring(y, r, r, 0.52, 18, 2.0, sx * 1.64) for (y, r) in
                 ((-5.32, 0.20), (-5.00, 0.36), (-4.20, 0.50), (-2.35, 0.50), (-2.02, 0.42), (-1.94, 0.33))]
        loft(bm, rings, WHITE, lambda i, j: DARK if j < 0 else (METAL if i >= 3 else (DARK if i == 0 else WHITE)))
        box(bm, (sx * 1.22, -3.45, 0.50), (0.56, 1.9, 0.14), WHITE, bevel=0.03)
    # T-tail
    fin(bm, [(0.55, -5.30, 2.55, 0.22), (1.90, -6.45, 1.85, 0.16), (3.05, -7.35, 1.30, 0.12)], WHITE,
        lambda i, j: ACCENT if j in (3, 5) else WHITE)
    wing(bm, [(-2.5, -7.50, 3.08, 0.80, 0.07), (-0.3, -6.90, 3.05, 1.55, 0.12), (0.3, -6.90, 3.05, 1.55, 0.12),
             (2.5, -7.50, 3.08, 0.80, 0.07)], WHITE, lambda i, j: ACCENT if i in (0, 2) else WHITE)
    ball(bm, (0.0, -7.55, 3.07), 0.5, WHITE, scale=(0.22, 1.7, 0.22))
    ball(bm, (0.0, -7.6, 3.30), 0.06, LIGHT_R)
    ball(bm, (0.0, -8.52, 0.46), 0.05, LIGHT_W)
    post(bm, 0.0, -1.0, 1.08, 1.42, 0.02, 0.012, DARK, 6)
    # landing gear (wheels touch z = -2.05)
    strut(bm, (0.0, 6.12, -0.86), (0.0, 6.12, -1.56), 0.06, 0.05, METAL)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 0.11, 6.12, -1.54), (sx * 0.11, 6.12, -1.78), 0.025, 0.025, METAL, 6)
    wheel(bm, (0.0, 6.12, -1.78), 0.27, 0.16)
    ball(bm, (0.0, 6.22, -1.30), 0.07, LIGHT_W)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 2.86, -2.38, -0.42), (sx * 2.86, -2.38, -1.50), 0.075, 0.06, METAL)
        wheel(bm, (sx * 2.86, -2.38, -1.71), 0.34, 0.22)
        box(bm, (sx * 2.86, -2.38, -0.72), (0.05, 0.9, 0.5), WHITE)
        strut(bm, (sx * 2.86, -2.38, -0.9), (sx * 2.0, -2.2, -0.55), 0.03, 0.03, METAL, 6)
    # cockpit floor, seats and panel
    box(bm, (0.0, 5.6, -0.80), (1.7, 2.4, 0.05), INTERIOR)
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.42, 5.55, -0.52), (0.52, 0.5, 0.14), SEAT, bevel=0.03)
        box(bm, (sx * 0.42, 5.26, -0.05), (0.50, 0.12, 0.80), SEAT, bevel=0.03)
    box(bm, (0.0, 6.55, -0.18), (1.5, 0.22, 0.5), INTERIOR, bevel=0.05)
    objs = [finish(bm, "Body", mats), empty("seat_0", (-0.42, 5.55, -0.36)), empty("seat_1", (0.42, 5.55, -0.36)),
            empty("exit", (-2.3, 5.0, -2.05))]
    return objs, -2.05


# ------------------------------------------------------------------ Mosca 4 (helicopter)

def build_helicopter(mats):
    bm = bmesh.new()
    N = 28
    secs = [
        (2.28, 0.06, 0.06, -0.16, 2.0),
        (2.05, 0.42, 0.40, -0.14, 2.0),
        (1.55, 0.78, 0.66, -0.04, 2.2),
        (0.85, 1.00, 0.78, 0.08, 2.5),
        (0.05, 1.06, 0.80, 0.10, 2.8),
        (-0.75, 0.92, 0.74, 0.12, 2.6),
        (-1.35, 0.52, 0.52, 0.20, 2.3),
        (-1.85, 0.26, 0.28, 0.30, 2.0),
    ]

    def fus(i, j):
        if j < 0:
            return WHITE
        if i in (1, 2) and 1 <= j <= 13:
            return GLASS                       # bubble canopy
        if i == 3 and j in (0, 1, 2, 11, 12, 13):
            return GLASS                       # door windows
        if i == 4 and j in (0, 1, 12, 13):
            return GLASS
        if 15 <= j <= 26:
            return ACCENT                      # belly
        return WHITE

    loft(bm, [ring(s[0], s[1], s[2], s[3], N, s[4]) for s in secs], WHITE, fus)
    cabin_shell(bm, secs[1:6], N, fus)
    loft(bm, [ring(y, r, r, cz, 12) for (y, r, cz) in ((-1.70, 0.22, 0.30), (-2.8, 0.16, 0.36), (-4.05, 0.10, 0.42))],
         ACCENT)
    fin(bm, [(0.30, -3.50, 0.78, 0.07), (1.38, -4.02, 0.42, 0.05)], ACCENT)
    fin(bm, [(-0.16, -3.62, 0.50, 0.05), (0.30, -3.50, 0.78, 0.07)], WHITE)
    wing(bm, [(-0.85, -3.08, 0.44, 0.42, 0.05), (0.85, -3.08, 0.44, 0.42, 0.05)], WHITE)
    ball(bm, (0.0, -0.35, 0.93), 0.5, WHITE, scale=(1.0, 1.9, 0.42))             # engine cowl
    post(bm, 0.0, 0.15, 0.86, 1.27, 0.07, 0.06, METAL)
    strut(bm, (0.30, -1.15, 0.55), (0.44, -1.72, 0.62), 0.075, 0.085, DARK)
    strut(bm, (-0.30, -1.15, 0.55), (-0.44, -1.72, 0.62), 0.075, 0.085, DARK)
    # skids (touch z = -0.95)
    for sx in (-1.0, 1.0):
        polyline(bm, [(sx * 0.99, -1.92, -0.91), (sx * 0.99, 1.75, -0.91), (sx * 0.99, 2.15, -0.70)], 0.04, DARK)
        for y in (-0.95, 0.95):
            polyline(bm, [(sx * 0.45, y, -0.56), (sx * 0.80, y, -0.66), (sx * 0.99, y, -0.91)], 0.032, DARK)
        ball(bm, (sx * 0.99, 1.9, -0.80), 0.035, LIGHT_R if sx < 0 else LIGHT_G)
    ball(bm, (0.0, 1.72, -0.66), 0.10, LIGHT_W)
    strut(bm, (0.0, 1.72, -0.52), (0.0, 1.72, -0.62), 0.03, 0.03, METAL, 6)
    ball(bm, (0.0, -3.95, 1.42), 0.04, LIGHT_R)
    post(bm, 0.0, -2.4, 0.50, 0.86, 0.012, 0.008, DARK, 6)
    # cabin floor, seats and panel
    box(bm, (0.0, 0.55, -0.56), (1.8, 2.3, 0.05), INTERIOR)
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.38, 0.50, -0.34), (0.48, 0.46, 0.12), SEAT, bevel=0.03)
        box(bm, (sx * 0.38, 0.26, 0.02), (0.46, 0.10, 0.62), SEAT, bevel=0.03)
    box(bm, (0.0, 1.22, -0.12), (1.3, 0.26, 0.36), INTERIOR, bevel=0.05)
    cyl_x(bm, 0.36, 0.40, 0.15, 0.98, -0.02, DARK, 14)
    strut(bm, (0.38, 1.08, -0.02), (0.38, 0.99, -0.02), 0.02, 0.02, DARK, 6)
    strut(bm, (0.0, 0.80, -0.50), (0.0, 0.80, 0.10), 0.018, 0.018, DARK, 6)    # cyclic stick

    body = finish(bm, "Body", mats)
    # main rotor (local Z axis)
    rb = bmesh.new()
    post(rb, 0.0, 0.0, -0.05, 0.09, 0.13, 0.11, METAL)
    for k in range(4):
        rot = Matrix.Rotation(k * PI * 0.5, 4, 'Z')
        s = bmesh.new()
        rr = []
        for span, chord, th in ((0.22, 0.16, 0.035), (0.95, 0.27, 0.03), (4.02, 0.27, 0.022), (4.2, 0.17, 0.012)):
            rr.append([(span, u * chord, v * th) for (u, v) in ((0.5, 0.0), (0.25, 0.5), (-0.4, 0.5), (-0.5, 0.0),
                                                               (-0.4, -0.5), (0.25, -0.5))])
        loft(s, rr, DARK, lambda i, j: ACCENT if i == 2 else DARK)
        bmesh.ops.transform(s, matrix=rot, verts=s.verts[:])
        me = bpy.data.meshes.new("tmp")
        s.to_mesh(me)
        s.free()
        rb.from_mesh(me)
        bpy.data.meshes.remove(me)
    rotor = finish(rb, "rotor_main", mats, (0.0, 0.15, 1.30))
    # tail rotor (local X axis)
    tb = bmesh.new()
    cyl_x(tb, -0.06, 0.06, 0.05, 0.0, 0.0, METAL, 10)
    blade(tb, [(0.06, 0.07, 0.02, 0.0), (0.30, 0.12, 0.014, 0.0), (0.66, 0.11, 0.01, 0.0), (0.72, 0.06, 0.008, 0.0)],
          DARK, ACCENT)
    # the blade helper builds along Z with the chord on X: turn it into the YZ plane
    for v in tb.verts:
        x, y, z = v.co
        v.co = (y, x, z)
    trotor = finish(tb, "rotor_tail", mats, (-0.22, -3.95, 0.95))
    objs = [body, rotor, trotor, empty("seat_0", (0.38, 0.50, -0.20)), empty("seat_1", (-0.38, 0.50, -0.20)),
            empty("exit", (-1.7, 0.3, -0.95))]
    return objs, -0.95


# ------------------------------------------------------------------ boats

def hull_at(table, y):
    """Interpolated hull station (bg, zg, bc, zc, zk) at depth y."""
    if y <= table[0][0]:
        return table[0][1:]
    for i in range(len(table) - 1):
        a, b = table[i], table[i + 1]
        if y <= b[0]:
            t = (y - a[0]) / (b[0] - a[0])
            return tuple(a[k] + (b[k] - a[k]) * t for k in range(1, 6))
    return table[-1][1:]


def hull_ring(st):
    bg, zg, bc, zc, zk = st
    return [(-bg, zg), (-bc, zc), (-0.03, zk), (0.03, zk), (bc, zc), (bg, zg)]


def build_hull(part, table, stripe_from=1):
    """Open hull shell, transom and a stripe just under the gunwale."""
    rings = [[(x, t[0], z) for (x, z) in hull_ring(t[1:])] for t in table]
    loft(part, rings, WHITE, lambda i, j: ACCENT if (j in (0, 4) and i >= stripe_from) else WHITE,
         cap0=False, cap1=False, closed=False, ref=(0.0, 0.0, 0.3))
    s = bmesh.new()
    vs = [s.verts.new((x, table[0][0], z)) for (x, z) in hull_ring(table[0][1:])]
    s.faces.new(vs).material_index = WHITE
    merge(part, s, None, False, False, (0.0, 0.0, 0.3))


def deck(part, table, ys, mat=WOOD, crown=0.05):
    rings = []
    for y in ys:
        bg, zg = hull_at(table, y)[0:2]
        rings.append([(-bg, y, zg), (0.0, y, zg + crown), (bg, y, zg)])
    loft(part, rings, mat, cap0=False, cap1=False, closed=False, ref=(0.0, 0.0, -5.0))


def liner(part, table, ys, floor=-0.12, wall=0.12, mat=INTERIOR):
    """Cockpit well: inner walls and floor, with a bulkhead at both ends."""
    rings = []
    for y in ys:
        bg, zg, bc = hull_at(table, y)[0:3]
        rings.append([(-(bg - wall), y, zg), (-(bc - wall * 0.6), y, floor), ((bc - wall * 0.6), y, floor),
                      (bg - wall, y, zg)])
    loft(part, rings, mat, cap0=False, cap1=False, closed=False, ref=(0.0, 0.0, 0.4), inward=True)
    for y in (ys[0], ys[-1]):
        bg, zg, bc = hull_at(table, y)[0:3]
        s = bmesh.new()
        vs = [s.verts.new(p) for p in ((-(bg - wall), y, zg), (-(bc - wall * 0.6), y, floor),
                                       ((bc - wall * 0.6), y, floor), (bg - wall, y, zg))]
        s.faces.new(vs).material_index = mat
        merge(part, s, None, False, False, (0.0, (ys[0] + ys[-1]) * 0.5, 0.4), inward=(y == ys[0]))
    # gunwale rim between the hull and the well
    outer = [[(sgn * hull_at(table, y)[0], y, hull_at(table, y)[1]) for y in ys] for sgn in (-1.0, 1.0)]
    for side in outer:
        inner = [(x - sgn(x) * wall, y, z) for (x, y, z) in side]
        loft(part, [side, inner], WHITE, cap0=False, cap1=False, closed=False, ref=(0.0, 0.0, -5.0))


def build_boat_speed(mats):
    bm = bmesh.new()
    # y, bg, zg, bc, zc, zk
    table = [
        (-3.50, 1.22, 0.30, 1.02, -0.42, -0.62),
        (-2.00, 1.28, 0.30, 1.05, -0.44, -0.68),
        (-0.50, 1.30, 0.32, 1.02, -0.42, -0.72),
        (1.00, 1.22, 0.36, 0.86, -0.32, -0.66),
        (2.20, 0.95, 0.42, 0.52, -0.12, -0.48),
        (3.00, 0.55, 0.50, 0.20, 0.14, -0.16),
        (3.50, 0.06, 0.58, 0.03, 0.42, 0.30),
    ]
    build_hull(bm, table)
    deck(bm, table, [0.95, 1.6, 2.2, 2.7, 3.1, 3.5])
    liner(bm, table, [-3.30, -2.0, -0.5, 0.95])
    deck(bm, table, [-3.5, -3.30], WHITE, 0.0)
    box(bm, (0.0, -3.08, 0.40), (2.0, 0.72, 0.16), SEAT, bevel=0.05)            # sun pad
    box(bm, (0.0, -3.74, 0.02), (2.1, 0.46, 0.06), WHITE, bevel=0.02)           # swim platform
    box(bm, (0.0, -3.62, -0.42), (0.30, 0.42, 0.56), DARK, bevel=0.04)           # stern drive
    # seats
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.52, 0.12, 0.04), (0.54, 0.52, 0.30), SEAT, bevel=0.05)
        box(bm, (sx * 0.52, -0.17, 0.40), (0.52, 0.12, 0.58), SEAT, bevel=0.05,
            rot=Matrix.Rotation(math.radians(-12.0), 4, 'X'))
    box(bm, (0.0, -2.15, 0.04), (1.96, 0.52, 0.30), SEAT, bevel=0.05)
    box(bm, (0.0, -2.44, 0.36), (1.96, 0.12, 0.50), SEAT, bevel=0.05,
        rot=Matrix.Rotation(math.radians(-10.0), 4, 'X'))
    box(bm, (0.0, 0.74, 0.22), (2.2, 0.24, 0.30), INTERIOR, bevel=0.05)          # dash
    strut(bm, (-0.52, 0.64, 0.36), (-0.52, 0.52, 0.42), 0.02, 0.02, DARK, 6)
    tube_y(bm, 0.50, 0.53, 0.17, 0.17, -0.52, 0.42, DARK, 14)
    # windshield with a chrome frame
    lo = [(-1.12, 0.98, 0.40), (-0.6, 1.08, 0.42), (0.0, 1.12, 0.43), (0.6, 1.08, 0.42), (1.12, 0.98, 0.40)]
    hi = [(-0.98, 0.56, 0.86), (-0.52, 0.62, 0.90), (0.0, 0.64, 0.92), (0.52, 0.62, 0.90), (0.98, 0.56, 0.86)]
    loft(bm, [lo, hi], GLASS, cap0=False, cap1=False, closed=False, ref=(0.0, -3.0, 0.5))
    polyline(bm, hi, 0.016, CHROME, 6)
    polyline(bm, [lo[0], hi[0]], 0.016, CHROME, 6)
    polyline(bm, [lo[-1], hi[-1]], 0.016, CHROME, 6)
    # bow rail and cleats
    for sx in (-1.0, 1.0):
        pts = []
        for y in (1.3, 2.0, 2.7, 3.2, 3.44):
            bg, zg = hull_at(table, y)[0:2]
            pts.append((sx * (bg - 0.04), y, zg + 0.24))
        polyline(bm, pts, 0.014, CHROME, 6)
        for y in (1.3, 2.0, 2.7, 3.2):
            strut(bm, (sx * (hull_at(table, y)[0] - 0.04), y, hull_at(table, y)[1]),
                  (sx * (hull_at(table, y)[0] - 0.04), y, hull_at(table, y)[1] + 0.24), 0.012, 0.012, CHROME, 6)
        ball(bm, (sx * 0.62, 3.02, 0.54), 0.035, LIGHT_R if sx < 0 else LIGHT_G)
        box(bm, (sx * 0.9, 2.0, 0.50), (0.05, 0.16, 0.03), CHROME)
    ball(bm, (0.0, 3.3, 0.72), 0.04, LIGHT_W)
    post(bm, 0.0, -3.44, 0.46, 0.86, 0.012, 0.012, CHROME, 6)
    ball(bm, (0.0, -3.44, 0.88), 0.035, LIGHT_W)

    body = finish(bm, "Body", mats)
    pb = bmesh.new()
    tube_y(pb, -0.04, 0.04, 0.05, 0.05, 0.0, 0.0, METAL, 10)
    blade(pb, [(0.04, 0.07, 0.02, 30.0), (0.14, 0.10, 0.012, 22.0), (0.21, 0.05, 0.008, 18.0)], METAL)
    prop = finish(pb, "propeller", mats, (0.0, -3.86, -0.66))
    objs = [body, prop, empty("seat_0", (-0.52, 0.10, 0.27)), empty("seat_1", (0.52, 0.10, 0.27)),
            empty("exit", (-2.0, -0.3, 0.0))]
    return objs, -0.3


def build_boat_cabin(mats):
    bm = bmesh.new()
    table = [
        (-5.25, 1.55, 0.55, 1.35, -0.40, -0.62),
        (-3.00, 1.68, 0.55, 1.42, -0.45, -0.72),
        (0.00, 1.70, 0.58, 1.38, -0.42, -0.80),
        (2.50, 1.50, 0.66, 1.02, -0.25, -0.70),
        (4.20, 0.95, 0.80, 0.45, 0.10, -0.40),
        (5.00, 0.35, 0.92, 0.10, 0.50, 0.10),
        (5.25, 0.05, 0.98, 0.02, 0.80, 0.60),
    ]
    build_hull(bm, table)
    deck(bm, table, [0.6, 1.6, 2.5, 3.4, 4.2, 4.8, 5.25])
    liner(bm, table, [-5.0, -3.0, -1.9], floor=0.05, wall=0.16)
    deck(bm, table, [-5.25, -5.0], WHITE, 0.0)
    box(bm, (0.0, -5.52, 0.06), (2.7, 0.56, 0.07), WHITE, bevel=0.02)           # swim platform
    # cabin: closed shell with glazing, plus the inner wall
    N = 24
    csec = [(1.55, 0.90, 0.10, 0.66, 4.0), (0.95, 1.16, 0.52, 0.86, 4.0), (-1.60, 1.16, 0.56, 0.90, 4.0),
            (-2.15, 1.08, 0.50, 0.90, 4.0)]

    def cab(i, j):
        if j < 0:
            return WHITE
        if i == 0 and 2 <= j <= 9:
            return GLASS                       # windshield
        if i == 1 and j in (0, 1, 2, 9, 10, 11):
            return GLASS                       # side windows
        if i == 2 and j in (1, 2, 9, 10):
            return GLASS
        return WHITE

    loft(bm, [ring(s[0], s[1], s[2], s[3], N, s[4]) for s in csec], WHITE, cab)
    cabin_shell(bm, csec, N, cab, inset=0.06)
    box(bm, (0.0, -0.3, 0.36), (2.2, 3.4, 0.05), INTERIOR)
    box(bm, (0.0, -0.5, 1.50), (1.7, 2.6, 0.07), SEAT, bevel=0.03)              # sun roof cushion
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.5, 0.25, 0.58), (0.5, 0.5, 0.14), SEAT, bevel=0.03)
        box(bm, (sx * 0.5, -0.02, 0.98), (0.48, 0.12, 0.70), SEAT, bevel=0.03)
    box(bm, (0.0, 1.02, 0.74), (1.9, 0.22, 0.34), INTERIOR, bevel=0.05)
    # aft cockpit
    box(bm, (0.0, -4.55, 0.22), (2.6, 0.55, 0.32), SEAT, bevel=0.05)
    box(bm, (0.0, -4.86, 0.50), (2.6, 0.12, 0.46), SEAT, bevel=0.05)
    box(bm, (0.0, -3.2, 0.42), (1.5, 0.9, 0.06), WOOD, bevel=0.02)              # cockpit table
    post(bm, 0.0, -3.2, 0.05, 0.40, 0.05, 0.05, CHROME, 8)
    # radar arch, antenna, rails
    polyline(bm, [(-1.1, -1.9, 1.44), (-0.95, -2.35, 2.35), (0.95, -2.35, 2.35), (1.1, -1.9, 1.44)], 0.045, WHITE)
    box(bm, (0.0, -2.35, 2.42), (0.9, 0.34, 0.10), WHITE, bevel=0.03)
    post(bm, 0.0, -2.3, 2.46, 3.0, 0.012, 0.008, DARK, 6)
    ball(bm, (0.0, -2.35, 2.52), 0.05, LIGHT_R)
    ball(bm, (0.0, -2.35, 2.30), 0.06, LIGHT_W)
    for sx in (-1.0, 1.0):
        pts = []
        for y in (1.9, 2.8, 3.7, 4.5, 5.0, 5.2):
            bg, zg = hull_at(table, y)[0:2]
            pts.append((sx * (bg - 0.05), y, zg + 0.42))
        polyline(bm, pts, 0.016, CHROME, 6)
        for y in (1.9, 2.8, 3.7, 4.5, 5.0):
            p = (sx * (hull_at(table, y)[0] - 0.05), y, hull_at(table, y)[1])
            strut(bm, p, (p[0], p[1], p[2] + 0.42), 0.013, 0.013, CHROME, 6)
        ball(bm, (sx * 0.72, 4.45, 0.90), 0.04, LIGHT_R if sx < 0 else LIGHT_G)
    ball(bm, (0.0, 5.05, 1.22), 0.045, LIGHT_W)
    for sx in (-1.0, 1.0):
        cyl_x(bm, sx * 1.32, sx * 1.36, 0.14, -4.2, 0.16, DARK, 12)           # fenders
    objs = [finish(bm, "Body", mats), empty("seat_0", (-0.5, 0.25, 0.74)), empty("seat_1", (0.5, 0.25, 0.74)),
            empty("exit", (-2.4, -3.6, 0.0))]
    return objs, -0.3


def build_boat_ski(mats):
    bm = bmesh.new()
    table = [
        (-1.50, 0.50, 0.14, 0.44, -0.26, -0.36),
        (-0.60, 0.58, 0.16, 0.50, -0.30, -0.44),
        (0.40, 0.56, 0.20, 0.44, -0.26, -0.42),
        (1.10, 0.36, 0.26, 0.22, -0.10, -0.26),
        (1.50, 0.05, 0.30, 0.03, 0.12, 0.04),
    ]
    build_hull(bm, table, stripe_from=0)
    deck(bm, table, [-1.5, -0.6, 0.4, 0.75], ACCENT2, 0.03)
    deck(bm, table, [0.75, 1.1, 1.5], ACCENT, 0.04)
    box(bm, (0.0, -0.35, 0.30), (0.40, 1.30, 0.22), SEAT, bevel=0.07)          # saddle
    box(bm, (0.0, -1.05, 0.26), (0.44, 0.36, 0.20), DARK, bevel=0.05)
    polyline(bm, [(0.0, 0.62, 0.24), (0.0, 0.50, 0.62), (0.0, 0.42, 0.78)], 0.05, ACCENT2)
    polyline(bm, [(-0.36, 0.40, 0.80), (0.0, 0.44, 0.78), (0.36, 0.40, 0.80)], 0.022, DARK)
    for sx in (-1.0, 1.0):
        strut(bm, (sx * 0.10, 0.46, 0.70), (sx * 0.36, 0.40, 0.80), 0.018, 0.018, DARK, 6)
        box(bm, (sx * 0.50, -1.2, 0.02), (0.10, 0.5, 0.04), DARK)               # footwell
    loft(bm, [[(-0.26, 0.80, 0.30), (0.26, 0.80, 0.30)], [(-0.20, 0.62, 0.56), (0.20, 0.62, 0.56)]], GLASS,
         cap0=False, cap1=False, closed=False, ref=(0.0, -2.0, 0.4))
    ball(bm, (0.0, 1.42, 0.34), 0.03, LIGHT_W)
    objs = [finish(bm, "Body", mats), empty("seat_0", (0.0, -0.25, 0.48)), empty("exit", (-1.4, -0.3, 0.0))]
    return objs, -0.3


BUILDERS = {
    "plane_prop": (build_plane_prop, (0.93, 0.93, 0.91), (0.93, 0.30, 0.20), (0.05, 0.52, 0.58)),
    "plane_jet": (build_plane_jet, (0.94, 0.94, 0.93), (0.86, 0.10, 0.46), (0.05, 0.62, 0.66)),
    "helicopter": (build_helicopter, (0.94, 0.94, 0.92), (0.95, 0.42, 0.08), (0.05, 0.52, 0.58)),
    "boat_speed": (build_boat_speed, (0.94, 0.94, 0.92), (0.04, 0.56, 0.62), (0.95, 0.45, 0.15)),
    "boat_cabin": (build_boat_cabin, (0.95, 0.95, 0.93), (0.07, 0.16, 0.36), (0.85, 0.68, 0.25)),
    "boat_ski": (build_boat_ski, (0.96, 0.80, 0.10), (0.05, 0.05, 0.06), (0.92, 0.92, 0.90)),
}


def setup_preview(ground_z, water):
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
    bmesh.ops.create_grid(g, x_segments=1, y_segments=1, size=60.0)
    me = bpy.data.meshes.new("ground")
    g.to_mesh(me)
    g.free()
    gm = bpy.data.materials.new("ground")
    gm.use_nodes = True
    b = gm.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.03, 0.16, 0.22, 1.0) if water else (0.16, 0.16, 0.17, 1.0)
    b.inputs["Roughness"].default_value = 0.08 if water else 0.6
    me.materials.append(gm)
    ob = bpy.data.objects.new("ground", me)
    ob.location = (0.0, 0.0, ground_z)
    s.collection.objects.link(ob)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    s.collection.objects.link(cam)
    s.camera = cam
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
    out_models = os.path.join(ROOT, "assets", "models", "aircraft")
    out_prev = os.path.join(ROOT, ".vibe", "out", "craft")
    os.makedirs(out_models, exist_ok=True)
    os.makedirs(out_prev, exist_ok=True)
    for wid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        fn, paint, accent, accent2 = BUILDERS[wid]
        mats = make_mats(paint, accent, accent2)
        objs, ground_z = fn(mats)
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
            cam = setup_preview(ground_z, wid.startswith("boat"))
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
        print("CRAFT %s tris=%d size=%.0f kB box=(%.2f, %.2f, %.2f) z=[%.2f, %.2f]" % (
            wid, tris, os.path.getsize(path) / 1024.0, hi.x - lo.x, hi.y - lo.y, hi.z - lo.z, lo.z, hi.z))


if __name__ == "__main__":
    main()
