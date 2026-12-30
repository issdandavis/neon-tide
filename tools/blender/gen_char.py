"""Procedural rigged humans for NEON TIDE.
    blender -b --python tools/blender/gen_char.py -- [m f] [--no-render]
Writes assets/models/characters/human_<m|f>.glb and previews to .vibe/out/chars/.

Blender axes: the character faces +Y, right is +X, up +Z, feet at z = 0, so in Godot it faces -Z.
One armature (20 bones) and a set of skinned mesh objects that share it: the base body plus optional
layers (trousers, sleeves, skirt, hair styles, hats, glasses, backpack) that the game toggles per character.
"""
import bpy
import bmesh
import math
import os
import sys
from mathutils import Vector, Matrix, Quaternion

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OUT_MODELS = os.path.join(ROOT, "assets", "models", "characters")
OUT_PREV = os.path.join(ROOT, ".vibe", "out", "chars")

X, Y, Z = Vector((1, 0, 0)), Vector((0, 1, 0)), Vector((0, 0, 1))

MAT_DEFS = {
    "skin": ((0.72, 0.50, 0.38), 0.55),
    "shirt": ((0.75, 0.75, 0.75), 0.8),
    "under": ((0.10, 0.10, 0.12), 0.8),
    "pants": ((0.15, 0.17, 0.22), 0.8),
    "shoes": ((0.08, 0.08, 0.09), 0.5),
    "hair": ((0.10, 0.07, 0.05), 0.6),
    "eye": ((0.02, 0.02, 0.02), 0.2),
    "brow": ((0.06, 0.04, 0.03), 0.7),
    "mouth": ((0.35, 0.12, 0.10), 0.5),
    "dress": ((0.70, 0.20, 0.25), 0.8),
    "hat": ((0.12, 0.14, 0.30), 0.7),
    "accent": ((0.90, 0.80, 0.30), 0.4),
    "glasses": ((0.02, 0.02, 0.02), 0.15),
    "pack": ((0.50, 0.10, 0.10), 0.7),
    "sole": ((0.80, 0.80, 0.78), 0.6),
    "eye_white": ((0.90, 0.90, 0.88), 0.3),
}
_MATS = {}


def get_mats():
    for name, (col, rough) in MAT_DEFS.items():
        if name in _MATS:
            continue
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (col[0], col[1], col[2], 1.0)
        b.inputs["Roughness"].default_value = rough
        _MATS[name] = m
    return _MATS


def lerp(a, b, t):
    return a + (b - a) * t


def mix(a, b, t):
    """Blend two numbers or two bone-weight dicts."""
    if isinstance(a, dict):
        return {k: lerp(a.get(k, 0.0), b.get(k, 0.0), t) for k in set(a) | set(b)}
    return lerp(a, b, t)


def interp_rows(rows, x):
    """Linear interpolation in the first column of a table; returns the rest of the row."""
    rows = sorted(rows, key=lambda r: r[0])
    if x <= rows[0][0]:
        return rows[0][1:]
    if x >= rows[-1][0]:
        return rows[-1][1:]
    for i in range(len(rows) - 1):
        a, b = rows[i], rows[i + 1]
        if a[0] <= x <= b[0]:
            t = (x - a[0]) / max(1e-9, b[0] - a[0])
            return tuple(mix(a[k], b[k], t) for k in range(1, len(a)))
    return rows[-1][1:]


def ering(c, u, v, ru, rv, n=12, p=2.0, phase=0.0):
    """Superellipse ring of n points around c in the plane (u, v). rv may be (positive side, negative side)."""
    pts = []
    e = 2.0 / p
    for i in range(n):
        a = phase + 2.0 * math.pi * i / n
        ca, sa = math.cos(a), math.sin(a)
        r2 = (rv[0] if sa >= 0.0 else rv[1]) if isinstance(rv, (tuple, list)) else rv
        pts.append(c + u * (math.copysign(abs(ca) ** e, ca) * ru) + v * (math.copysign(abs(sa) ** e, sa) * r2))
    return pts


class Part:
    """One skinned mesh object under construction."""

    def __init__(self, name):
        self.name = name
        self.bm = bmesh.new()
        self.dl = self.bm.verts.layers.deform.verify()
        self.groups = []
        self.mats = []

    def mat(self, name):
        if name not in self.mats:
            self.mats.append(name)
        return self.mats.index(name)

    def group(self, name):
        if name not in self.groups:
            self.groups.append(name)
        return self.groups.index(name)

    def weight(self, v, w):
        for g, x in w.items():
            if x > 0.0:
                v[self.dl][self.group(g)] = x

    @staticmethod
    def _centroid(row):
        c = Vector((0.0, 0.0, 0.0))
        for v in row:
            c += v.co
        return c / len(row)

    def loft(self, rings, mat, weights, cap0=True, cap1=True, bulge0=0.0, bulge1=0.0):
        """Skin a list of rings (equal point counts). mat: one name or one per segment.
        weights: one dict or one dict per ring. Caps are triangle fans, optionally bulged outwards."""
        n = len(rings[0])
        vr = [[self.bm.verts.new(p) for p in r] for r in rings]
        per_seg = isinstance(mat, (list, tuple))
        for i in range(len(vr) - 1):
            a, b = vr[i], vr[i + 1]
            m = self.mat(mat[i] if per_seg else mat)
            for k in range(n):
                k2 = (k + 1) % n
                f = self.bm.faces.new((a[k], a[k2], b[k2], b[k]))
                f.material_index = m
                f.smooth = True
        w0 = weights[0] if isinstance(weights, list) else weights
        w1 = weights[-1] if isinstance(weights, list) else weights
        if cap0:
            ax = (self._centroid(vr[1]) - self._centroid(vr[0])).normalized()
            cv = self.bm.verts.new(self._centroid(vr[0]) - ax * bulge0)
            self.weight(cv, w0)
            m = self.mat(mat[0] if per_seg else mat)
            for k in range(n):
                f = self.bm.faces.new((cv, vr[0][(k + 1) % n], vr[0][k]))
                f.material_index = m
                f.smooth = True
        if cap1:
            ax = (self._centroid(vr[-1]) - self._centroid(vr[-2])).normalized()
            cv = self.bm.verts.new(self._centroid(vr[-1]) + ax * bulge1)
            self.weight(cv, w1)
            m = self.mat(mat[-1] if per_seg else mat)
            for k in range(n):
                f = self.bm.faces.new((cv, vr[-1][k], vr[-1][(k + 1) % n]))
                f.material_index = m
                f.smooth = True
        for i, row in enumerate(vr):
            w = weights[i] if isinstance(weights, list) else weights
            for v in row:
                self.weight(v, w)
        return vr

    def box(self, c, size, mat, weights, rot=None):
        hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
        vs = []
        for sx in (-1.0, 1.0):
            for sy in (-1.0, 1.0):
                for sz in (-1.0, 1.0):
                    p = Vector((sx * hx, sy * hy, sz * hz))
                    if rot is not None:
                        p = rot @ p
                    v = self.bm.verts.new(Vector(c) + p)
                    self.weight(v, weights)
                    vs.append(v)
        m = self.mat(mat)
        for idx in ((0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)):
            f = self.bm.faces.new([vs[k] for k in idx])
            f.material_index = m
            f.smooth = False

    def finish(self, arm_ob, scale, subdiv=0):
        bmesh.ops.recalc_face_normals(self.bm, faces=self.bm.faces[:])
        if scale != 1.0:
            for v in self.bm.verts:
                v.co *= scale
        me = bpy.data.meshes.new(self.name)
        self.bm.to_mesh(me)
        self.bm.free()
        mats = get_mats()
        for mn in self.mats:
            me.materials.append(mats[mn])
        ob = bpy.data.objects.new(self.name, me)
        bpy.context.scene.collection.objects.link(ob)
        for g in self.groups:
            ob.vertex_groups.new(name=g)
        if subdiv > 0:
            mod = ob.modifiers.new("sub", 'SUBSURF')
            mod.levels = subdiv
            mod.render_levels = subdiv
            dg = bpy.context.evaluated_depsgraph_get()
            me2 = bpy.data.meshes.new_from_object(ob.evaluated_get(dg))
            ob.modifiers.clear()
            old = ob.data
            ob.data = me2
            bpy.data.meshes.remove(old)
        ob.parent = arm_ob
        mod = ob.modifiers.new("Armature", 'ARMATURE')
        mod.object = arm_ob
        return ob


# ----------------------------------------------------------------------------------------- proportions

def params(kind):
    if kind == "m":
        return dict(h=1.0, shoulder=1.0, chest=1.0, waist=1.0, hip=1.0, limb=1.0, neck=1.0, bust=0.0, head=1.0)
    return dict(h=0.945, shoulder=0.86, chest=0.90, waist=0.84, hip=1.05, limb=0.90, neck=0.86, bust=0.024, head=0.97)


def width_factor(P, z):
    pts = [(0.84, P["hip"]), (0.97, P["hip"]), (1.10, P["waist"]), (1.33, P["chest"]), (1.40, P["shoulder"]),
           (1.46, P["shoulder"]), (1.50, P["neck"])]
    if z <= pts[0][0]:
        return pts[0][1]
    for i in range(len(pts) - 1):
        if pts[i][0] <= z <= pts[i + 1][0]:
            t = (z - pts[i][0]) / (pts[i + 1][0] - pts[i][0])
            return lerp(pts[i][1], pts[i + 1][1], t)
    return pts[-1][1]


TORSO = [  # z, half width, half depth, y offset, weights
    (0.845, 0.120, 0.085, 0.000, {"hips": 1.0}),
    (0.900, 0.168, 0.106, -0.004, {"hips": 1.0}),
    (0.970, 0.172, 0.112, -0.006, {"hips": 1.0}),
    (1.030, 0.165, 0.108, -0.005, {"hips": 0.7, "spine": 0.3}),
    (1.045, 0.160, 0.105, -0.004, {"hips": 0.6, "spine": 0.4}),
    (1.100, 0.150, 0.098, 0.000, {"hips": 0.2, "spine": 0.8}),
    (1.170, 0.158, 0.102, 0.002, {"spine": 0.7, "chest": 0.3}),
    (1.250, 0.172, 0.110, 0.006, {"spine": 0.3, "chest": 0.7}),
    (1.330, 0.186, 0.118, 0.008, {"chest": 1.0}),
    (1.400, 0.194, 0.114, 0.002, {"chest": 1.0}),
    (1.445, 0.190, 0.100, -0.004, {"chest": 1.0}),
    (1.472, 0.166, 0.086, -0.008, {"chest": 1.0}),
    (1.492, 0.104, 0.074, -0.010, {"chest": 0.6, "neck": 0.4}),
    (1.525, 0.056, 0.056, -0.006, {"neck": 1.0}),
    (1.580, 0.054, 0.054, -0.004, {"neck": 0.5, "head": 0.5}),
]


def torso_ring(P, z, grow=0.0, n=16):
    hw, hd, yo, _w = interp_rows(TORSO, z)
    f = width_factor(P, z)
    hw = hw * f + grow
    if z > 1.50:
        hw = hw * P["neck"] + grow
        hd = hd * P["neck"] + grow
    else:
        hd = hd + grow
    front = hd
    if 1.20 < z < 1.40:
        front += P["bust"] * math.sin(math.pi * (z - 1.20) / 0.20)
    return ering(Vector((0.0, yo, z)), X, Y, hw, (front, hd), n, 2.5)


def torso_weights(P, z):
    return interp_rows([(r[0], r[4]) for r in TORSO], z)[0]


def shoulder_x(P):
    return 0.19 * P["shoulder"]


ARM = [  # x offset from the shoulder joint, radius y, radius z, weights, z offset of the ring centre
    (-0.034, 0.040, 0.042, {"chest": 0.7, "upper_arm": 0.3}, -0.010),
    (0.010, 0.054, 0.054, {"chest": 0.25, "shoulder": 0.3, "upper_arm": 0.45}, -0.008),
    (0.034, 0.055, 0.055, {"chest": 0.1, "shoulder": 0.2, "upper_arm": 0.7}, -0.004),
    (0.060, 0.053, 0.053, {"upper_arm": 1.0}, 0.0),
    (0.166, 0.047, 0.048, {"upper_arm": 1.0}, 0.0),
    (0.172, 0.041, 0.042, {"upper_arm": 1.0}, 0.0),
    (0.245, 0.040, 0.040, {"upper_arm": 0.8, "forearm": 0.2}, 0.0),
    (0.280, 0.039, 0.039, {"upper_arm": 0.5, "forearm": 0.5}, 0.0),
    (0.315, 0.040, 0.040, {"upper_arm": 0.2, "forearm": 0.8}, 0.0),
    (0.400, 0.038, 0.037, {"forearm": 1.0}, 0.0),
    (0.490, 0.030, 0.028, {"forearm": 1.0}, 0.0),
    (0.530, 0.026, 0.021, {"forearm": 0.5, "hand": 0.5}, 0.0),
]


def arm_ring(P, side, xo, grow=0.0, n=10):
    ry, rz, _w, dz = interp_rows(ARM, xo)
    L = P["limb"]
    return ering(Vector((side * (shoulder_x(P) + xo), 0.0, 1.44 + dz)), Y, Z, ry * L + grow, rz * L + grow, n, 2.0)


def arm_weights(P, side, xo):
    w = interp_rows([(r[0], r[3]) for r in ARM], xo)[0]
    return {(k + "_" + side if k in ("shoulder", "upper_arm", "forearm", "hand") else k): x for k, x in w.items()}


LEG = [  # z, radius x, depth front, depth back, y centre, weights
    (0.905, 0.086, 0.092, 0.096, 0.000, {"hips": 0.6, "thigh": 0.4}),
    (0.850, 0.088, 0.094, 0.098, 0.000, {"hips": 0.25, "thigh": 0.75}),
    (0.770, 0.082, 0.090, 0.090, 0.000, {"thigh": 1.0}),
    (0.630, 0.069, 0.076, 0.074, 0.002, {"thigh": 1.0}),
    (0.545, 0.059, 0.064, 0.060, 0.004, {"thigh": 0.8, "shin": 0.2}),
    (0.500, 0.056, 0.060, 0.056, 0.006, {"thigh": 0.5, "shin": 0.5}),
    (0.455, 0.054, 0.056, 0.058, 0.002, {"thigh": 0.2, "shin": 0.8}),
    (0.360, 0.053, 0.052, 0.066, -0.004, {"shin": 1.0}),
    (0.210, 0.042, 0.044, 0.048, -0.004, {"shin": 1.0}),
    (0.120, 0.036, 0.040, 0.042, -0.002, {"shin": 0.7, "foot": 0.3}),
    (0.080, 0.036, 0.042, 0.042, 0.000, {"shin": 0.3, "foot": 0.7}),
]
HIP_X = 0.090


def leg_ring(P, side, z, grow=0.0, n=12):
    rx, rf, rb, yc, _w = interp_rows(LEG, z)
    L = P["limb"] if z < 0.80 else 1.0
    return ering(Vector((side * HIP_X, yc, z)), X, -Y, rx * L + grow, (rb * L + grow, rf * L + grow), n, 2.0)


def leg_weights(side, z):
    w = interp_rows([(r[0], r[5]) for r in LEG], z)[0]
    return {(k + "_" + side if k in ("thigh", "shin", "foot") else k): x for k, x in w.items()}


SHOE_ROWS = [(-0.078, 0.030, 0.030, 0.040), (-0.055, 0.046, 0.042, 0.052), (-0.010, 0.052, 0.047, 0.056),
             (0.050, 0.046, 0.049, 0.050), (0.110, 0.036, 0.051, 0.040), (0.165, 0.027, 0.047, 0.030),
             (0.200, 0.018, 0.034, 0.021)]


def shoe_rings(P, side):
    out = []
    for (y, rz, rx, zc) in SHOE_ROWS:
        ring = ering(Vector((side * (HIP_X + 0.004), y, zc)), Z, X, rz, rx, 10, 2.8)
        for p in ring:
            if p.z < 0.003:
                p.z = 0.003
        out.append(ring)
    return out


def sole_rings(side):
    out = []
    for (y, rz, rx, zc) in SHOE_ROWS:
        ring = ering(Vector((side * (HIP_X + 0.004), y, 0.011)), Z, X, 0.011, rx + 0.004, 10, 3.2)
        for p in ring:
            if p.z < 0.0:
                p.z = 0.0
        out.append(ring)
    return out


HEAD = [  # z, half width, depth front, depth back, y centre
    (1.555, 0.026, 0.030, 0.030, 0.022),
    (1.572, 0.050, 0.062, 0.050, 0.016),
    (1.600, 0.063, 0.078, 0.066, 0.010),
    (1.632, 0.071, 0.088, 0.078, 0.006),
    (1.668, 0.075, 0.092, 0.088, 0.002),
    (1.705, 0.076, 0.094, 0.094, -0.002),
    (1.740, 0.073, 0.090, 0.094, -0.006),
    (1.770, 0.062, 0.076, 0.082, -0.010),
    (1.790, 0.042, 0.052, 0.058, -0.012),
    (1.800, 0.018, 0.022, 0.026, -0.012),
]


def head_ring(P, z, grow=0.0, n=16, front_limit=None):
    hw, rf, rb, yc = interp_rows(HEAD, z)
    k = P["head"]
    c = Vector((0.0, yc, 1.68))
    hw, rf, rb = hw * k, rf * k, rb * k
    if front_limit is not None:
        rf = min(rf, front_limit - yc)
    ring = ering(Vector((0.0, yc, z)), X, Y, hw + grow, (rf + grow, rb + grow), n, 2.3)
    for p in ring:  # scale about the head centre for head size variants
        p.x *= k
        p.y = c.y + (p.y - c.y) * k
        p.z = c.z + (p.z - c.z) * k
    return ring


def hz(P, z):
    return 1.68 + (z - 1.68) * P["head"]


def hy(P, y):
    return y * P["head"]


# ----------------------------------------------------------------------------------------- parts

def build_body(P):
    b = Part("body")
    # torso: briefs, shirt with a hem, neck
    zs = [0.845, 0.900, 0.970, 1.030]
    rings = [torso_ring(P, z) for z in zs]
    rings.append(torso_ring(P, 1.030, 0.009))
    rings.append(torso_ring(P, 1.046))
    upper = (1.100, 1.170, 1.250, 1.330, 1.400, 1.445, 1.472, 1.492, 1.525, 1.580)
    for z in upper:
        rings.append(torso_ring(P, z))
    w = [torso_weights(P, z) for z in zs] + [torso_weights(P, 1.030), torso_weights(P, 1.046)]
    w += [torso_weights(P, z) for z in upper]
    mats = ["under", "under", "under"] + ["shirt"] * 10 + ["skin", "skin"]
    b.loft(rings, mats, w, bulge0=0.01)

    for side in ("r", "l"):
        s = 1.0 if side == "r" else -1.0
        # arm: sleeve, then bare arm
        xs = [r[0] for r in ARM]
        rings = [arm_ring(P, s, x) for x in xs]
        w = [arm_weights(P, side, x) for x in xs]
        mats = ["shirt"] * 5 + ["skin"] * 6
        b.loft(rings, mats, w)
        # hand: a flat palm, four separate fingers curled into a loose grip around a 4 cm handle
        # and a thumb on the front edge; the palm faces down in the T-pose. The grip centre stays
        # where the animator expects it (0.092 m along the hand, 0.038 m below the back of the hand).
        hw = {"hand_" + side: 1.0}
        palm = [(0.532, 0.029, 0.020), (0.556, 0.040, 0.018), (0.586, 0.045, 0.016), (0.608, 0.044, 0.013)]
        rings = [ering(Vector((s * (shoulder_x(P) + x), 0.0, 1.44)), Y, Z, ry, rz, 10, 2.8) for (x, ry, rz) in palm]
        b.loft(rings, "skin", hw, bulge1=0.003)
        arc = [(0.607, 0.000, 0.0), (0.628, -0.002, 15.0), (0.646, -0.012, 50.0), (0.654, -0.032, 92.0),
               (0.648, -0.054, 138.0), (0.632, -0.068, 175.0)]
        for (fy, flen, fr) in ((0.0325, 0.92, 1.0), (0.0108, 1.0, 1.0), (-0.0108, 0.93, 0.97), (-0.0325, 0.76, 0.86)):
            rings = []
            last = len(arc) - 1
            for i in range(len(arc)):
                t = i / float(last)
                u = t * flen  # shorter fingers stop earlier along the same curl
                k = min(int(u * last), last - 1)
                f = u * last - k
                px = lerp(arc[k][0], arc[k + 1][0], f)
                pz = lerp(arc[k][1], arc[k + 1][1], f)
                a = math.radians(lerp(arc[k][2], arc[k + 1][2], f))
                n = Vector((s * math.sin(a), 0.0, math.cos(a)))
                taper = lerp(1.0, 0.74, t)
                rings.append(ering(Vector((s * (shoulder_x(P) + px), fy, 1.44 + pz)), Y, n,
                                   0.0098 * fr * taper, 0.0088 * fr * taper, 6, 2.0))
            b.loft(rings, "skin", hw, bulge0=0.002, bulge1=0.004)
        thumb = [(0.585, 0.036, -0.004, 0.011, 0.015), (0.607, 0.054, -0.014, 0.010, 0.013),
                 (0.628, 0.062, -0.030, 0.008, 0.009)]
        rings = [ering(Vector((s * (shoulder_x(P) + x), y, 1.44 + dz)), Z, X, rz, rx, 8, 2.0)
                 for (x, y, dz, rz, rx) in thumb]
        b.loft(rings, "skin", {"hand_" + side: 1.0}, bulge1=0.004)
        # leg: briefs to mid thigh, then bare leg
        zs = [r[0] for r in LEG]
        rings = [leg_ring(P, s, z) for z in zs]
        w = [leg_weights(side, z) for z in zs]
        mats = ["under", "under", "under", "skin", "skin", "skin", "skin", "skin", "skin", "skin"]
        b.loft(rings, mats, w)
        b.loft(shoe_rings(P, s), "shoes", {"foot_" + side: 1.0}, bulge0=0.006, bulge1=0.006)
        b.loft(sole_rings(s), "sole", {"foot_" + side: 1.0}, bulge0=0.003, bulge1=0.003)

    # head
    hz_list = [r[0] for r in HEAD]
    rings = [head_ring(P, z) for z in hz_list]
    b.loft(rings, "skin", {"head": 1.0}, bulge0=0.004, bulge1=0.004)
    k = P["head"]
    # nose
    nose = [(0.086, 1.668, 0.008, 0.012), (0.102, 1.652, 0.011, 0.014), (0.115, 1.638, 0.014, 0.012),
            (0.098, 1.628, 0.013, 0.008)]
    rings = [ering(Vector((0.0, hy(P, y), hz(P, z))), Z, X, rv * k, ru * k, 8, 2.0) for (y, z, ru, rv) in nose]
    b.loft(rings, "skin", {"head": 1.0}, bulge1=0.003)
    for s in (1.0, -1.0):
        ear = [(1.636, 0.006, 0.010), (1.655, 0.008, 0.016), (1.676, 0.006, 0.012)]
        rings = [ering(Vector((s * 0.079 * k, hy(P, -0.008), hz(P, z))), X, Y, rx * k, ry * k, 8, 2.0) for (z, rx, ry) in ear]
        b.loft(rings, "skin", {"head": 1.0}, bulge0=0.004, bulge1=0.004)
        # eye: a white ball set in the face with the dark iris standing just proud of it
        white = [(0.079, 0.010, 0.006), (0.086, 0.0155, 0.0095), (0.0905, 0.012, 0.0075)]
        rings = [ering(Vector((s * 0.031 * k, hy(P, y), hz(P, 1.668))), Z, X, rv * k, ru * k, 8, 2.0) for (y, ru, rv) in white]
        b.loft(rings, "eye_white", {"head": 1.0}, bulge1=0.001)
        eye = [(0.088, 0.0065, 0.0065), (0.0925, 0.0075, 0.0075), (0.0945, 0.005, 0.005)]
        rings = [ering(Vector((s * 0.031 * k, hy(P, y), hz(P, 1.668))), Z, X, rv * k, ru * k, 8, 2.0) for (y, ru, rv) in eye]
        b.loft(rings, "eye", {"head": 1.0}, bulge1=0.001)
        b.box((s * 0.031 * k, hy(P, 0.093), hz(P, 1.693)), (0.028 * k, 0.006, 0.006), "brow", {"head": 1.0},
              rot=Matrix.Rotation(math.radians(-8.0 * s), 3, 'Y'))
    b.box((0.0, hy(P, 0.087), hz(P, 1.602)), (0.036 * k, 0.007, 0.006), "mouth", {"head": 1.0})
    return b


def build_pants(P, name, z_bottom):
    b = Part(name)
    zs = [1.036, 0.970, 0.900]
    rings = [torso_ring(P, 1.036, 0.003)] + [torso_ring(P, z, 0.007) for z in zs[1:]] + [torso_ring(P, 0.862, 0.004)]
    w = [torso_weights(P, z) for z in zs] + [{"hips": 1.0}]
    b.loft(rings, "pants", w, bulge0=0.0)
    # belt with a buckle
    b.loft([torso_ring(P, 1.014, 0.012), torso_ring(P, 1.040, 0.012)], "under",
           [torso_weights(P, 1.014), torso_weights(P, 1.040)], cap0=False, cap1=False)
    _hw, hd, yo, _w2 = interp_rows(TORSO, 1.027)
    b.box((0.0, yo + hd + 0.012, 1.027), (0.046, 0.012, 0.030), "accent", torso_weights(P, 1.027))
    for side in ("r", "l"):
        s = 1.0 if side == "r" else -1.0
        zs = [0.905, 0.850, 0.770, 0.630, 0.545, 0.500, 0.455, 0.360, 0.210]
        zs = [z for z in zs if z > z_bottom + 0.02] + [z_bottom]
        rings = [leg_ring(P, s, z, 0.009) for z in zs]
        rings[-1] = leg_ring(P, s, z_bottom, 0.016)
        b.loft(rings, "pants", [leg_weights(side, z) for z in zs])
    return b


def build_sleeves(P):
    b = Part("sleeves")
    for side in ("r", "l"):
        s = 1.0 if side == "r" else -1.0
        xs = [0.150, 0.245, 0.280, 0.315, 0.400, 0.490, 0.525]
        rings = [arm_ring(P, s, x, 0.007) for x in xs]
        rings[0] = arm_ring(P, s, 0.150, 0.012)
        b.loft(rings, "shirt", [arm_weights(P, side, x) for x in xs])
    return b


def build_skirt(P):
    b = Part("skirt")
    rows = [(1.075, 0.004), (0.970, 0.014), (0.800, 0.040), (0.640, 0.062), (0.530, 0.075)]
    rings = [torso_ring(P, z, g, 20) for (z, g) in rows]
    w = []
    for i, (z, _g) in enumerate(rows):
        if i < 2:
            w.append({"hips": 1.0})
        else:
            t = 0.35 if i == 2 else 0.5
            w.append({"hips": 1.0 - t, "thigh_r": t * 0.5, "thigh_l": t * 0.5})
    vr = b.loft(rings, "dress", w)
    # split the influence of the legs by side
    for i in (2, 3, 4):
        t = 0.35 if i == 2 else 0.5
        for v in vr[i]:
            v[b.dl].clear()
            if v.co.x > 0.03:
                b.weight(v, {"hips": 1.0 - t, "thigh_r": t})
            elif v.co.x < -0.03:
                b.weight(v, {"hips": 1.0 - t, "thigh_l": t})
            else:
                b.weight(v, {"hips": 1.0 - t, "thigh_r": t * 0.5, "thigh_l": t * 0.5})
    return b


def hair_rings(P, rows, n=16):
    out = []
    for (z, hw, yf, yb) in rows:
        yc = 0.5 * (yf + yb)
        rv = 0.5 * (yf - yb)
        ring = ering(Vector((0.0, yc, z)), X, Y, hw, rv, n, 2.3)
        for p in ring:
            p.x *= P["head"]
            p.y *= P["head"]
            p.z = hz(P, z)
        out.append(ring)
    return out


HAIR_SHORT = [  # z, half width, front y, back y
    (1.612, 0.064, -0.030, -0.092),
    (1.640, 0.081, -0.012, -0.101),
    (1.670, 0.087, 0.006, -0.107),
    (1.700, 0.089, 0.030, -0.111),
    (1.730, 0.088, 0.062, -0.113),
    (1.752, 0.083, 0.094, -0.111),
    (1.778, 0.071, 0.090, -0.103),
    (1.800, 0.051, 0.064, -0.079),
    (1.813, 0.022, 0.028, -0.040),
]


def build_hair(P, name):
    b = Part(name)
    hw = {"hair_short": None, "hair_long": None, "hair_bun": None, "hair_afro": None, "hair_pony": None}
    if name == "hair_short":
        rows = HAIR_SHORT
        w = {"head": 1.0}
        b.loft(hair_rings(P, rows), "hair", w, bulge1=0.004)
    elif name == "hair_long":
        rows = [(1.440, 0.090, -0.062, -0.120), (1.500, 0.087, -0.056, -0.117), (1.560, 0.080, -0.046, -0.108)] + HAIR_SHORT
        rings = hair_rings(P, rows)
        w = [{"head": 0.3, "chest": 0.7}, {"head": 0.45, "chest": 0.55}, {"head": 0.7, "chest": 0.3}] + [{"head": 1.0}] * len(HAIR_SHORT)
        b.loft(rings, "hair", w, bulge1=0.004)
    elif name == "hair_bun":
        b.loft(hair_rings(P, HAIR_SHORT), "hair", {"head": 1.0}, bulge1=0.004)
        rows = [(-0.090, 0.020), (-0.108, 0.038), (-0.130, 0.040), (-0.150, 0.024)]
        rings = [ering(Vector((0.0, y * P["head"], hz(P, 1.762))), Z, X, r * P["head"], r * P["head"], 10, 2.0) for (y, r) in rows]
        b.loft(rings, "hair", {"head": 1.0}, bulge0=0.004, bulge1=0.006)
    elif name == "hair_afro":
        rows = [(1.630, 0.086, -0.020, -0.112), (1.670, 0.106, 0.020, -0.130), (1.715, 0.116, 0.062, -0.138),
                (1.760, 0.114, 0.098, -0.132), (1.805, 0.098, 0.094, -0.114), (1.840, 0.066, 0.062, -0.078),
                (1.858, 0.026, 0.024, -0.034)]
        b.loft(hair_rings(P, rows), "hair", {"head": 1.0}, bulge1=0.006)
    elif name == "hair_pony":
        b.loft(hair_rings(P, HAIR_SHORT), "hair", {"head": 1.0}, bulge1=0.004)
        rows = [(1.750, -0.098, 0.024), (1.720, -0.128, 0.030), (1.650, -0.136, 0.026), (1.560, -0.130, 0.020),
                (1.490, -0.124, 0.012)]
        rings = [ering(Vector((0.0, y * P["head"], hz(P, z))), X, Y, r * P["head"], r * P["head"], 10, 2.0) for (z, y, r) in rows]
        w = [{"head": 1.0}, {"head": 1.0}, {"head": 0.8, "chest": 0.2}, {"head": 0.6, "chest": 0.4}, {"head": 0.5, "chest": 0.5}]
        b.loft(rings, "hair", w, bulge0=0.006, bulge1=0.006)
    return b


def build_hat(P, name):
    b = Part(name)
    k = P["head"]
    if name == "hat_cap":
        rows = [(1.724, 0.092, 0.060, -0.116), (1.752, 0.088, 0.097, -0.114), (1.782, 0.075, 0.093, -0.105),
                (1.806, 0.054, 0.066, -0.082), (1.820, 0.022, 0.028, -0.040)]
        b.loft(hair_rings(P, rows), "hat", {"head": 1.0}, bulge1=0.004)
        brim = [(0.058, 0.090, 0.006, 1.738), (0.120, 0.088, 0.006, 1.734), (0.180, 0.066, 0.005, 1.728)]
        rings = [ering(Vector((0.0, y * k, hz(P, z))), Z, X, rz, rx * k, 12, 2.6) for (y, rx, rz, z) in brim]
        b.loft(rings, "hat", {"head": 1.0}, bulge1=0.002)
    elif name == "hat_beanie":
        rows = [(1.690, 0.093, 0.036, -0.116), (1.716, 0.095, 0.070, -0.118), (1.752, 0.090, 0.098, -0.115),
                (1.786, 0.077, 0.094, -0.106), (1.812, 0.056, 0.068, -0.084), (1.828, 0.024, 0.030, -0.042)]
        b.loft(hair_rings(P, rows), "hat", {"head": 1.0}, bulge1=0.006)
    elif name == "hat_police":
        rows = [(1.722, 0.090, 0.066, -0.112), (1.760, 0.090, 0.070, -0.112), (1.772, 0.106, 0.092, -0.128),
                (1.792, 0.104, 0.090, -0.126)]
        b.loft(hair_rings(P, rows, 12), "hat", {"head": 1.0}, bulge1=0.004)
        visor = [(0.060, 0.084, 0.005, 1.728), (0.120, 0.080, 0.005, 1.722), (0.150, 0.060, 0.004, 1.718)]
        rings = [ering(Vector((0.0, y * k, hz(P, z))), Z, X, rz, rx * k, 12, 2.6) for (y, rx, rz, z) in visor]
        b.loft(rings, "accent", {"head": 1.0}, bulge1=0.002)
        b.box((0.0, 0.094 * k, hz(P, 1.752)), (0.034, 0.008, 0.030), "accent", {"head": 1.0})
    return b


def build_glasses(P):
    b = Part("glasses")
    k = P["head"]
    for s in (1.0, -1.0):
        b.box((s * 0.032 * k, 0.098 * k, hz(P, 1.668)), (0.038 * k, 0.005, 0.026), "glasses", {"head": 1.0})
        b.box((s * 0.066 * k, 0.044 * k, hz(P, 1.672)), (0.004, 0.108 * k, 0.005), "glasses", {"head": 1.0},
              rot=Matrix.Rotation(math.radians(-12.0 * s), 3, 'Z'))
    b.box((0.0, 0.099 * k, hz(P, 1.673)), (0.018 * k, 0.004, 0.005), "glasses", {"head": 1.0})
    return b


def build_collar(P):
    """Crew-neck band around the base of the neck (hidden when the character is shirtless)."""
    b = Part("collar")
    nk = P["neck"]
    rings = [torso_ring(P, 1.499, 0.004),
             ering(Vector((0.0, -0.008, 1.512)), X, Y, 0.056 * nk + 0.024, 0.058 * nk + 0.022, 16, 2.2),
             ering(Vector((0.0, -0.006, 1.523)), X, Y, 0.056 * nk + 0.007, 0.058 * nk + 0.007, 16, 2.2),
             ering(Vector((0.0, -0.006, 1.521)), X, Y, 0.056 * nk + 0.001, 0.058 * nk + 0.001, 16, 2.2)]
    w = [{"chest": 0.6, "neck": 0.4}, {"chest": 0.3, "neck": 0.7}, {"neck": 1.0}, {"neck": 1.0}]
    b.loft(rings, "shirt", w, cap0=False, cap1=False)
    return b


def build_backpack(P):
    b = Part("backpack")
    rows = [(1.100, 0.118, 0.046), (1.150, 0.132, 0.058), (1.300, 0.134, 0.060), (1.420, 0.128, 0.054), (1.462, 0.100, 0.040)]
    rings = [ering(Vector((0.0, -0.112 - d, z)), X, Y, hw, d, 12, 4.0) for (z, hw, d) in rows]
    b.loft(rings, "pack", {"chest": 1.0}, bulge0=0.01, bulge1=0.012)
    return b


# ----------------------------------------------------------------------------------------- armature

def build_armature(P):
    arm = bpy.data.armatures.new("Armature")
    ob = bpy.data.objects.new("Armature", arm)
    bpy.context.scene.collection.objects.link(ob)
    bpy.context.view_layer.objects.active = ob
    bpy.ops.object.mode_set(mode='EDIT')
    eb = arm.edit_bones
    sx = shoulder_x(P)

    def bone(name, head, tail, parent=None):
        b = eb.new(name)
        b.head = Vector(head)
        b.tail = Vector(tail)
        if parent is not None:
            b.parent = eb[parent]
        return b

    bone("hips", (0, 0, 0.95), (0, 0, 1.05))
    bone("spine", (0, 0, 1.05), (0, 0, 1.20), "hips")
    bone("chest", (0, 0, 1.20), (0, 0, 1.48), "spine")
    bone("neck", (0, 0, 1.48), (0, 0, 1.57), "chest")
    bone("head", (0, 0, 1.57), (0, 0, 1.80), "neck")
    for side, s in (("r", 1.0), ("l", -1.0)):
        bone("shoulder_" + side, (s * 0.03, 0, 1.44), (s * sx, 0, 1.44), "chest")
        bone("upper_arm_" + side, (s * sx, 0, 1.44), (s * (sx + 0.28), 0, 1.44), "shoulder_" + side)
        bone("forearm_" + side, (s * (sx + 0.28), 0, 1.44), (s * (sx + 0.53), 0, 1.44), "upper_arm_" + side)
        bone("hand_" + side, (s * (sx + 0.53), 0, 1.44), (s * (sx + 0.71), 0, 1.44), "forearm_" + side)
        bone("thigh_" + side, (s * HIP_X, 0, 0.93), (s * HIP_X, 0, 0.50), "hips")
        bone("shin_" + side, (s * HIP_X, 0, 0.50), (s * HIP_X, 0, 0.085), "thigh_" + side)
        bone("foot_" + side, (s * HIP_X, 0, 0.085), (s * HIP_X, 0.13, 0.02), "shin_" + side)
    h = P["h"]
    for b in eb:
        b.head *= h
        b.tail *= h
    bpy.ops.object.mode_set(mode='OBJECT')
    return ob


def build_human(kind):
    P = params(kind)
    arm = build_armature(P)
    parts = [build_body(P), build_pants(P, "pants_long", 0.125), build_pants(P, "pants_short", 0.560),
             build_sleeves(P), build_skirt(P), build_collar(P)]
    for nm in ("hair_short", "hair_long", "hair_bun", "hair_afro", "hair_pony", "hat_cap", "hat_beanie",
               "hat_police", "glasses", "backpack"):
        parts.append(build_hair(P, nm) if nm.startswith("hair") else (build_hat(P, nm) if nm.startswith("hat") else (build_glasses(P) if nm == "glasses" else build_backpack(P))))
    objs = [p.finish(arm, P["h"], 1 if p.name in ("body", "pants_long", "pants_short", "sleeves", "skirt", "collar") else 0) for p in parts]
    return arm, objs, P


# ----------------------------------------------------------------------------------------- preview

def set_pose(arm_ob, pose):
    for pb in arm_ob.pose.bones:
        pb.rotation_mode = 'QUATERNION'
        pb.rotation_quaternion = Quaternion()
        pb.location = Vector((0.0, 0.0, 0.0))
    for name, (axis, deg) in pose.items():
        pb = arm_ob.pose.bones[name]
        m = pb.bone.matrix_local.to_3x3()
        r = Matrix.Rotation(math.radians(deg), 3, axis)
        pb.rotation_quaternion = (m.inverted() @ r @ m).to_quaternion()


POSE_WALK = {
    "thigh_l": ('X', 28.0), "shin_l": ('X', -14.0), "thigh_r": ('X', -22.0), "shin_r": ('X', -38.0),
    "upper_arm_r": ('Y', 76.0), "forearm_r": ('Z', 22.0), "upper_arm_l": ('Y', -76.0), "forearm_l": ('Z', -12.0),
    "chest": ('Z', 5.0), "head": ('Z', -4.0),
}
POSE_REACH = {
    "upper_arm_r": ('Y', -55.0), "forearm_r": ('Z', 35.0), "upper_arm_l": ('Y', 60.0), "forearm_l": ('Z', -70.0),
    "thigh_l": ('X', 50.0), "shin_l": ('X', -75.0), "thigh_r": ('X', 12.0), "shin_r": ('X', -20.0),
    "spine": ('X', 14.0), "chest": ('X', 8.0),
}


def setup_preview():
    s = bpy.context.scene
    s.render.engine = 'CYCLES'
    s.cycles.samples = 32
    s.cycles.use_denoising = True
    s.render.resolution_x = 480
    s.render.resolution_y = 720
    w = bpy.data.worlds.new("w")
    s.world = w
    w.use_nodes = True
    nt = w.node_tree
    sky = nt.nodes.new('ShaderNodeTexSky')
    sky.sky_type = 'NISHITA'
    sky.sun_elevation = math.radians(38.0)
    sky.sun_rotation = math.radians(200.0)
    nt.links.new(sky.outputs[0], nt.nodes['Background'].inputs[0])
    nt.nodes['Background'].inputs[1].default_value = 0.08
    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=1, y_segments=1, size=30.0)
    g = bpy.data.objects.new("ground", bpy.data.meshes.new("ground"))
    bm.to_mesh(g.data)
    bm.free()
    s.collection.objects.link(g)
    gm = bpy.data.materials.new("ground")
    gm.use_nodes = True
    b = gm.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.25, 0.25, 0.26, 1.0)
    b.inputs["Roughness"].default_value = 0.6
    g.data.materials.append(gm)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    s.collection.objects.link(cam)
    s.camera = cam
    return cam


def render(cam, path, pos, tgt, lens=60.0):
    cam.data.lens = lens
    cam.location = pos
    d = Vector(tgt) - Vector(pos)
    cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
    bpy.context.scene.render.filepath = path
    bpy.ops.render.render(write_still=True)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    do_render = "--no-render" not in argv
    kinds = [a for a in argv if not a.startswith("--")] or ["m", "f"]
    os.makedirs(OUT_MODELS, exist_ok=True)
    os.makedirs(OUT_PREV, exist_ok=True)
    for kind in kinds:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        _MATS.clear()
        arm, objs, P = build_human(kind)
        tris = 0
        for o in objs:
            o.data.calc_loop_triangles()
            tris += len(o.data.loop_triangles)
        # default outfit for the preview: trousers, short hair
        for o in objs:
            if o.name.startswith("hair") and o.name != "hair_short":
                o.hide_render = True
            if o.name in ("pants_short", "sleeves", "skirt", "hat_cap", "hat_beanie", "hat_police", "glasses", "backpack"):
                o.hide_render = True
        if do_render:
            cam = setup_preview()
            h = P["h"]
            tag = "human_" + kind
            render(cam, os.path.join(OUT_PREV, tag + "_front.png"), (0.0, 4.6, 1.0 * h), (0.0, 0.0, 0.92 * h))
            render(cam, os.path.join(OUT_PREV, tag + "_back.png"), (0.0, -4.6, 1.0 * h), (0.0, 0.0, 0.92 * h))
            set_pose(arm, POSE_WALK)
            render(cam, os.path.join(OUT_PREV, tag + "_walk.png"), (3.0, 3.4, 1.3 * h), (0.0, 0.0, 0.92 * h))
            set_pose(arm, POSE_REACH)
            render(cam, os.path.join(OUT_PREV, tag + "_reach.png"), (-2.6, 3.8, 1.2 * h), (0.0, 0.0, 0.92 * h))
            set_pose(arm, {})
            sx = shoulder_x(P)
            render(cam, os.path.join(OUT_PREV, tag + "_hand.png"), (sx + 0.78, 0.42, 1.78), (sx + 0.60, 0.0, 1.42), 85.0)
            render(cam, os.path.join(OUT_PREV, tag + "_upper.png"), (0.55, 1.5, 1.62), (0.05, 0.0, 1.36), 70.0)
            render(cam, os.path.join(OUT_PREV, tag + "_face.png"), (0.28, 0.85, 1.70), (0.0, 0.0, 1.66), 85.0)
            set_pose(arm, POSE_WALK)
            render(cam, os.path.join(OUT_PREV, tag + "_walk_upper.png"), (0.9, 2.2, 1.55), (0.0, 0.0, 1.25), 60.0)
            set_pose(arm, {})
            # every layer visible, for checking the accessory meshes
            for o in objs:
                o.hide_render = False
            render(cam, os.path.join(OUT_PREV, tag + "_layers.png"), (2.4, 3.8, 1.3 * h), (0.0, 0.0, 0.92 * h))
            for o in list(bpy.context.scene.objects):
                if o not in objs and o != arm:
                    bpy.data.objects.remove(o)
        for o in bpy.context.scene.objects:
            o.select_set(o in objs or o == arm)
        path = os.path.join(OUT_MODELS, "human_%s.glb" % kind)
        bpy.ops.export_scene.gltf(filepath=path, export_format='GLB', use_selection=True, export_yup=True,
                                  export_apply=False, export_materials='EXPORT', export_normals=True,
                                  export_skins=True, export_animations=False, export_cameras=False,
                                  export_lights=False)
        print("CHAR %s tris=%d size=%.0f kB -> %s" % (kind, tris, os.path.getsize(path) / 1024.0, path))


if __name__ == "__main__":
    main()
