"""Street furniture, vegetation and billboards for NEON TIDE (Blender 4.3, headless).

    blender -b --python tools/blender/gen_props.py -- [ids...] [--no-render]

Writes assets/models/props/<id>.glb (street furniture, billboards, beach things) and
assets/models/vegetation/<id>.glb (palms, trees, bush), plus preview renders in .vibe/out/props/.

Convention: X east, Y north (Godot -Z), Z up; the origin is on the ground at the foot of the
prop unless stated. Orientation contracts in Godot axes:
  street_lamp         arm reaches along +X over the road
  street_lamp_double  arms reach along +X and -X (medians)
  traffic_light       mast arm reaches along -X, lamps face +Z; on the "signal" material UV2.x
                      is the lamp id (0 red, 1 yellow, 2 green)
  bus_stop            open side faces +Z, ad panel at the +X end
  bench               seat faces +Z
  billboard_1/2/3     ad face looks along +Z, UV 0..1 covers the face (billboard_3: origin at
                      the bottom centre of its back, for a wall)
  stop_sign, parking_meter, news_box, mailbox, food_cart   front faces +Z
  lifeguard_tower     ramp and window face +Z
  shipping_container  long axis along X, doors at +X
  fountain            centred
Materials are a contract with scripts/core/prop_mats.gd (names matter, not colours). UV2 on the
vegetation carries the wind sway weight (x) and a random phase (y).
"""
import bpy
import bmesh
import math
import os
import random
import sys
from mathutils import Vector, Matrix

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen_airport as ga  # noqa: E402  (geometry helpers: box, strut, ball, loft, quads, ngon, wheel)

ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
TEX = os.path.join(ROOT, "assets", "textures", "props")
ADS = os.path.join(ROOT, "assets", "textures", "ads")
PI = math.pi


def T(name):
    return os.path.join(TEX, name + ".png")


# name, base colour, metallic, roughness, emission, emission strength, alpha, texture
MAT_DEFS = [
    ("pole", (0.10, 0.11, 0.12), 0.85, 0.42, None, 0.0, 1.0, None),
    ("steel", (0.55, 0.57, 0.60), 0.90, 0.38, None, 0.0, 1.0, None),
    ("dark", (0.04, 0.045, 0.05), 0.20, 0.50, None, 0.0, 1.0, None),
    ("concrete", (0.60, 0.59, 0.56), 0.0, 0.85, None, 0.0, 1.0, None),
    ("wood", (0.48, 0.30, 0.15), 0.0, 0.60, None, 0.0, 1.0, None),
    ("wood_dark", (0.25, 0.15, 0.08), 0.0, 0.65, None, 0.0, 1.0, None),
    ("white", (0.92, 0.92, 0.90), 0.0, 0.45, None, 0.0, 1.0, None),
    ("yellow", (0.95, 0.72, 0.08), 0.0, 0.50, None, 0.0, 1.0, None),
    ("red", (0.78, 0.06, 0.05), 0.10, 0.40, None, 0.0, 1.0, None),
    ("blue", (0.07, 0.20, 0.55), 0.10, 0.40, None, 0.0, 1.0, None),
    ("green", (0.07, 0.32, 0.18), 0.10, 0.45, None, 0.0, 1.0, None),
    ("orange", (0.98, 0.38, 0.05), 0.0, 0.55, None, 0.0, 1.0, None),
    ("accent", (0.96, 0.42, 0.32), 0.10, 0.40, None, 0.0, 1.0, None),
    ("accent2", (0.08, 0.60, 0.64), 0.10, 0.40, None, 0.0, 1.0, None),
    ("gull_grey", (0.40, 0.43, 0.48), 0.0, 0.60, None, 0.0, 1.0, None),
    ("tint", (0.90, 0.90, 0.90), 0.0, 0.60, None, 0.0, 1.0, None),
    ("rubber", (0.02, 0.02, 0.022), 0.0, 0.88, None, 0.0, 1.0, None),
    ("glass", (0.04, 0.09, 0.13), 0.0, 0.05, None, 0.0, 0.42, None),
    ("water", (0.10, 0.45, 0.55), 0.0, 0.05, None, 0.0, 0.70, None),
    ("glow", (1.0, 0.93, 0.80), 0.0, 0.40, (1.0, 0.86, 0.62), 4.0, 1.0, None),
    ("neon", (1.0, 0.30, 0.55), 0.0, 0.40, (1.0, 0.22, 0.50), 5.0, 1.0, None),
    ("signal", (0.10, 0.10, 0.10), 0.0, 0.30, None, 0.0, 1.0, None),
    ("screen", (0.02, 0.02, 0.025), 0.0, 0.60, None, 0.0, 1.0, None),
    ("ad", (0.80, 0.80, 0.80), 0.0, 0.60, None, 0.0, 1.0, None),
    ("stop", (0.80, 0.10, 0.10), 0.0, 0.50, None, 0.0, 1.0, T("stop")),
    ("bark_palm", (0.50, 0.42, 0.33), 0.0, 0.90, None, 0.0, 1.0, T("bark_palm")),
    ("bark_tree", (0.30, 0.24, 0.19), 0.0, 0.90, None, 0.0, 1.0, T("bark_tree")),
    ("shrub", (0.20, 0.45, 0.20), 0.0, 0.85, None, 0.0, 1.0, T("shrub")),
    ("frond", (0.25, 0.55, 0.25), 0.0, 0.70, None, 0.0, 0.99, T("frond")),
    ("leaves", (0.25, 0.55, 0.25), 0.0, 0.75, None, 0.0, 0.99, T("leaves")),
]
M = {d[0]: i for i, d in enumerate(MAT_DEFS)}


def make_mats():
    out = []
    for name, col, metal, rough, emit, estr, alpha, tex in MAT_DEFS:
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (col[0], col[1], col[2], 1.0)
        b.inputs["Metallic"].default_value = metal
        b.inputs["Roughness"].default_value = rough
        if emit is not None:
            b.inputs["Emission Color"].default_value = (emit[0], emit[1], emit[2], 1.0)
            b.inputs["Emission Strength"].default_value = estr
        if tex is not None:
            t = m.node_tree.nodes.new("ShaderNodeTexImage")
            t.image = bpy.data.images.load(tex)
            m.node_tree.links.new(t.outputs["Color"], b.inputs["Base Color"])
            if alpha < 1.0:
                m.node_tree.links.new(t.outputs["Alpha"], b.inputs["Alpha"])
        m.use_backface_culling = alpha >= 1.0
        out.append(m)
    return out


def set_ad(mats, ad_id):
    node = mats[M["ad"]].node_tree.nodes.get("Image Texture")
    if node is None:
        node = mats[M["ad"]].node_tree.nodes.new("ShaderNodeTexImage")
        mats[M["ad"]].node_tree.links.new(node.outputs["Color"],
                                         mats[M["ad"]].node_tree.nodes["Principled BSDF"].inputs["Base Color"])
    node.image = bpy.data.images.load(os.path.join(ADS, ad_id + ".png"))


def text_mat(mats, tex_name):
    """Cut-out lettering that glows at night (assets/textures/text/<tex_name>.png)."""
    key = "text_" + tex_name
    if key in M:
        return M[key]
    m = bpy.data.materials.new(key)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.09, 0.10, 0.12, 1.0)
    b.inputs["Emission Color"].default_value = (1.0, 0.30, 0.55, 1.0)
    b.inputs["Emission Strength"].default_value = 3.0
    t = m.node_tree.nodes.new("ShaderNodeTexImage")
    t.image = bpy.data.images.load(os.path.join(ROOT, "assets", "textures", "text", tex_name + ".png"))
    m.node_tree.links.new(t.outputs["Color"], b.inputs["Base Color"])
    m.node_tree.links.new(t.outputs["Alpha"], b.inputs["Alpha"])
    m.use_backface_culling = False
    mats.append(m)
    M[key] = len(mats) - 1
    return M[key]


# ------------------------------------------------------------------ helpers with UVs

def _uv(bm):
    return bm.loops.layers.uv.verify()


def _uv2(bm):
    return bm.loops.layers.uv.get("UV2") or bm.loops.layers.uv.new("UV2")


def face(bm, pts, mat, uvs=None, uv2s=None, smooth=False):
    f = bm.faces.new([bm.verts.new(p) for p in pts])
    f.material_index = mat
    f.smooth = smooth
    if uvs is not None:
        uvl = _uv(bm)
        for loop, uv in zip(f.loops, uvs):
            loop[uvl].uv = uv
    if uv2s is not None:
        u2 = _uv2(bm)
        for loop, uv in zip(f.loops, uv2s):
            loop[u2].uv = uv
    return f


def tube(bm, path, radii, segs, mat, v_per_m=0.5, sway_fn=None, phase=0.0, cap=True):
    """Tube along a polyline; UV u goes around, v along the length."""
    uvl, u2 = _uv(bm), _uv2(bm)
    n = len(path)
    rings = []
    v = 0.0
    for i in range(n):
        p = Vector(path[i])
        if i == 0:
            t = (Vector(path[1]) - p).normalized()
        elif i == n - 1:
            t = (p - Vector(path[i - 1])).normalized()
        else:
            t = (Vector(path[i + 1]) - Vector(path[i - 1])).normalized()
        ref = Vector((0.0, 1.0, 0.0)) if abs(t.y) < 0.9 else Vector((1.0, 0.0, 0.0))
        a = t.cross(ref).normalized()
        b = t.cross(a).normalized()
        if i > 0:
            v += (p - Vector(path[i - 1])).length * v_per_m
        ring = [bm.verts.new(p + (a * math.cos(2.0 * PI * k / segs) + b * math.sin(2.0 * PI * k / segs)) * radii[i])
                for k in range(segs)]
        rings.append((ring, v, i / float(n - 1)))
    for i in range(n - 1):
        (r0, v0, t0), (r1, v1, t1) = rings[i], rings[i + 1]
        s0 = sway_fn(t0) if sway_fn else 0.0
        s1 = sway_fn(t1) if sway_fn else 0.0
        for k in range(segs):
            k1 = (k + 1) % segs
            f = bm.faces.new((r0[k], r0[k1], r1[k1], r1[k]))
            f.material_index = mat
            f.smooth = True
            u0, u1 = k / float(segs), (k + 1) / float(segs)
            for loop, uv, w in zip(f.loops, ((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                                   ((s0, phase), (s0, phase), (s1, phase), (s1, phase))):
                loop[uvl].uv = uv
                loop[u2].uv = w
    if cap:
        f = bm.faces.new(rings[-1][0])
        f.material_index = mat


def frond(bm, base, yaw, pitch, length, width, droop, mat, phase, segs=6, fold=0.16):
    """A palm frond: an arched strip with a shallow inverted V cross-section."""
    uvl, u2 = _uv(bm), _uv2(bm)
    dirh = Vector((math.cos(yaw), math.sin(yaw), 0.0))
    side = Vector((-math.sin(yaw), math.cos(yaw), 0.0))
    up = Vector((0.0, 0.0, 1.0))
    p = Vector(base)
    rows = []
    seg = length / segs
    for i in range(segs + 1):
        t = i / float(segs)
        a = pitch - droop * (t ** 1.25) * 1.7
        d = dirh * math.cos(a) + up * math.sin(a)
        nrm = -dirh * math.sin(a) + up * math.cos(a)
        w = width * 0.5 * (1.0 if t < 0.75 else 1.0 - (t - 0.75) * 1.2)
        rows.append((bm.verts.new(p - side * w), bm.verts.new(p + nrm * (w * fold)), bm.verts.new(p + side * w), t))
        p = p + d * seg
    for i in range(segs):
        l0, c0, r0, t0 = rows[i]
        l1, c1, r1, t1 = rows[i + 1]
        for (a, b, c, d, va, vb) in ((l0, c0, c1, l1, 0.0, 0.5), (c0, r0, r1, c1, 0.5, 1.0)):
            f = bm.faces.new((a, b, c, d))
            f.material_index = mat
            f.smooth = True
            for loop, uv in zip(f.loops, ((t0, va), (t0, vb), (t1, vb), (t1, va))):
                loop[uvl].uv = uv
            for loop, w in zip(f.loops, ((0.2 + 0.8 * t0, phase), (0.2 + 0.8 * t0, phase), (0.2 + 0.8 * t1, phase),
                                         (0.2 + 0.8 * t1, phase))):
                loop[u2].uv = w


def card(bm, center, normal, size, mat, sway, phase, roll=0.0, aspect=1.0):
    """A textured quad (leaf cluster) whose normal points along the given direction."""
    c = Vector(center)
    n = Vector(normal).normalized()
    ref = Vector((0.0, 0.0, 1.0)) if abs(n.z) < 0.9 else Vector((1.0, 0.0, 0.0))
    a = n.cross(ref).normalized()
    b = n.cross(a).normalized()
    ca, sa = math.cos(roll), math.sin(roll)
    a2 = a * ca + b * sa
    b2 = b * ca - a * sa
    h = size / 2.0
    pts = [c - a2 * h - b2 * h * aspect, c + a2 * h - b2 * h * aspect, c + a2 * h + b2 * h * aspect,
           c - a2 * h + b2 * h * aspect]
    face(bm, pts, mat, uvs=[(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)], uv2s=[(sway, phase)] * 4)


def uv_box(bm, c, size, mat, scale=1.0, sway=0.0, phase=0.0, taper=1.0, top=True):
    cx, cy, cz = c
    hx, hy, hz = size[0] / 2.0, size[1] / 2.0, size[2] / 2.0
    z0, z1 = cz - hz, cz + hz
    tx, ty = hx * taper, hy * taper
    sides = [
        ([(cx - hx, cy - hy, z0), (cx + hx, cy - hy, z0), (cx + tx, cy - ty, z1), (cx - tx, cy - ty, z1)], size[0]),
        ([(cx + hx, cy - hy, z0), (cx + hx, cy + hy, z0), (cx + tx, cy + ty, z1), (cx + tx, cy - ty, z1)], size[1]),
        ([(cx + hx, cy + hy, z0), (cx - hx, cy + hy, z0), (cx - tx, cy + ty, z1), (cx + tx, cy + ty, z1)], size[0]),
        ([(cx - hx, cy + hy, z0), (cx - hx, cy - hy, z0), (cx - tx, cy - ty, z1), (cx - tx, cy + ty, z1)], size[1]),
    ]
    for pts, w in sides:
        face(bm, pts, mat, uvs=[(0.0, 0.0), (w * scale, 0.0), (w * scale, size[2] * scale), (0.0, size[2] * scale)],
             uv2s=[(sway, phase)] * 4)
    if top:
        face(bm, [(cx - tx, cy - ty, z1), (cx + tx, cy - ty, z1), (cx + tx, cy + ty, z1), (cx - tx, cy + ty, z1)], mat,
             uvs=[(0.0, 0.0), (size[0] * scale, 0.0), (size[0] * scale, size[1] * scale), (0.0, size[1] * scale)],
             uv2s=[(sway, phase)] * 4)


def rx(deg):
    return Matrix.Rotation(math.radians(deg), 4, 'X')


# ------------------------------------------------------------------ street furniture

def build_street_lamp(mats, double=False):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.20, 8), ga.ngon(0.10, 0.20, 8), ga.ngon(0.52, 0.13, 8), ga.ngon(0.64, 0.115, 8)], M["pole"])
    ga.strut(bm, (0, 0, 0.60), (0, 0, 8.25), 0.105, 0.06, M["pole"], 8, caps=False)
    ga.strut(bm, (0, 0, 8.25), (0, 0, 8.48), 0.078, 0.02, M["pole"], 8)
    ga.loft(bm, [ga.ngon(3.02, 0.112, 8), ga.ngon(3.10, 0.112, 8)], M["steel"])
    for s in ((1.0, -1.0) if double else (1.0,)):
        path = [(0.0, 0.0, 7.70), (0.12 * s, 0.0, 8.35), (0.55 * s, 0.0, 8.78), (1.30 * s, 0.0, 8.95), (2.20 * s, 0.0, 8.98)]
        tube(bm, path, [0.055, 0.052, 0.048, 0.044, 0.04], 6, M["pole"])
        ga.box(bm, (2.55 * s, 0.0, 8.975), (0.95, 0.36, 0.11), M["pole"], bevel=0.03)
        ga.box(bm, (2.58 * s, 0.0, 8.908), (0.74, 0.26, 0.03), M["glow"])
        ga.box(bm, (2.55 * s, 0.0, 8.938), (0.975, 0.385, 0.024), M["glow"])
        ga.strut(bm, (0.0, 0.0, 7.30), (0.42 * s, 0.0, 8.20), 0.022, 0.022, M["pole"], 5)
    return [ga.finish(bm, "StreetLampDouble" if double else "StreetLamp", mats)]


def build_traffic_light(mats):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.25, 8), ga.ngon(0.12, 0.25, 8), ga.ngon(0.55, 0.16, 8), ga.ngon(0.70, 0.14, 8)], M["pole"])
    ga.strut(bm, (0, 0, 0.65), (0, 0, 6.30), 0.13, 0.10, M["pole"], 8)
    ga.strut(bm, (0, 0, 6.30), (0, 0, 6.52), 0.12, 0.03, M["pole"], 8)
    path = [(0.0, 0.0, 5.95), (-0.6, 0.0, 6.15), (-2.5, 0.0, 6.32), (-5.6, 0.0, 6.40)]
    tube(bm, path, [0.085, 0.08, 0.065, 0.05], 6, M["pole"])
    ga.strut(bm, (0.0, 0.0, 5.2), (-1.3, 0.0, 6.2), 0.03, 0.03, M["pole"], 5)

    def head(cx, cz, yf):
        ga.box(bm, (cx, yf + 0.13, cz), (0.36, 0.26, 1.06), M["dark"], bevel=0.03)
        ga.box(bm, (cx, yf + 0.215, cz), (0.64, 0.03, 1.36), M["dark"])
        for zz in (cz + 0.67, cz - 0.67):
            ga.box(bm, (cx, yf + 0.205, zz), (0.66, 0.036, 0.03), M["yellow"])
        for sx in (-0.315, 0.315):
            ga.box(bm, (cx + sx, yf + 0.205, cz), (0.03, 0.036, 1.36), M["yellow"])
        for k in range(3):
            z = cz + 0.34 - 0.34 * k
            ring = [(cx + 0.115 * math.cos(2.0 * PI * j / 10), yf - 0.012, z + 0.115 * math.sin(2.0 * PI * j / 10))
                    for j in range(10)]
            face(bm, ring, M["signal"], uv2s=[(float(k), 0.0)] * 10)
            vis = []
            for j in range(6):
                a0, a1 = PI * j / 6.0, PI * (j + 1) / 6.0
                vis.append([(cx + 0.14 * math.cos(a0), yf - 0.02, z + 0.14 * math.sin(a0)),
                            (cx + 0.14 * math.cos(a1), yf - 0.02, z + 0.14 * math.sin(a1)),
                            (cx + 0.14 * math.cos(a1), yf - 0.21, z + 0.14 * math.sin(a1)),
                            (cx + 0.14 * math.cos(a0), yf - 0.21, z + 0.14 * math.sin(a0))])
            ga.quads(bm, vis, M["dark"], ref=(cx, yf - 0.1, z))
            ga.quads(bm, vis, M["dark"], ref=(cx, yf - 0.1, z), inward=True)

    head(-4.6, 5.72, -0.13)
    ga.box(bm, (-4.6, 0.0, 6.30), (0.08, 0.08, 0.22), M["pole"])
    head(0.0, 3.30, -0.37)
    for zz in (2.95, 3.65):
        ga.box(bm, (0.0, -0.14, zz), (0.08, 0.16, 0.06), M["pole"])
    ga.box(bm, (0.0, -0.20, 2.35), (0.30, 0.16, 0.30), M["dark"], bevel=0.02)
    face(bm, [(0.11, -0.285, 2.24), (-0.11, -0.285, 2.24), (-0.11, -0.285, 2.46), (0.11, -0.285, 2.46)], M["signal"],
         uv2s=[(3.0, 0.0)] * 4)
    ga.box(bm, (0.0, -0.15, 1.15), (0.10, 0.08, 0.16), M["yellow"], bevel=0.01)
    return [ga.finish(bm, "TrafficLight", mats)]


def build_bench(mats):
    bm = bmesh.new()
    W = 1.8
    for sx in (-0.80, 0.80):
        ga.box(bm, (sx, -0.22, 0.22), (0.06, 0.06, 0.44), M["dark"])
        ga.box(bm, (sx, 0.25, 0.45), (0.06, 0.06, 0.90), M["dark"])
        ga.box(bm, (sx, 0.0, 0.43), (0.06, 0.56, 0.05), M["dark"])
        ga.box(bm, (sx, -0.02, 0.65), (0.06, 0.50, 0.04), M["dark"])
        ga.box(bm, (sx, -0.25, 0.55), (0.05, 0.05, 0.20), M["dark"])
    for k in range(4):
        ga.box(bm, (0, -0.20 + 0.13 * k, 0.47), (W, 0.10, 0.035), M["wood"], bevel=0.008)
    for k in range(3):
        ga.box(bm, (0, 0.225, 0.60 + 0.13 * k), (W, 0.035, 0.10), M["wood"], bevel=0.008)
    return [ga.finish(bm, "Bench", mats)]


def build_bus_stop(mats):
    bm = bmesh.new()
    for (x, y) in ((-1.8, 0.55), (1.8, 0.55), (-1.8, -0.5), (1.8, -0.5)):
        ga.box(bm, (x, y, 1.30), (0.09, 0.09, 2.60), M["pole"])
    ga.box(bm, (0, 0.05, 2.66), (4.1, 1.5, 0.10), M["accent2"], bevel=0.03)
    ga.box(bm, (0, 0.05, 2.598), (3.4, 0.10, 0.03), M["glow"])
    ga.quads(bm, [[(-1.75, 0.55, 0.35), (1.75, 0.55, 0.35), (1.75, 0.55, 2.3), (-1.75, 0.55, 2.3)]], M["glass"])
    for x in (-0.6, 0.6):
        ga.box(bm, (x, 0.55, 1.3), (0.05, 0.06, 2.0), M["pole"])
    for z in (0.33, 2.32):
        ga.box(bm, (0, 0.55, z), (3.5, 0.05, 0.06), M["pole"])
    ga.quads(bm, [[(-1.8, -0.45, 0.35), (-1.8, 0.5, 0.35), (-1.8, 0.5, 2.3), (-1.8, -0.45, 2.3)]], M["glass"])
    ga.box(bm, (-0.5, 0.32, 0.45), (2.2, 0.38, 0.05), M["wood"], bevel=0.01)
    for x in (-1.4, 0.4):
        ga.box(bm, (x, 0.32, 0.22), (0.06, 0.30, 0.44), M["pole"])
    ga.box(bm, (1.8, 0.05, 1.25), (0.12, 1.34, 1.94), M["dark"])
    face(bm, [(1.865, -0.55, 0.35), (1.865, 0.65, 0.35), (1.865, 0.65, 2.15), (1.865, -0.55, 2.15)], M["ad"],
         uvs=[(0, 0), (1, 0), (1, 1), (0, 1)])
    face(bm, [(1.735, 0.65, 0.35), (1.735, -0.55, 0.35), (1.735, -0.55, 2.15), (1.735, 0.65, 2.15)], M["ad"],
         uvs=[(0, 0), (1, 0), (1, 1), (0, 1)])
    ga.strut(bm, (2.30, -0.5, 0.0), (2.30, -0.5, 2.95), 0.035, 0.035, M["pole"], 6)
    ga.box(bm, (2.30, -0.5, 2.68), (0.52, 0.04, 0.52), M["blue"], bevel=0.01)
    ga.box(bm, (2.30, -0.525, 2.74), (0.36, 0.01, 0.10), M["white"])
    return [ga.finish(bm, "BusStop", mats)]


def build_trash_can(mats):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.24, 10), ga.ngon(0.05, 0.275, 10), ga.ngon(0.72, 0.29, 10), ga.ngon(0.76, 0.275, 10)],
            M["green"])
    ga.loft(bm, [ga.ngon(0.762, 0.25, 10), ga.ngon(0.772, 0.25, 10)], M["dark"])
    for k in range(4):
        a = PI / 4.0 + k * PI / 2.0
        ga.strut(bm, (0.245 * math.cos(a), 0.245 * math.sin(a), 0.76), (0.245 * math.cos(a), 0.245 * math.sin(a), 0.98),
                 0.018, 0.018, M["green"], 5)
    ga.loft(bm, [ga.ngon(0.96, 0.335, 10), ga.ngon(1.02, 0.315, 10), ga.ngon(1.08, 0.16, 10), ga.ngon(1.10, 0.04, 10)],
            M["green"])
    ga.loft(bm, [ga.ngon(0.30, 0.293, 10), ga.ngon(0.36, 0.295, 10)], M["steel"], cap0=False, cap1=False, closed=True,
            ref=(0, 0, 0.33))
    return [ga.finish(bm, "TrashCan", mats)]


def build_hydrant(mats):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.17, 10), ga.ngon(0.04, 0.17, 10), ga.ngon(0.06, 0.12, 10), ga.ngon(0.50, 0.11, 10),
                 ga.ngon(0.52, 0.145, 10), ga.ngon(0.56, 0.145, 10), ga.ngon(0.58, 0.11, 10), ga.ngon(0.66, 0.10, 10),
                 ga.ngon(0.72, 0.06, 10), ga.ngon(0.74, 0.025, 10)], M["red"])
    for s in (-1.0, 1.0):
        ga.strut(bm, (s * 0.10, 0, 0.40), (s * 0.20, 0, 0.40), 0.055, 0.055, M["red"], 8)
        ga.strut(bm, (s * 0.20, 0, 0.40), (s * 0.228, 0, 0.40), 0.072, 0.072, M["yellow"], 8)
    ga.strut(bm, (0, -0.10, 0.36), (0, -0.21, 0.36), 0.07, 0.07, M["red"], 8)
    ga.strut(bm, (0, -0.21, 0.36), (0, -0.238, 0.36), 0.088, 0.088, M["yellow"], 8)
    ga.strut(bm, (0, 0, 0.74), (0, 0, 0.785), 0.03, 0.03, M["yellow"], 6)
    return [ga.finish(bm, "Hydrant", mats)]


def build_bollard(mats):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.11, 8), ga.ngon(0.03, 0.11, 8), ga.ngon(0.06, 0.085, 8), ga.ngon(0.62, 0.085, 8)], M["pole"])
    ga.loft(bm, [ga.ngon(0.62, 0.089, 8), ga.ngon(0.72, 0.089, 8)], M["yellow"])
    ga.loft(bm, [ga.ngon(0.72, 0.085, 8), ga.ngon(0.88, 0.085, 8), ga.ngon(0.93, 0.05, 8), ga.ngon(0.94, 0.012, 8)], M["pole"])
    return [ga.finish(bm, "Bollard", mats)]


def build_parking_meter(mats):
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.09, 8), ga.ngon(0.03, 0.09, 8), ga.ngon(0.05, 0.04, 8), ga.ngon(0.08, 0.035, 8)], M["pole"])
    ga.strut(bm, (0, 0, 0.06), (0, 0, 1.12), 0.035, 0.03, M["pole"], 6)
    ga.box(bm, (0, 0, 1.26), (0.19, 0.13, 0.30), M["pole"], bevel=0.035)
    ga.box(bm, (0, -0.068, 1.30), (0.13, 0.01, 0.10), M["dark"])
    ga.box(bm, (0, -0.068, 1.18), (0.10, 0.012, 0.04), M["yellow"])
    return [ga.finish(bm, "ParkingMeter", mats)]


def build_news_box(mats):
    bm = bmesh.new()
    ga.box(bm, (0, 0, 0.06), (0.46, 0.40, 0.12), M["dark"])
    ga.box(bm, (0, 0, 0.62), (0.50, 0.42, 1.0), M["blue"], bevel=0.02)
    ga.box(bm, (0, -0.213, 0.84), (0.40, 0.012, 0.40), M["dark"])
    ga.box(bm, (0, -0.219, 0.80), (0.32, 0.012, 0.26), M["white"])
    ga.box(bm, (0, -0.219, 0.985), (0.40, 0.012, 0.07), M["yellow"])
    ga.box(bm, (0.14, -0.215, 0.52), (0.08, 0.02, 0.10), M["steel"])
    ga.box(bm, (0, 0.0, 1.14), (0.52, 0.44, 0.05), M["blue"], bevel=0.01)
    return [ga.finish(bm, "NewsBox", mats)]


def build_mailbox(mats):
    bm = bmesh.new()
    prof = [(-0.28, 0.14), (0.28, 0.14), (0.28, 0.95)]
    for k in range(1, 8):
        a = PI * k / 8.0
        prof.append((0.28 * math.cos(a), 0.95 + 0.28 * math.sin(a)))
    prof.append((-0.28, 0.95))
    ga.loft(bm, [[(x, -0.28, z) for x, z in prof], [(x, 0.28, z) for x, z in prof]], M["blue"], smooth=False)
    for sx in (-0.22, 0.22):
        for sy in (-0.22, 0.22):
            ga.box(bm, (sx, sy, 0.07), (0.06, 0.06, 0.14), M["blue"])
    ga.box(bm, (0, -0.285, 1.02), (0.40, 0.02, 0.16), M["dark"])
    ga.box(bm, (0, -0.285, 0.70), (0.34, 0.012, 0.22), M["white"])
    ga.box(bm, (0, -0.292, 1.10), (0.14, 0.02, 0.03), M["steel"])
    return [ga.finish(bm, "Mailbox", mats)]


def build_dumpster(mats):
    bm = bmesh.new()
    r0 = [(-0.85, -0.50, 0.14), (0.85, -0.50, 0.14), (0.85, 0.50, 0.14), (-0.85, 0.50, 0.14)]
    r1 = [(-0.97, -0.58, 1.15), (0.97, -0.58, 1.15), (0.97, 0.58, 1.15), (-0.97, 0.58, 1.15)]
    ga.loft(bm, [r0, r1], M["green"], smooth=False)
    ga.box(bm, (0, 0.02, 1.21), (2.02, 1.22, 0.07), M["dark"], rot=rx(-7.0))
    for sx in (-0.78, 0.78):
        for sy in (-0.42, 0.42):
            ga.wheel(bm, (sx, sy, 0.09), 0.09, 0.06, M["dark"])
    for sx in (-1.0, 1.0):
        ga.box(bm, (sx, 0, 0.85), (0.09, 0.5, 0.09), M["green"])
    ga.box(bm, (0, -0.545, 0.80), (1.2, 0.02, 0.3), M["white"])
    return [ga.finish(bm, "Dumpster", mats)]


def build_cone(mats):
    bm = bmesh.new()
    ga.box(bm, (0, 0, 0.02), (0.38, 0.38, 0.04), M["rubber"], bevel=0.01)
    for (z0, r0, z1, r1, mat) in ((0.04, 0.15, 0.30, 0.105, "orange"), (0.30, 0.105, 0.44, 0.078, "white"),
                                 (0.44, 0.078, 0.70, 0.028, "orange")):
        ga.loft(bm, [ga.ngon(z0, r0, 10), ga.ngon(z1, r1, 10)], M[mat], cap0=False, cap1=False, closed=True, ref=(0, 0, 0.3))
    ga.loft(bm, [ga.ngon(0.70, 0.028, 10), ga.ngon(0.702, 0.028, 10)], M["orange"])
    return [ga.finish(bm, "TrafficCone", mats)]


def build_barrier(mats):
    bm = bmesh.new()
    prof = [(-0.30, 0.0), (0.30, 0.0), (0.30, 0.08), (0.16, 0.28), (0.09, 0.85), (-0.09, 0.85), (-0.16, 0.28), (-0.30, 0.08)]
    ga.loft(bm, [[(x, -1.0, z) for x, z in prof], [(x, 1.0, z) for x, z in prof]], M["concrete"], smooth=False)
    for y in (-0.6, 0.6):
        ga.box(bm, (0, y, 0.56), (0.20, 0.30, 0.10), M["orange"])
    return [ga.finish(bm, "Barrier", mats)]


def build_stop_sign(mats):
    bm = bmesh.new()
    ga.strut(bm, (0, 0, 0.0), (0, 0, 3.05), 0.035, 0.035, M["steel"], 6)
    ga.loft(bm, [ga.ngon(0.0, 0.10, 8), ga.ngon(0.04, 0.10, 8), ga.ngon(0.06, 0.04, 8)], M["concrete"])
    r, zc = 0.40, 2.65
    pts = [(r * math.cos(PI / 8 + k * PI / 4), -0.045, zc + r * math.sin(PI / 8 + k * PI / 4)) for k in range(8)]
    face(bm, pts, M["stop"], uvs=[(0.5 + x / 0.82, 0.5 + (z - zc) / 0.82) for x, y, z in pts])
    back = [(x, -0.038, z) for x, y, z in pts]
    ga.quads(bm, [back[::-1]], M["steel"], ref=(0, 1.0, zc))
    return [ga.finish(bm, "StopSign", mats)]


def build_container(mats):
    bm = bmesh.new()
    L, W, H = 6.06, 2.44, 2.59
    ga.box(bm, (0, 0, H / 2.0), (L - 0.06, W - 0.06, H - 0.06), M["tint"])
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ga.box(bm, (sx * (L / 2 - 0.07), sy * (W / 2 - 0.07), H / 2.0), (0.16, 0.16, H), M["tint"])
    for z in (0.07, H - 0.07):
        for sy in (-1.0, 1.0):
            ga.box(bm, (0, sy * (W / 2 - 0.05), z), (L, 0.12, 0.14), M["tint"])
        for sx in (-1.0, 1.0):
            ga.box(bm, (sx * (L / 2 - 0.05), 0, z), (0.12, W, 0.14), M["tint"])
    for sy in (-0.6, 0.6):
        ga.box(bm, (L / 2 - 0.01, sy, H / 2.0), (0.03, 0.05, H - 0.3), M["steel"])
        for z in (0.7, 1.3, 1.9):
            ga.box(bm, (L / 2 - 0.005, sy, z), (0.04, 0.16, 0.06), M["steel"])
    ga.box(bm, (L / 2 - 0.005, 0, H / 2.0), (0.02, 0.03, H - 0.2), M["dark"])
    return [ga.finish(bm, "Container", mats)]


def build_stunt_ramp(mats):
    """Stunt ramp: the low edge is at the origin, the deck climbs 2.6 m over 9 m towards -Y."""
    bm = bmesh.new()
    L, W, H = 9.0, 5.0, 2.6
    ang = math.atan2(H, L)
    ln = math.hypot(L, H)
    rot = Matrix.Rotation(-ang, 4, 'X')

    def P(x, t, up=0.0):
        """Point on the deck: t = 0 at the low edge, 1 at the top; up = offset along the deck normal."""
        return (x, -L * t - math.sin(ang) * up, H * t + math.cos(ang) * up)
    # deck and its planks
    ga.box(bm, (0.0, -L * 0.5, H * 0.5 - 0.06), (W, ln, 0.12), M["wood"], rot=rot)
    n = 12
    for k in range(n):
        t = (k + 0.5) / n
        ga.box(bm, P(0.0, t, 0.008), (W - 0.3, ln / n - 0.05, 0.02), M["dark"] if k % 2 else M["wood"], rot=rot)
    # chevrons pointing up the ramp
    for t in (0.52, 0.70, 0.88):
        for sx in (-1.0, 1.0):
            c = P(sx * 0.62, t, 0.022)
            ga.box(bm, c, (1.5, 0.26, 0.012), M["yellow"], rot=rot @ Matrix.Rotation(sx * 0.62, 4, 'Z'))
    # side rails
    for sx in (-1.0, 1.0):
        x = sx * (W * 0.5 - 0.06)
        ga.strut(bm, P(x, 0.0, 0.32), P(x, 1.0, 0.32), 0.05, 0.05, M["yellow"], 6)
        ga.strut(bm, P(x, 0.0, 0.06), P(x, 1.0, 0.06), 0.06, 0.06, M["steel"], 6)
        for k in range(7):
            t = k / 6.0
            ga.strut(bm, P(x, t, 0.0), P(x, t, 0.32), 0.035, 0.035, M["yellow"], 5)
        # frame: legs, a diagonal brace
        for t, hgt in ((0.5, 0.5), (0.98, 0.985)):
            y, z = -L * t, H * t
            ga.strut(bm, (x - sx * 0.12, y, 0.0), (x - sx * 0.12, y, z - 0.08), 0.07, 0.07, M["steel"], 6)
        ga.strut(bm, (x - sx * 0.12, -L * 0.5, 0.05), (x - sx * 0.12, -L * 0.98, H * 0.97), 0.045, 0.045, M["steel"], 5)
        ga.strut(bm, (x - sx * 0.12, -L * 0.98, 0.05), (x - sx * 0.12, -L * 0.5, H * 0.48), 0.045, 0.045, M["steel"], 5)
    # cross beams
    for t in (0.5, 0.98):
        ga.box(bm, (0.0, -L * t, H * t - 0.16), (W - 0.2, 0.14, 0.14), M["steel"])
    ga.box(bm, (0.0, -L * 0.98, H * 0.5), (W - 0.2, 0.10, 0.10), M["steel"])
    # warning panel on the back
    ga.box(bm, (0.0, -L - 0.02, H - 0.42), (W - 0.5, 0.05, 0.5), M["yellow"])
    for k in range(5):
        ga.box(bm, (-1.6 + k * 0.8, -L - 0.05, H - 0.42), (0.36, 0.03, 0.5), M["dark"], rot=Matrix.Rotation(0.5, 4, 'Y'))
    return [ga.finish(bm, "StuntRamp", mats)]


# ------------------------------------------------------------------ billboards

def _billboard_frame(bm, W, H, Z0, yf, border):
    face(bm, [(-W / 2, yf, Z0), (W / 2, yf, Z0), (W / 2, yf, Z0 + H), (-W / 2, yf, Z0 + H)], M["ad"],
         uvs=[(0, 0), (1, 0), (1, 1), (0, 1)])
    ga.box(bm, (0, yf + 0.16, Z0 + H / 2.0), (W + 0.5, 0.24, H + 0.5), M["dark"])
    t = border
    for (cx, cz, sx, sz) in ((0, Z0 - 0.2 - t * 0.5, W + 0.5 + 2 * t, t), (0, Z0 + H + 0.2 + t * 0.5, W + 0.5 + 2 * t, t),
                             (-W / 2 - 0.25 - t * 0.5, Z0 + H / 2.0, t, H + 0.5), (W / 2 + 0.25 + t * 0.5, Z0 + H / 2.0, t, H + 0.5)):
        ga.box(bm, (cx, yf + 0.11, cz), (sx, 0.36, sz), M["steel"])


def build_billboard_1(mats):
    set_ad(mats, "verano_cola")
    bm = bmesh.new()
    W, H, Z0 = 12.0, 5.0, 7.0
    _billboard_frame(bm, W, H, Z0, -0.16, 0.12)
    for x in (-3.6, 3.6):
        ga.box(bm, (x, 0.28, (Z0 + H) / 2.0), (0.5, 0.5, Z0 + H), M["steel"])
        ga.box(bm, (x, 0.28, 0.15), (1.1, 1.1, 0.3), M["concrete"])
        ga.strut(bm, (x, 0.5, Z0 + 0.4), (x, 2.3, Z0 + 3.4), 0.07, 0.07, M["steel"], 6)
        ga.box(bm, (x, 1.4, 0.12), (0.5, 2.3, 0.24), M["concrete"])
    for z in (Z0 + 1.2, Z0 + 3.8):
        ga.box(bm, (0, 0.28, z), (7.2, 0.18, 0.18), M["steel"])
    ga.box(bm, (0, -0.78, Z0 - 0.28), (W + 0.6, 0.9, 0.06), M["steel"])
    for z in (Z0 - 0.28, Z0 + 0.62):
        ga.box(bm, (0, -1.21, z), (W + 0.6, 0.04, 0.04), M["steel"])
    for k in range(8):
        ga.box(bm, (-W / 2 + k * W / 7.0, -1.21, Z0 + 0.17), (0.04, 0.04, 0.90), M["steel"])
    for x in (-4.5, -1.5, 1.5, 4.5):
        ga.strut(bm, (x, -1.18, Z0 - 0.2), (x, -2.15, Z0 + 0.38), 0.035, 0.035, M["steel"], 5)
        ga.box(bm, (x, -2.2, Z0 + 0.45), (0.60, 0.24, 0.12), M["dark"], rot=rx(-38.0))
        ga.box(bm, (x, -2.13, Z0 + 0.50), (0.50, 0.17, 0.03), M["glow"], rot=rx(-38.0))
    return [ga.finish(bm, "Billboard1", mats)]


def build_billboard_2(mats):
    set_ad(mats, "verano_cola_p")
    bm = bmesh.new()
    W, H, Z0 = 4.0, 6.0, 2.4
    _billboard_frame(bm, W, H, Z0, -0.14, 0.10)
    ga.strut(bm, (0, 0.22, 0.0), (0, 0.22, Z0 + H), 0.27, 0.22, M["pole"], 10)
    ga.loft(bm, [ga.ngon(0.0, 0.48, 10), ga.ngon(0.22, 0.48, 10), ga.ngon(0.34, 0.30, 10)], M["concrete"])
    for x in (-1.2, 1.2):
        ga.strut(bm, (x, -0.1, Z0 + H + 0.1), (x, -1.05, Z0 + H + 0.55), 0.03, 0.03, M["steel"], 5)
        ga.box(bm, (x, -1.1, Z0 + H + 0.60), (0.55, 0.22, 0.11), M["dark"], rot=rx(-40.0))
        ga.box(bm, (x, -1.04, Z0 + H + 0.65), (0.45, 0.15, 0.03), M["glow"], rot=rx(-40.0))
    return [ga.finish(bm, "Billboard2", mats)]


def build_billboard_3(mats):
    set_ad(mats, "neon_tide")
    bm = bmesh.new()
    W, H = 12.0, 5.0
    face(bm, [(-W / 2, -0.30, 0.0), (W / 2, -0.30, 0.0), (W / 2, -0.30, H), (-W / 2, -0.30, H)], M["ad"],
         uvs=[(0, 0), (1, 0), (1, 1), (0, 1)])
    ga.box(bm, (0, -0.15, H / 2.0), (W + 0.4, 0.28, H + 0.4), M["dark"])
    for (cx, cz, sx, sz) in ((0, -0.30, W + 0.9, 0.08), (0, H + 0.30, W + 0.9, 0.08), (-W / 2 - 0.37, H / 2.0, 0.08, H + 0.6),
                             (W / 2 + 0.37, H / 2.0, 0.08, H + 0.6)):
        ga.box(bm, (cx, -0.33, cz), (sx, 0.08, sz), M["neon"])
    for x in (-4.5, 0.0, 4.5):
        for z in (0.6, H - 0.6):
            ga.box(bm, (x, -0.02, z), (0.14, 0.12, 0.14), M["steel"])
    return [ga.finish(bm, "Billboard3", mats)]


# ------------------------------------------------------------------ beach

def _umbrella(bm, x, y, z_top, r, mat_a, mat_b, pole_mat, z0=0.0):
    ga.strut(bm, (x, y, z0), (x, y, z_top + 0.05), 0.025, 0.025, pole_mat, 6)
    n = 8
    apex = (x, y, z_top)
    for k in range(n):
        a0, a1 = 2.0 * PI * k / n, 2.0 * PI * (k + 1) / n
        p0 = (x + r * math.cos(a0), y + r * math.sin(a0), z_top - 0.38)
        p1 = (x + r * math.cos(a1), y + r * math.sin(a1), z_top - 0.38)
        mat = mat_a if k % 2 == 0 else mat_b
        ga.quads(bm, [[apex, p0, p1]], mat, ref=(x, y, z_top - 2.0))
        ga.quads(bm, [[p0, p1, (p1[0], p1[1], p1[2] - 0.14), (p0[0], p0[1], p0[2] - 0.14)]], mat, ref=(x, y, z_top - 0.3))


def build_umbrella(mats):
    bm = bmesh.new()
    _umbrella(bm, 0.0, 0.0, 2.40, 1.40, M["tint"], M["white"], M["white"])
    return [ga.finish(bm, "BeachUmbrella", mats)]


def build_lounger(mats):
    bm = bmesh.new()
    ga.box(bm, (0, -0.25, 0.28), (0.62, 1.25, 0.05), M["white"], bevel=0.015)
    ga.box(bm, (0, 0.68, 0.47), (0.62, 0.72, 0.05), M["white"], bevel=0.015, rot=rx(32.0))
    ga.box(bm, (0, -0.25, 0.318), (0.52, 1.15, 0.03), M["tint"])
    ga.box(bm, (0, 0.69, 0.515), (0.52, 0.62, 0.03), M["tint"], rot=rx(32.0))
    for sx in (-0.26, 0.26):
        for sy in (-0.75, 0.25):
            ga.box(bm, (sx, sy, 0.13), (0.05, 0.05, 0.26), M["white"])
        ga.strut(bm, (sx, 0.25, 0.26), (sx, 0.92, 0.60), 0.02, 0.02, M["white"], 5)
    return [ga.finish(bm, "SunLounger", mats)]


def build_lifeguard_tower(mats):
    bm = bmesh.new()
    PZ = 2.1
    for sx in (-1.3, 1.3):
        for sy in (-1.3, 1.3):
            ga.strut(bm, (sx, sy, 0.0), (sx * 0.93, sy * 0.93, PZ), 0.09, 0.08, M["white"], 6)
    for (a, b) in (((-1.25, -1.25, 0.4), (1.25, -1.25, 1.7)), ((1.25, -1.25, 0.4), (-1.25, -1.25, 1.7)),
                   ((-1.25, 1.25, 0.4), (1.25, 1.25, 1.7)), ((1.25, 1.25, 0.4), (-1.25, 1.25, 1.7))):
        ga.strut(bm, a, b, 0.035, 0.035, M["white"], 5)
    ga.box(bm, (0, 0, PZ + 0.08), (3.7, 3.7, 0.16), M["wood"])
    ga.box(bm, (0, 0.30, PZ + 1.20), (2.5, 2.3, 2.1), M["accent2"])
    ga.box(bm, (0, 0.30, PZ + 0.42), (2.56, 2.36, 0.52), M["white"])
    ga.box(bm, (0, 0.30, PZ + 2.18), (2.56, 2.36, 0.14), M["white"])
    ga.box(bm, (0, -0.855, PZ + 1.50), (1.7, 0.03, 0.80), M["dark"])
    ga.box(bm, (0, -0.862, PZ + 1.50), (0.06, 0.03, 0.80), M["white"])
    for sx in (-1.255, 1.255):
        ga.box(bm, (sx, 0.30, PZ + 1.50), (0.03, 1.4, 0.80), M["dark"])
    ga.box(bm, (0, 1.455, PZ + 1.10), (0.8, 0.03, 1.7), M["white"])
    z0, z1 = PZ + 2.25, PZ + 3.0
    e = [(-1.85, -1.45), (1.85, -1.45), (1.85, 2.05), (-1.85, 2.05)]
    r0, r1 = (-0.8, 0.30), (0.8, 0.30)
    roof = [[(e[0][0], e[0][1], z0), (e[1][0], e[1][1], z0), (r1[0], r1[1], z1), (r0[0], r0[1], z1)],
            [(e[1][0], e[1][1], z0), (e[2][0], e[2][1], z0), (r1[0], r1[1], z1)],
            [(e[2][0], e[2][1], z0), (e[3][0], e[3][1], z0), (r0[0], r0[1], z1), (r1[0], r1[1], z1)],
            [(e[3][0], e[3][1], z0), (e[0][0], e[0][1], z0), (r0[0], r0[1], z1)]]
    ga.quads(bm, roof, M["accent"], ref=(0.0, 0.30, PZ + 1.0))
    ga.quads(bm, [[(e[0][0], e[0][1], z0), (e[1][0], e[1][1], z0), (e[2][0], e[2][1], z0), (e[3][0], e[3][1], z0)]],
             M["white"], ref=(0.0, 0.30, PZ + 3.5))
    for (x, y) in ((-1.78, -1.78), (1.78, -1.78), (-1.78, 1.78), (1.78, 1.78), (-1.78, 0.0), (1.78, 0.0)):
        ga.box(bm, (x, y, PZ + 0.62), (0.07, 0.07, 0.95), M["white"])
    for (a, b) in (((-1.78, -1.78, PZ + 1.08), (-1.78, 1.78, PZ + 1.08)), ((1.78, -1.78, PZ + 1.08), (1.78, 1.78, PZ + 1.08)),
                   ((-1.78, 1.78, PZ + 1.08), (1.78, 1.78, PZ + 1.08)), ((-1.78, -1.78, PZ + 1.08), (-0.7, -1.78, PZ + 1.08)),
                   ((0.7, -1.78, PZ + 1.08), (1.78, -1.78, PZ + 1.08))):
        ga.strut(bm, a, b, 0.03, 0.03, M["white"], 5)
    ang = math.degrees(math.atan2(PZ + 0.08, 2.9))
    ln = math.hypot(PZ + 0.08, 2.9)
    ga.box(bm, (0, -3.25, (PZ + 0.08) / 2.0), (1.2, ln, 0.08), M["wood"], rot=rx(ang))
    for sx in (-0.6, 0.6):
        ga.strut(bm, (sx, -4.7, 0.95), (sx, -1.8, PZ + 1.03), 0.03, 0.03, M["white"], 5)
        for t in (0.0, 0.5, 1.0):
            y = -4.7 + 2.9 * t
            z = (PZ + 0.08) * t
            ga.box(bm, (sx, y, z + 0.5), (0.05, 0.05, 1.0), M["white"])
    ga.strut(bm, (1.5, -1.5, PZ), (1.5, -1.5, PZ + 4.3), 0.03, 0.025, M["white"], 6)
    flag = [(1.5, -1.5, PZ + 4.25), (2.45, -1.5, PZ + 4.12), (2.45, -1.5, PZ + 3.70), (1.5, -1.5, PZ + 3.60)]
    ga.quads(bm, [flag], M["red"], ref=(0, -3.0, PZ + 4.0))
    ga.quads(bm, [flag], M["red"], ref=(0, -3.0, PZ + 4.0), inward=True)
    return [ga.finish(bm, "LifeguardTower", mats)]


def build_food_cart(mats):
    bm = bmesh.new()
    ga.box(bm, (0, 0, 0.62), (1.5, 0.8, 0.70), M["steel"], bevel=0.02)
    ga.box(bm, (0, 0, 1.0), (1.62, 0.92, 0.05), M["white"])
    ga.box(bm, (0, -0.405, 0.70), (1.1, 0.02, 0.36), M["accent"])
    ga.box(bm, (0, -0.42, 0.70), (0.9, 0.012, 0.12), M["white"])
    ga.box(bm, (0.45, 0.05, 1.13), (0.50, 0.50, 0.22), M["accent"], bevel=0.03)
    ga.box(bm, (-0.40, 0.05, 1.17), (0.50, 0.46, 0.30), M["dark"], bevel=0.02)
    ga.box(bm, (-0.40, -0.185, 1.19), (0.42, 0.012, 0.20), M["glass"])
    for sx in (-0.80, 0.80):
        ga.wheel(bm, (sx, 0.12, 0.27), 0.27, 0.09, M["dark"])
    ga.box(bm, (0.0, 0.12, 0.27), (1.5, 0.06, 0.06), M["dark"])
    ga.strut(bm, (-0.75, 0.0, 0.9), (-1.05, 0.0, 1.0), 0.025, 0.025, M["steel"], 5)
    ga.strut(bm, (-1.05, -0.25, 1.0), (-1.05, 0.25, 1.0), 0.025, 0.025, M["steel"], 5)
    _umbrella(bm, 0.35, 0.10, 2.65, 1.30, M["tint"], M["white"], M["white"], z0=1.0)
    return [ga.finish(bm, "FoodCart", mats)]


def build_fountain(mats):
    bm = bmesh.new()
    n = 24
    angs = [2.0 * PI * k / n for k in range(n)]
    prof = [(4.0, 0.0), (4.0, 0.55), (3.75, 0.62), (3.55, 0.55), (3.55, 0.12)]
    ga.loft(bm, [[(r * math.cos(a), r * math.sin(a), z) for a in angs] for r, z in prof], M["concrete"], cap0=False,
            cap1=False, closed=True, ref=(0, 0, 0.3))
    ga.quads(bm, [[(3.55 * math.cos(a), 3.55 * math.sin(a), 0.42) for a in angs]], M["water"], ref=(0, 0, -1.0))
    ga.loft(bm, [ga.ngon(0.0, 0.75, 12), ga.ngon(0.28, 0.60, 12), ga.ngon(0.95, 0.34, 12), ga.ngon(1.05, 0.34, 12)],
            M["concrete"])
    for (prof2, zw) in (([(0.24, 0.92), (1.30, 1.15), (1.42, 1.26), (1.30, 1.23), (0.20, 1.05)], 1.20),
                        ([(0.14, 1.88), (0.76, 2.06), (0.84, 2.14), (0.74, 2.11), (0.12, 1.98)], 2.09)):
        ga.loft(bm, [[(r * math.cos(a), r * math.sin(a), z) for a in angs[::2]] for r, z in prof2], M["concrete"],
                cap0=False, cap1=False, closed=True, ref=(0, 0, prof2[2][1] - 0.15))
        ga.quads(bm, [[(prof2[3][0] * 0.98 * math.cos(a), prof2[3][0] * 0.98 * math.sin(a), zw) for a in angs[::2]]],
                 M["water"], ref=(0, 0, 0.0))
    ga.loft(bm, [ga.ngon(1.0, 0.23, 10), ga.ngon(1.9, 0.15, 10)], M["concrete"])
    ga.ball(bm, (0, 0, 2.36), 0.17, M["concrete"], 10)
    return [ga.finish(bm, "Fountain", mats)]


# ------------------------------------------------------------------ vegetation

def build_palm(mats, seed, height, lean, n_fronds, name):
    rnd = random.Random(seed)
    bm = bmesh.new()
    n = 9
    path, radii = [], []
    for i in range(n + 1):
        t = i / float(n)
        path.append(Vector((lean * height * (t ** 1.7), 0.0, height * t)))
        radii.append(0.135 + 0.11 * (1.0 - t) ** 3 + 0.12 * max(0.0, 1.0 - t * 9.0))
    tube(bm, path, radii, 8, M["bark_palm"], v_per_m=0.5, sway_fn=lambda t: 0.30 * t * t, phase=rnd.random(), cap=False)
    top = path[-1]
    ga.strut(bm, top - Vector((0, 0, 0.05)), top + Vector((0, 0, 0.60)), 0.155, 0.11, M["green"], 8)
    crown = top + Vector((0, 0, 0.55))
    for k in range(4):
        a = 2.0 * PI * k / 4.0 + rnd.uniform(-0.4, 0.4)
        ga.ball(bm, crown + Vector((0.21 * math.cos(a), 0.21 * math.sin(a), -0.20 - 0.07 * (k % 2))), 0.115, M["wood"], 8)
    # three crowns of fronds: young ones up top, the full crown, and a skirt hanging below it
    layers = [(6, 56.0, 80.0, 3.1, 0.55), (n_fronds - 14, 16.0, 44.0, 4.0, 0.80), (5, -14.0, 4.0, 3.7, 0.55),
              (3, -40.0, -22.0, 2.9, 0.30)]
    for (cnt, p0, p1, ln, droop) in layers:
        for k in range(cnt):
            yaw = 2.0 * PI * (k + rnd.random() * 0.6) / cnt
            frond(bm, crown, yaw, math.radians(rnd.uniform(p0, p1)), ln * rnd.uniform(0.88, 1.08), 1.45, droop,
                  M["frond"], rnd.random(), segs=8, fold=0.30)
    return [ga.finish(bm, name, mats)]


def _sphere_normals(obj, mat_name, centre, lift=0.30):
    """Custom normals for a foliage shell: every vertex of the leaf material points away from the
    crown centre, so the cards shade like one soft volume instead of a hundred flat quads."""
    me = obj.data
    idx = [i for i, m in enumerate(me.materials) if m.name == mat_name]
    if not idx:
        return
    leaf = [False] * len(me.vertices)
    for p in me.polygons:
        if p.material_index in idx:
            for vi in p.vertices:
                leaf[vi] = True
    c = Vector(centre)
    normals = []
    for v in me.vertices:
        n = v.co - c
        if leaf[v.index] and n.length > 1e-5:
            n = n.normalized()
            n = Vector((n.x, n.y, n.z + lift)).normalized()
            normals.append((n.x, n.y, n.z))
        else:
            normals.append((0.0, 0.0, 0.0))
    me.normals_split_custom_set_from_vertices(normals)


def build_tree(mats, seed, height, crown_r, crown_h, n_cards, name):
    rnd = random.Random(seed)
    bm = bmesh.new()
    th = height * 0.42
    # a trunk with a root flare and a slight bend
    path = [Vector((0, 0, 0)), Vector((0.02, 0.0, th * 0.12)), Vector((0.06, 0.03, th * 0.5)), Vector((0.12, 0.0, th))]
    tube(bm, path, [0.36, 0.25, 0.19, 0.15], 8, M["bark_tree"], v_per_m=0.5, sway_fn=lambda t: 0.05 * t, phase=rnd.random(), cap=False)
    top = path[-1]
    centre = Vector((0.12, 0.0, th + crown_h * 0.45))
    # limbs, each with a fork; every tip carries a clump of leaves
    clumps = []
    limbs = 5
    for k in range(limbs):
        a = 2.0 * PI * (k + rnd.uniform(-0.25, 0.25)) / limbs
        end = centre + Vector((math.cos(a), math.sin(a), 0.0)) * crown_r * rnd.uniform(0.46, 0.62) + Vector((0, 0, crown_h * rnd.uniform(-0.06, 0.20)))
        mid = (top + end) * 0.5 + Vector((0, 0, 0.25))
        tube(bm, [top, mid, end], [0.12, 0.08, 0.045], 6, M["bark_tree"], v_per_m=0.5, sway_fn=lambda t: 0.05 + 0.10 * t, phase=rnd.random(), cap=False)
        clumps.append(end)
        a2 = a + rnd.uniform(0.5, 0.9) * (1.0 if k % 2 == 0 else -1.0)
        end2 = mid + Vector((math.cos(a2), math.sin(a2), 0.0)) * crown_r * rnd.uniform(0.30, 0.44) + Vector((0, 0, crown_h * rnd.uniform(0.06, 0.24)))
        tube(bm, [mid, (mid + end2) * 0.5 + Vector((0, 0, 0.12)), end2], [0.065, 0.045, 0.025], 5, M["bark_tree"], v_per_m=0.5, sway_fn=lambda t: 0.05 + 0.10 * t, phase=rnd.random(), cap=False)
        clumps.append(end2)
    clumps.append(centre + Vector((0, 0, crown_h * 0.30)))
    clumps.append(centre + Vector((rnd.uniform(-0.3, 0.3), rnd.uniform(-0.3, 0.3), -crown_h * 0.04)))
    per = max(3, int(round(n_cards / float(len(clumps)))))
    for c in clumps:
        for k in range(per + rnd.randint(-1, 1)):
            d = Vector((rnd.uniform(-1, 1), rnd.uniform(-1, 1), rnd.uniform(-0.5, 1.0)))
            if d.length < 0.05:
                continue
            d.normalize()
            pos = c + d * (rnd.uniform(0.30, 1.0) * crown_r * 0.40)
            out = (pos - centre).normalized()
            nrm = (out * 0.75 + Vector((rnd.uniform(-1, 1), rnd.uniform(-1, 1), rnd.uniform(-0.2, 1.0))).normalized() * 0.65).normalized()
            sway = 0.22 + 0.35 * max(0.0, min(1.0, (pos.z - centre.z) / (crown_h * 0.5) * 0.5 + 0.5))
            card(bm, pos, nrm, rnd.uniform(1.9, 2.9), M["leaves"], sway, rnd.random(), roll=rnd.uniform(0, 2 * PI))
    obj = ga.finish(bm, name, mats)
    _sphere_normals(obj, "leaves", centre)
    return [obj]

def build_bush(mats):
    rnd = random.Random(5)
    bm = bmesh.new()
    for k in range(11):
        d = Vector((rnd.uniform(-1, 1), rnd.uniform(-1, 1), rnd.uniform(0.0, 0.9))).normalized()
        pos = Vector((d.x * 0.55, d.y * 0.55, 0.35 + d.z * 0.35))
        nrm = (d + Vector((rnd.uniform(-0.4, 0.4), rnd.uniform(-0.4, 0.4), 0.5))).normalized()
        card(bm, pos, nrm, rnd.uniform(1.0, 1.5), M["leaves"], 0.18, rnd.random(), roll=rnd.uniform(0, 2 * PI))
    obj = ga.finish(bm, "Bush", mats)
    _sphere_normals(obj, "leaves", (0.0, 0.0, 0.30), lift=0.5)
    return [obj]


def build_planter(mats):
    bm = bmesh.new()
    ga.box(bm, (0, 0, 0.25), (1.8, 0.7, 0.5), M["concrete"], bevel=0.03)
    ga.box(bm, (0, 0, 0.47), (1.64, 0.54, 0.08), M["dark"])
    uv_box(bm, (0, 0, 0.80), (1.62, 0.58, 0.62), M["shrub"], scale=0.9, sway=0.12, phase=0.3, taper=0.78)
    return [ga.finish(bm, "Planter", mats)]


def build_bus_stop_ad(mats):
    set_ad(mats, "flamingo_air_p")
    return build_bus_stop(mats)


# ------------------------------------------------------------------ marina promenade

def _awning(bm, x0, x1, y_back, y_front, z_back, z_front, n, mat_a, mat_b, valance=0.22):
    """Striped awning sloping from the back edge down to the front edge (-Y), with a hanging valance."""
    dy, dz = y_back - y_front, z_back - z_front
    ln = math.hypot(dy, dz)
    rot = rx(math.degrees(math.atan2(dz, dy)))
    cy, cz = (y_back + y_front) * 0.5, (z_back + z_front) * 0.5
    w = (x1 - x0) / n
    for k in range(n):
        mat = mat_a if k % 2 == 0 else mat_b
        xa = x0 + k * w
        ga.box(bm, (xa + w * 0.5, cy, cz), (w, ln, 0.02), mat, rot=rot)
        if valance > 0.0:
            ga.box(bm, (xa + w * 0.5, y_front, z_front - valance * 0.5), (w, 0.02, valance), mat)


def build_market_stall(mats):
    bm = bmesh.new()
    W, D = 3.2, 2.2
    hx, hy = W * 0.5, D * 0.5
    for sx in (-1.0, 1.0):
        ga.box(bm, (sx * (hx - 0.05), hy - 0.05, 1.45), (0.08, 0.08, 2.9), M["wood"])
        ga.box(bm, (sx * (hx - 0.05), -hy + 0.25, 1.14), (0.08, 0.08, 2.28), M["wood"])
        ga.box(bm, (sx * (hx - 0.05), 0.10, 2.58), (0.06, 1.99, 0.06), M["wood"], rot=rx(17.5))
    ga.box(bm, (0.0, hy - 0.05, 2.88), (W, 0.07, 0.07), M["wood"])
    ga.box(bm, (0.0, -hy + 0.25, 2.26), (W, 0.07, 0.07), M["wood"])
    _awning(bm, -hx - 0.15, hx + 0.15, hy + 0.10, -hy - 0.40, 2.98, 2.20, 10, M["tint"], M["white"])
    # counter with a coloured skirt
    ga.box(bm, (0.0, -hy + 0.55, 0.45), (W - 0.2, 0.9, 0.9), M["wood"])
    ga.box(bm, (0.0, -hy + 0.55, 0.925), (W - 0.06, 1.0, 0.05), M["white"], bevel=0.01)
    ga.box(bm, (0.0, -hy + 0.085, 0.47), (W - 0.36, 0.02, 0.66), M["tint"])
    # produce: three crates tilted towards the customer
    a = math.radians(14.0)
    for cx, col in ((-1.0, "orange"), (0.0, "red"), (1.0, "green")):
        ga.box(bm, (cx, -hy + 0.52, 1.03), (0.86, 0.62, 0.14), M["wood"], rot=rx(14.0))
        for ix in range(3):
            for iy in range(2):
                lx, ly = (ix - 1) * 0.26, (iy - 0.5) * 0.27
                py = ly * math.cos(a) - 0.09 * math.sin(a)
                pz = ly * math.sin(a) + 0.09 * math.cos(a)
                ga.ball(bm, (cx + lx, -hy + 0.52 + py, 1.03 + pz), 0.115, M[col], 6)
    # a stack of crates with melons beside the stall
    ga.box(bm, (-hx + 0.45, 0.55, 0.22), (0.74, 0.52, 0.44), M["wood"], bevel=0.01)
    ga.box(bm, (-hx + 0.48, 0.52, 0.64), (0.70, 0.50, 0.40), M["wood"], bevel=0.01, rot=Matrix.Rotation(0.2, 4, 'Z'))
    for mx, my in ((0.92, 0.42), (1.14, 0.66), (0.88, 0.74)):
        ga.ball(bm, (hx - 0.55 + (mx - 1.0), my, 0.15), 0.16, M["yellow"], 8)
    # shelves of jars on the back wall
    for sz in (1.25, 1.75):
        ga.box(bm, (0.0, hy - 0.22, sz), (W - 0.3, 0.30, 0.04), M["wood"])
    for k, col in enumerate(("accent", "yellow", "accent2", "white", "orange", "red")):
        ga.strut(bm, (-1.2 + k * 0.48, hy - 0.22, 1.27), (-1.2 + k * 0.48, hy - 0.22, 1.49 + 0.04 * (k % 2)), 0.07, 0.07,
                 M[col], 8)
    # lanterns under the awning
    for lx in (-0.8, 0.8):
        ga.strut(bm, (lx, -hy + 0.02, 2.30), (lx, -hy + 0.02, 2.06), 0.008, 0.008, M["dark"], 4)
        ga.strut(bm, (lx, -hy + 0.02, 2.06), (lx, -hy + 0.02, 2.02), 0.05, 0.07, M["dark"], 8)
        ga.ball(bm, (lx, -hy + 0.02, 1.94), 0.085, M["glow"], 8)
    return [ga.finish(bm, "MarketStall", mats)]


def _chair(bm, x, y, face):
    """A cafe chair at (x, y) whose sitter looks along the angle `face` (radians, from +X)."""
    rot = Matrix.Rotation(face + PI * 0.5, 4, 'Z')      # local -Y is the way the sitter looks
    c, s = math.cos(face + PI * 0.5), math.sin(face + PI * 0.5)

    def P(lx, ly, lz):
        return (x + lx * c - ly * s, y + lx * s + ly * c, lz)
    ga.box(bm, P(0.0, 0.0, 0.45), (0.40, 0.40, 0.04), M["wood"], rot=rot)
    ga.box(bm, P(0.0, 0.19, 0.72), (0.40, 0.035, 0.34), M["wood"], rot=rot)
    for lx in (-0.17, 0.17):
        for ly in (-0.17, 0.17):
            ga.strut(bm, P(lx, ly, 0.0), P(lx, ly, 0.44), 0.016, 0.016, M["steel"], 5, caps=False)
        ga.strut(bm, P(lx, 0.19, 0.44), P(lx, 0.19, 0.90), 0.016, 0.016, M["steel"], 5)


def build_cafe_table(mats):
    bm = bmesh.new()
    ga.strut(bm, (0.0, 0.0, 0.72), (0.0, 0.0, 0.75), 0.45, 0.45, M["white"], 16)
    ga.strut(bm, (0.0, 0.0, 0.03), (0.0, 0.0, 0.72), 0.035, 0.035, M["dark"], 6, caps=False)
    ga.strut(bm, (0.0, 0.0, 0.0), (0.0, 0.0, 0.03), 0.27, 0.25, M["dark"], 12)
    for a in (0.55, 0.55 + PI, 0.55 + PI * 0.5):
        _chair(bm, 0.80 * math.cos(a), 0.80 * math.sin(a), a + PI)
    _umbrella(bm, 0.0, 0.0, 2.45, 1.40, M["tint"], M["white"], M["white"])
    # cups and a plate
    for cx, cy in ((0.20, 0.08), (-0.16, -0.14)):
        ga.strut(bm, (cx, cy, 0.75), (cx, cy, 0.765), 0.075, 0.075, M["white"], 8)
        ga.strut(bm, (cx, cy, 0.765), (cx, cy, 0.83), 0.032, 0.045, M["white"], 8)
    ga.strut(bm, (-0.05, 0.24, 0.75), (-0.05, 0.24, 0.76), 0.10, 0.10, M["accent"], 10)
    return [ga.finish(bm, "CafeTable", mats)]


def build_kiosk(mats):
    bm = bmesh.new()
    W, D = 4.2, 3.0
    hx, hy = W * 0.5, D * 0.5
    ga.box(bm, (0.0, 0.0, 0.06), (W, D, 0.12), M["concrete"])
    ga.box(bm, (0.0, 0.30, 1.40), (W - 0.2, D - 0.8, 2.6), M["white"], bevel=0.02)
    for sx in (-1.0, 1.0):
        ga.box(bm, (sx * (hx - 0.1), -hy + 0.4, 1.40), (0.12, 0.8, 2.6), M["accent2"])
    ga.box(bm, (0.0, -hy + 0.06, 0.56), (W - 0.2, 0.12, 1.0), M["accent2"])
    ga.box(bm, (0.0, -hy + 0.25, 1.085), (W - 0.1, 0.62, 0.05), M["wood"], bevel=0.01)
    # the hatch: dark back wall, shelves, cups, the machine
    ga.box(bm, (0.0, -0.79, 1.85), (W - 0.5, 0.02, 1.5), M["dark"])
    for sz in (1.55, 2.05):
        ga.box(bm, (0.0, -0.92, sz), (W - 0.7, 0.24, 0.03), M["wood"])
        for k in range(6):
            ga.strut(bm, (-1.35 + k * 0.30, -0.92, sz + 0.015), (-1.35 + k * 0.30, -0.92, sz + 0.13), 0.045, 0.055,
                     M["white" if k % 3 else "accent"], 8)
    ga.box(bm, (1.25, -0.95, 1.30), (0.62, 0.34, 0.38), M["steel"], bevel=0.02)
    ga.box(bm, (1.25, -1.125, 1.34), (0.44, 0.012, 0.16), M["dark"])
    # roof with a fascia, a lit menu board and neon along the edge
    ga.box(bm, (0.0, 0.0, 2.76), (W + 0.5, D + 0.5, 0.16), M["white"], bevel=0.03)
    ga.box(bm, (0.0, 0.0, 2.66), (W + 0.3, D + 0.3, 0.06), M["accent"])
    ga.box(bm, (0.0, -hy - 0.30, 3.06), (2.8, 0.06, 0.52), M["dark"])
    for k in range(3):
        ga.box(bm, (-0.25, -hy - 0.335, 3.20 - k * 0.14), (1.9 - 0.35 * k, 0.012, 0.045), M["glow"])
    ga.strut(bm, (-hx - 0.27, -hy - 0.27, 2.87), (hx + 0.27, -hy - 0.27, 2.87), 0.025, 0.025, M["neon"], 6)
    for sx in (-1.0, 1.0):
        ga.strut(bm, (sx * (hx + 0.27), -hy - 0.27, 2.87), (sx * (hx + 0.27), hy + 0.27, 2.87), 0.025, 0.025, M["neon"], 6)
    _awning(bm, -hx - 0.05, hx + 0.05, -hy + 0.10, -hy - 1.15, 2.60, 2.22, 12, M["tint"], M["white"])
    # the cup on the roof
    ga.strut(bm, (0.9, 0.2, 2.84), (0.9, 0.2, 2.88), 0.52, 0.56, M["white"], 16)
    ga.strut(bm, (0.9, 0.2, 2.88), (0.9, 0.2, 3.46), 0.30, 0.43, M["white"], 16)
    ga.strut(bm, (0.9, 0.2, 3.455), (0.9, 0.2, 3.47), 0.39, 0.39, M["wood"], 16)
    for p0, p1 in (((1.32, 0.2, 3.36), (1.54, 0.2, 3.30)), ((1.54, 0.2, 3.30), (1.54, 0.2, 3.06)),
                   ((1.54, 0.2, 3.06), (1.25, 0.2, 3.00))):
        ga.strut(bm, p0, p1, 0.04, 0.04, M["white"], 6)
    # bar stools
    for sx in (-1.2, 0.0, 1.2):
        ga.strut(bm, (sx, -hy - 0.55, 0.0), (sx, -hy - 0.55, 0.03), 0.20, 0.19, M["dark"], 10)
        ga.strut(bm, (sx, -hy - 0.55, 0.03), (sx, -hy - 0.55, 0.72), 0.03, 0.03, M["steel"], 6, caps=False)
        ga.strut(bm, (sx, -hy - 0.55, 0.72), (sx, -hy - 0.55, 0.78), 0.18, 0.18, M["accent"], 12)
    return [ga.finish(bm, "Kiosk", mats)]


def build_cinema_screen(mats):
    bm = bmesh.new()
    SW, SH, Z0 = 14.0, 7.875, 3.2
    hw = SW * 0.5
    zc = Z0 + SH * 0.5
    face(bm, [(-hw, -0.05, Z0), (hw, -0.05, Z0), (hw, -0.05, Z0 + SH), (-hw, -0.05, Z0 + SH)], M["screen"],
         uvs=[(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)])
    # frame and back
    ga.box(bm, (0.0, 0.0, Z0 + SH + 0.2), (SW + 0.8, 0.3, 0.4), M["dark"])
    ga.box(bm, (0.0, 0.0, Z0 - 0.2), (SW + 0.8, 0.3, 0.4), M["dark"])
    for sx in (-1.0, 1.0):
        ga.box(bm, (sx * (hw + 0.2), 0.0, zc), (0.4, 0.3, SH), M["dark"])
    ga.box(bm, (0.0, 0.30, zc), (SW + 0.8, 0.2, SH + 0.8), M["dark"])
    # marquee bulbs along the top
    n = 21
    for k in range(n):
        x = -hw + SW * k / (n - 1)
        ga.strut(bm, (x, -0.17, Z0 + SH + 0.2), (x, -0.25, Z0 + SH + 0.2), 0.06, 0.06, M["glow"], 6)
    # truss towers and back stays
    top = Z0 + SH + 0.6
    for sx in (-1.0, 1.0):
        x0, x1 = sx * (hw + 0.2) - 0.35, sx * (hw + 0.2) + 0.35
        for x in (x0, x1):
            for y in (0.45, 1.65):
                ga.strut(bm, (x, y, 0.0), (x, y, top), 0.06, 0.06, M["steel"], 6)
        steps = 8
        for k in range(steps):
            za, zb = top * k / steps, top * (k + 1) / steps
            for x in (x0, x1):
                ga.strut(bm, (x, 0.45, za), (x, 1.65, zb), 0.03, 0.03, M["steel"], 5, caps=False)
                ga.strut(bm, (x, 1.65, za), (x, 0.45, zb), 0.03, 0.03, M["steel"], 5, caps=False)
            ga.strut(bm, (x0, 0.45, zb), (x1, 0.45, zb), 0.03, 0.03, M["steel"], 5, caps=False)
            ga.strut(bm, (x0, 1.65, zb), (x1, 1.65, zb), 0.03, 0.03, M["steel"], 5, caps=False)
        ga.strut(bm, (sx * (hw + 0.2), 1.65, top - 0.3), (sx * (hw + 0.2), 6.2, 0.0), 0.08, 0.08, M["steel"], 6)
        ga.box(bm, (sx * (hw + 0.2), 6.2, 0.1), (0.9, 0.9, 0.2), M["concrete"])
        # speaker stack
        ga.box(bm, (sx * (hw + 1.5), -0.2, 0.95), (1.0, 0.8, 1.9), M["dark"], bevel=0.03)
        for z, r in ((1.40, 0.30), (0.55, 0.36)):
            ga.strut(bm, (sx * (hw + 1.5), -0.60, z), (sx * (hw + 1.5), -0.63, z), r, r * 0.92, M["steel"], 12)
            ga.strut(bm, (sx * (hw + 1.5), -0.63, z), (sx * (hw + 1.5), -0.66, z), r * 0.35, r * 0.3, M["dark"], 10)
    return [ga.finish(bm, "CinemaScreen", mats)]


def build_crate(mats):
    bm = bmesh.new()
    ga.box(bm, (0.0, 0.0, 0.30), (0.78, 0.78, 0.58), M["wood"])
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ga.box(bm, (sx * 0.38, sy * 0.38, 0.30), (0.07, 0.07, 0.60), M["wood_dark"])
    for z in (0.06, 0.54):
        ga.box(bm, (0.0, 0.0, z), (0.84, 0.84, 0.07), M["wood_dark"])
    return [ga.finish(bm, "Crate", mats)]


def build_barrel(mats):
    bm = bmesh.new()
    n = 14
    prof = [(0.29, 0.0), (0.335, 0.22), (0.35, 0.45), (0.335, 0.68), (0.29, 0.90)]
    ga.loft(bm, [[(r * math.cos(2.0 * PI * k / n), r * math.sin(2.0 * PI * k / n), z) for k in range(n)]
               for r, z in prof], M["wood"], cap0=True, cap1=True, closed=True)
    for z in (0.16, 0.45, 0.74):
        r = 0.345 if z == 0.45 else 0.332
        ga.loft(bm, [[(r * math.cos(2.0 * PI * k / n), r * math.sin(2.0 * PI * k / n), z + dz) for k in range(n)]
                   for dz in (-0.025, 0.025)], M["steel"], cap0=False, cap1=False, closed=True)
    return [ga.finish(bm, "Barrel", mats)]


def build_marina_sign(mats):
    bm = bmesh.new()
    W, H = 10.0, 5.6
    hx = W * 0.5
    for sx in (-1.0, 1.0):
        ga.strut(bm, (sx * hx, 0.0, 0.0), (sx * hx, 0.0, H), 0.12, 0.10, M["steel"], 8)
        ga.box(bm, (sx * hx, 0.0, 0.15), (0.55, 0.55, 0.3), M["concrete"], bevel=0.03)
        ga.ball(bm, (sx * hx, 0.0, H + 0.12), 0.17, M["glow"], 8)
    ga.box(bm, (0.0, 0.0, H - 0.78), (W + 0.3, 0.16, 1.5), M["dark"])
    ga.box(bm, (0.0, 0.0, H - 0.01), (W + 0.5, 0.24, 0.10), M["steel"])
    tm = text_mat(mats, "marina")
    tw = 9.2
    th = tw * 192.0 / 1024.0
    for sy, rx_ in ((-1.0, 1.0), (1.0, -1.0)):
        c = Vector((0.0, sy * 0.09, H - 0.78))
        r, u = Vector((rx_, 0.0, 0.0)), Vector((0.0, 0.0, 1.0))
        pts = [c - r * tw * 0.5 - u * th * 0.5, c + r * tw * 0.5 - u * th * 0.5,
               c + r * tw * 0.5 + u * th * 0.5, c - r * tw * 0.5 + u * th * 0.5]
        face(bm, [tuple(p) for p in pts], tm, uvs=[(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)])
        ga.strut(bm, (-hx, sy * 0.10, H - 0.08), (hx, sy * 0.10, H - 0.08), 0.03, 0.03, M["neon"], 6)
        ga.strut(bm, (-hx, sy * 0.10, H - 1.48), (hx, sy * 0.10, H - 1.48), 0.03, 0.03, M["neon"], 6)
    return [ga.finish(bm, "MarinaSign", mats)]


# ------------------------------------------------------------------ busker and fishermen

def _catmull(pts, n):
    """Resamples a polyline of 2D points as a Catmull-Rom spline with n points per span."""
    out = []
    m = len(pts)
    for i in range(m - 1):
        p0 = pts[max(i - 1, 0)]
        p1 = pts[i]
        p2 = pts[i + 1]
        p3 = pts[min(i + 2, m - 1)]
        for k in range(n):
            t = k / float(n)
            t2 = t * t
            t3 = t2 * t
            out.append(tuple(0.5 * (2.0 * p1[j] + (p2[j] - p0[j]) * t
                                    + (2.0 * p0[j] - 5.0 * p1[j] + 4.0 * p2[j] - p3[j]) * t2
                                    + (3.0 * p1[j] - p0[j] - 3.0 * p2[j] + p3[j]) * t3) for j in range(2)))
    out.append(tuple(pts[-1]))
    return out


def _taper(part, x0, x1, w0, w1, y0, y1, mat):
    """A bar along X: half-width w0 at x0 and w1 at x1 (in Z), depth y0..y1."""
    rings = [[(x0, y0, -w0), (x0, y0, w0), (x0, y1, w0), (x0, y1, -w0)],
             [(x1, y0, -w1), (x1, y0, w1), (x1, y1, w1), (x1, y1, -w1)]]
    ga.loft(part, rings, mat, smooth=False)


def build_guitar(mats):
    """Acoustic guitar held by the busker.  Godot axes: +X runs along the neck to the headstock,
    +Z is the soundboard normal and +Y is the top edge of the body; the origin is the centre of
    the sound hole on the soundboard."""
    bm = bmesh.new()
    tau = 2.0 * math.pi
    half = [(-0.280, 0.0), (-0.272, 0.075), (-0.240, 0.140), (-0.185, 0.178), (-0.120, 0.185),
            (-0.060, 0.160), (-0.010, 0.122), (0.040, 0.120), (0.090, 0.138), (0.140, 0.142),
            (0.185, 0.115), (0.205, 0.060), (0.210, 0.0)]
    up = _catmull(half, 3)                                   # tail -> neck joint, z >= 0
    outline = up + [(x, -z) for (x, z) in reversed(up[1:-1])]
    ga.loft(bm, [[(x, 0.0, z) for (x, z) in outline], [(x, 0.095, z) for (x, z) in outline]], M["wood_dark"])
    ga.quads(bm, [[(x * 0.985 - 0.003, -0.002, z * 0.965) for (x, z) in outline]], M["wood"], ref=(0.0, 1.0, 0.0))
    hole = [(0.045 * math.cos(tau * k / 16), -0.004, 0.045 * math.sin(tau * k / 16)) for k in range(16)]
    ga.quads(bm, [hole], M["dark"], ref=(0.0, 1.0, 0.0))
    ros = []
    for k in range(16):
        a0, a1 = tau * k / 16, tau * (k + 1) / 16
        ros.append([(0.050 * math.cos(a0), -0.004, 0.050 * math.sin(a0)), (0.050 * math.cos(a1), -0.004, 0.050 * math.sin(a1)),
                    (0.060 * math.cos(a1), -0.004, 0.060 * math.sin(a1)), (0.060 * math.cos(a0), -0.004, 0.060 * math.sin(a0))])
    ga.quads(bm, ros, M["accent2"], ref=(0.0, 1.0, 0.0))
    ga.box(bm, (-0.125, -0.008, 0.0), (0.030, 0.012, 0.120), M["dark"])          # bridge
    ga.box(bm, (-0.118, -0.015, 0.0), (0.004, 0.004, 0.080), M["white"])         # saddle
    _taper(bm, 0.19, 0.53, 0.027, 0.023, 0.0, 0.024, M["wood_dark"])            # neck
    _taper(bm, 0.075, 0.53, 0.028, 0.023, -0.007, -0.001, M["dark"])            # fretboard
    for n in range(1, 13):
        x = -0.118 + 0.648 * 2.0 ** (-n / 12.0)
        w = 0.023 + (0.028 - 0.023) * (0.53 - x) / (0.53 - 0.075)
        ga.box(bm, (x, -0.0085, 0.0), (0.003, 0.003, 2.0 * w), M["steel"])
    _taper(bm, 0.53, 0.66, 0.030, 0.036, -0.004, 0.016, M["wood_dark"])         # headstock
    for i in range(3):
        for s in (-1.0, 1.0):
            x = 0.56 + i * 0.032
            ga.strut(bm, (x, 0.004, s * 0.030), (x, 0.004, s * 0.052), 0.006, 0.006, M["steel"], 6)
    for i in range(6):
        z = -0.022 + i * 0.0088
        ga.strut(bm, (-0.118, -0.017, z), (0.53, -0.010, z * 0.85), 0.0014, 0.0014, M["steel"], 4)
    return [ga.finish(bm, "Guitar", mats)]


def build_fishing_rod(mats):
    """Spinning rod held by the fishermen.  Godot axes: the butt of the handle is the origin, the
    tip is at x = 3.0 and the reel hangs under the handle (-Y)."""
    bm = bmesh.new()
    ga.strut(bm, (0.0, 0.0, 0.0), (0.36, 0.0, 0.0), 0.015, 0.013, M["wood"], 8)             # cork grip
    ga.strut(bm, (0.36, 0.0, 0.0), (0.50, 0.0, 0.0), 0.011, 0.010, M["dark"], 8)             # reel seat
    ga.box(bm, (0.43, 0.0, -0.022), (0.06, 0.012, 0.03), M["dark"])                          # reel foot
    ga.strut(bm, (0.43, -0.022, -0.060), (0.43, 0.022, -0.060), 0.036, 0.036, M["steel"], 10)   # spool
    ga.strut(bm, (0.43, -0.028, -0.060), (0.43, 0.028, -0.060), 0.012, 0.012, M["dark"], 6)     # hub
    ga.strut(bm, (0.43, 0.022, -0.060), (0.43, 0.050, -0.060), 0.004, 0.004, M["steel"], 5)      # crank
    ga.strut(bm, (0.43, 0.050, -0.060), (0.43, 0.050, -0.085), 0.007, 0.007, M["dark"], 6)       # knob
    ga.strut(bm, (0.50, 0.0, 0.0), (3.0, 0.0, 0.0), 0.009, 0.0022, M["dark"], 6)             # blank
    for x in (0.75, 1.25, 1.75, 2.25, 2.7, 2.98):
        r = 0.009 - (0.009 - 0.0022) * (x - 0.5) / 2.5
        ga.strut(bm, (x, 0.0, -r - 0.012), (x, 0.0, -r * 0.5), 0.0035, 0.0035, M["steel"], 5)
    return [ga.finish(bm, "FishingRod", mats)]


def build_bucket(mats):
    """A plastic bucket with water in it (the fishermen's catch)."""
    bm = bmesh.new()
    ga.loft(bm, [ga.ngon(0.0, 0.11, 12), ga.ngon(0.28, 0.14, 12), ga.ngon(0.28, 0.128, 12), ga.ngon(0.04, 0.10, 12)], M["blue"])
    ga.quads(bm, [ga.ngon(0.20, 0.117, 12)], M["accent2"], ref=(0.0, 0.0, 0.0))
    ga.box(bm, (0.0, 0.0, 0.305), (0.30, 0.012, 0.012), M["steel"])                           # handle
    return [ga.finish(bm, "Bucket", mats)]


def build_guitar_case(mats):
    """An open guitar case on the ground with a few coins and notes: the busker's tip tray.
    Godot axes: the long side runs along X and the open lid stands at the back (-Z)."""
    bm = bmesh.new()
    L, W = 1.08, 0.42
    ga.box(bm, (0.0, 0.0, 0.035), (L, W, 0.07), M["dark"], bevel=0.012)
    ga.box(bm, (0.0, 0.0, 0.072), (L - 0.05, W - 0.05, 0.006), M["accent"])                   # velvet lining
    ga.box(bm, (0.0, 0.235, 0.215), (L, 0.035, 0.40), M["dark"], bevel=0.012, rot=rx(-12.0))   # the lid, propped open
    ga.box(bm, (0.0, 0.2154, 0.2192), (L - 0.05, 0.006, 0.35), M["accent"], rot=rx(-12.0))
    for (x, y) in ((-0.30, -0.05), (-0.22, 0.06), (-0.05, -0.08), (0.10, 0.02), (0.24, -0.06), (0.33, 0.07), (-0.38, 0.04)):
        ga.strut(bm, (x, y, 0.075), (x, y, 0.081), 0.014, 0.014, M["yellow"], 8)
    for (x, y, a) in ((-0.12, 0.05, 20.0), (0.16, -0.07, -35.0), (0.02, 0.09, 70.0)):
        ga.box(bm, (x, y, 0.077), (0.09, 0.045, 0.003), M["green"], rot=Matrix.Rotation(math.radians(a), 4, 'Z'))
    return [ga.finish(bm, "GuitarCase", mats)]


BUILDERS = {
    "street_lamp": build_street_lamp,
    "street_lamp_double": lambda m: build_street_lamp(m, True),
    "traffic_light": build_traffic_light,
    "bench": build_bench,
    "bus_stop": build_bus_stop_ad,
    "trash_can": build_trash_can,
    "hydrant": build_hydrant,
    "bollard": build_bollard,
    "parking_meter": build_parking_meter,
    "news_box": build_news_box,
    "mailbox": build_mailbox,
    "dumpster": build_dumpster,
    "traffic_cone": build_cone,
    "barrier": build_barrier,
    "stop_sign": build_stop_sign,
    "container": build_container,
    "stunt_ramp": build_stunt_ramp,
    "billboard_1": build_billboard_1,
    "billboard_2": build_billboard_2,
    "billboard_3": build_billboard_3,
    "beach_umbrella": build_umbrella,
    "sun_lounger": build_lounger,
    "lifeguard_tower": build_lifeguard_tower,
    "food_cart": build_food_cart,
    "fountain": build_fountain,
    "palm_a": lambda m: build_palm(m, 3, 11.0, 0.10, 26, "PalmA"),
    "palm_b": lambda m: build_palm(m, 8, 8.5, 0.16, 22, "PalmB"),
    "tree_a": lambda m: build_tree(m, 4, 9.0, 3.2, 6.0, 60, "TreeA"),
    "tree_b": lambda m: build_tree(m, 9, 7.0, 2.6, 4.6, 52, "TreeB"),
    "bush": build_bush,
    "planter": build_planter,
    "market_stall": build_market_stall,
    "cafe_table": build_cafe_table,
    "kiosk": build_kiosk,
    "cinema_screen": build_cinema_screen,
    "crate": build_crate,
    "barrel": build_barrel,
    "marina_sign": build_marina_sign,
    "seagull": lambda m: build_seagull(m),
    "seagull_perched": lambda m: build_seagull_perched(m),
    "balloon": lambda m: build_balloon(m),
    "guitar": build_guitar,
    "fishing_rod": build_fishing_rod,
    "bucket": build_bucket,
    "guitar_case": build_guitar_case,
}
VEGETATION = {"palm_a", "palm_b", "tree_a", "tree_b", "bush"}


def _squash(bm, start, path, sx, sz):
    """Flattens the vertices added since `start` towards the centre line `path` (x by sx, z by sz)."""
    bm.verts.ensure_lookup_table()
    for i in range(start, len(bm.verts)):
        v = bm.verts[i]
        best = min(path, key=lambda p: (v.co - p).length_squared)
        v.co.x = best.x + (v.co.x - best.x) * sx
        v.co.z = best.z + (v.co.z - best.z) * sz


def _gull_paint(bm):
    """UV.x = palette index for shaders/seagull.gdshader (UV2.x, written by the builders, is the wing weight)."""
    uvl = _uv(bm)
    for f in bm.faces:
        idx = 0.0
        for name, val in (("white", 0.0), ("gull_grey", 1.0), ("dark", 2.0), ("yellow", 3.0)):
            if f.material_index == M[name]:
                idx = val
        for loop in f.loops:
            loop[uvl].uv = (idx, 0.0)


def _gull_wing(bm, side, n=8, span=0.78, root_chord=0.25, tip_chord=0.045):
    """One spread wing: a cambered strip that rises to the wrist and droops to a black tip."""
    st = []
    for i in range(n + 1):
        t = i / float(n)
        x = 0.045 + span * t
        z = 0.015 + 0.075 * math.sin(min(t / 0.45, 1.0) * PI * 0.5) - 0.16 * max(t - 0.45, 0.0) ** 1.4
        chord = root_chord + (tip_chord - root_chord) * (t ** 1.25)
        le = 0.115 - 0.23 * (t ** 1.7)
        st.append((x, le, le - chord, z, t))
    for i in range(n):
        x0, le0, te0, z0, t0 = st[i]
        x1, le1, te1, z1, t1 = st[i + 1]
        mat = M["dark"] if i >= n - 1 else M["gull_grey"]
        c0, c1 = 0.014 * (1.0 - t0), 0.014 * (1.0 - t1)
        m0, m1 = (le0 + te0) * 0.5, (le1 + te1) * 0.5
        for (a0, b0, a1, b1, ca, cb) in ((le0, m0, le1, m1, 0.0, 0.0), (m0, te0, m1, te1, c0, c1)):
            pts = [(side * x0, a0, z0 + ca), (side * x0, b0, z0 + cb), (side * x1, b1, z1 + cb), (side * x1, a1, z1 + ca)]
            face(bm, pts, mat, uv2s=[(t0, 0.0), (t0, 0.0), (t1, 0.0), (t1, 0.0)])


def build_seagull(mats):
    """Flying gull, wings spread, facing +Y (Godot -Z); origin at the body centre."""
    bm = bmesh.new()
    body = [(-0.30, 0.004, 0.014), (-0.22, 0.002, 0.038), (-0.12, -0.004, 0.064), (0.0, -0.008, 0.078),
            (0.10, -0.004, 0.074), (0.19, 0.012, 0.054), (0.245, 0.028, 0.047), (0.295, 0.038, 0.050),
            (0.34, 0.038, 0.036)]
    path = [Vector((0.0, y, z)) for y, z, r in body]
    start = len(bm.verts)
    tube(bm, path, [r for y, z, r in body], 10, M["white"])
    _squash(bm, start, path, 1.08, 0.86)
    tube(bm, [(0, 0.335, 0.034), (0, 0.385, 0.026), (0, 0.425, 0.008)], [0.020, 0.013, 0.003], 6, M["yellow"])
    for s in (-1.0, 1.0):
        uv_box(bm, (s * 0.046, 0.305, 0.052), (0.012, 0.016, 0.016), M["dark"])
        _gull_wing(bm, s)
    face(bm, [(-0.035, -0.22, 0.0), (0.035, -0.22, 0.0), (0.095, -0.47, -0.006), (-0.095, -0.47, -0.006)], M["white"],
         uv2s=[(0.0, 0.0)] * 4)
    _gull_paint(bm)
    return [ga.finish(bm, "Seagull", mats)]


def build_seagull_perched(mats):
    """Standing gull with folded wings, facing +Y (Godot -Z); origin between the feet."""
    bm = bmesh.new()
    body = [(-0.25, 0.105, 0.012), (-0.17, 0.145, 0.042), (-0.06, 0.205, 0.076), (0.03, 0.275, 0.082),
            (0.09, 0.345, 0.062), (0.125, 0.395, 0.048), (0.155, 0.428, 0.050), (0.178, 0.442, 0.036)]
    path = [Vector((0.0, y, z)) for y, z, r in body]
    tube(bm, path, [r for y, z, r in body], 10, M["white"])
    tube(bm, [(0, 0.172, 0.438), (0, 0.222, 0.428), (0, 0.262, 0.412)], [0.019, 0.012, 0.003], 6, M["yellow"])
    for s in (-1.0, 1.0):
        wing = [Vector((s * 0.058, 0.07, 0.335)), Vector((s * 0.070, -0.04, 0.275)), Vector((s * 0.050, -0.16, 0.195)),
                Vector((s * 0.022, -0.27, 0.135))]
        start = len(bm.verts)
        tube(bm, wing, [0.052, 0.058, 0.040, 0.022], 8, M["gull_grey"])
        _squash(bm, start, wing, 0.42, 1.0)
        tube(bm, [(s * 0.022, -0.27, 0.135), (s * 0.006, -0.345, 0.095)], [0.012, 0.004], 6, M["dark"])
        uv_box(bm, (s * 0.046, 0.166, 0.436), (0.008, 0.014, 0.014), M["dark"])
        tube(bm, [(s * 0.032, 0.0, 0.19), (s * 0.032, 0.012, 0.0)], [0.008, 0.006], 5, M["yellow"])
        face(bm, [(s * 0.032 - 0.028, 0.012, 0.003), (s * 0.032 + 0.028, 0.012, 0.003),
                  (s * 0.032 + 0.012, 0.075, 0.003), (s * 0.032 - 0.012, 0.075, 0.003)], M["yellow"])
    face(bm, [(-0.03, -0.20, 0.125), (0.03, -0.20, 0.125), (0.055, -0.36, 0.075), (-0.055, -0.36, 0.075)], M["white"],
         uv2s=[(0.0, 0.0)] * 4)
    _gull_paint(bm)
    return [ga.finish(bm, "SeagullPerched", mats)]


def _paint_by(bm, table, default=5.0):
    """UV.x = palette index for a shader (UV.y is left as it is)."""
    uvl = _uv(bm)
    for f in bm.faces:
        idx = default
        for name, val in table.items():
            if f.material_index == M[name]:
                idx = val
        for loop in f.loops:
            loop[uvl].uv = (idx, 0.5)


BALLOON_PROFILE = [(0.0, 1.25), (1.2, 2.3), (2.6, 3.5), (4.2, 4.7), (6.0, 5.7), (8.0, 6.5), (10.0, 6.9),
                   (12.0, 7.0), (14.0, 6.6), (15.8, 5.7), (17.3, 4.3), (18.4, 2.7), (19.0, 1.3), (19.25, 0.25)]
BALLOON_PARTS = {"glow": 3.0, "wood": 4.0, "dark": 5.0, "steel": 6.0}


def build_balloon(mats):
    """Hot-air balloon, 14 m across; origin at the centre of the envelope mouth.
    shaders/balloon.gdshader reads UV.x: 0/1/2 envelope gores, 3 flame, 4 wicker, 5 dark, 6 steel;
    UV.y on the envelope is the height (0 mouth .. 1 crown)."""
    bm = bmesh.new()
    # basket, rim, burner frame, burner and flame
    ga.box(bm, (0, 0, -4.0), (1.6, 1.6, 1.2), M["wood"], bevel=0.05)
    ga.box(bm, (0, 0, -3.38), (1.74, 1.74, 0.12), M["dark"], bevel=0.03)
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            tube(bm, [(sx * 0.76, sy * 0.76, -3.35), (sx * 0.46, sy * 0.46, -0.95)], [0.035, 0.03], 5, M["steel"])
            for k in range(2):
                a = (k * 2 - 1) * 0.62
                ang = math.atan2(sy, sx) + a
                tube(bm, [(1.22 * math.cos(ang), 1.22 * math.sin(ang), 0.0), (sx * 0.78, sy * 0.78, -3.3)],
                     [0.018, 0.018], 4, M["dark"])
    ga.box(bm, (0, 0, -0.95), (1.0, 1.0, 0.08), M["steel"])
    ga.loft(bm, [ga.ngon(-1.15, 0.26, 8), ga.ngon(-0.62, 0.22, 8)], M["steel"])
    ga.loft(bm, [ga.ngon(-0.62, 0.19, 8), ga.ngon(0.25, 0.27, 8), ga.ngon(1.5, 0.03, 8)], M["glow"])
    _paint_by(bm, BALLOON_PARTS)
    # skirt below the mouth
    uvl = _uv(bm)
    ns = 32
    lo = [bm.verts.new((0.98 * math.cos(2.0 * PI * i / ns), 0.98 * math.sin(2.0 * PI * i / ns), -0.85)) for i in range(ns)]
    hi = [bm.verts.new((1.27 * math.cos(2.0 * PI * i / ns), 1.27 * math.sin(2.0 * PI * i / ns), 0.02)) for i in range(ns)]
    for i in range(ns):
        i1 = (i + 1) % ns
        f = bm.faces.new((lo[i], lo[i1], hi[i1], hi[i]))
        f.material_index = M["dark"]
        f.smooth = True
        for loop in f.loops:
            loop[uvl].uv = (5.0, 0.0)
    # envelope: 16 bulging gores in a four-colour cycle
    gores, sub = 16, 2
    pattern = (0, 1, 2, 1)
    names = ("white", "accent", "accent2")
    top = BALLOON_PROFILE[-1][0]
    grid = []
    for (z, r) in BALLOON_PROFILE:
        row = []
        for i in range(ns):
            frac = (i % sub) / float(sub)
            th = 2.0 * PI * i / ns
            rr = r * (1.0 + 0.035 * math.sin(PI * frac))
            row.append(bm.verts.new((rr * math.cos(th), rr * math.sin(th), z)))
        grid.append(row)
    for j in range(len(BALLOON_PROFILE) - 1):
        z0 = BALLOON_PROFILE[j][0] / top
        z1 = BALLOON_PROFILE[j + 1][0] / top
        for i in range(ns):
            i1 = (i + 1) % ns
            pal = pattern[(i // sub) % len(pattern)]
            f = bm.faces.new((grid[j][i], grid[j][i1], grid[j + 1][i1], grid[j + 1][i]))
            f.material_index = M[names[pal]]
            f.smooth = True
            for loop, uv in zip(f.loops, ((pal, z0), (pal, z0), (pal, z1), (pal, z1))):
                loop[uvl].uv = uv
    f = bm.faces.new(grid[-1])
    f.material_index = M["white"]
    for loop in f.loops:
        loop[uvl].uv = (0.0, 1.0)
    return [ga.finish(bm, "Balloon", mats)]


def render_preview(path, lo, hi):
    cam = ga.setup_preview(lo.z, max(40.0, (hi - lo).length * 4.0))
    s = bpy.context.scene
    s.cycles.samples = 28
    s.render.resolution_x = 640
    s.render.resolution_y = 480
    c = (lo + hi) * 0.5
    ln = (hi - lo).length
    pos = c + Vector((0.72, -1.0, 0.42)).normalized() * (ln * 1.15 + 1.2)
    cam.data.lens = 50
    cam.data.clip_start = 0.05
    cam.location = pos
    cam.rotation_euler = (c - pos).to_track_quat('-Z', 'Y').to_euler()
    s.render.filepath = path
    bpy.ops.render.render(write_still=True)
    for o in list(bpy.context.scene.objects):
        if o.type != 'MESH' or o.name == "ground":
            bpy.data.objects.remove(o)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    render = "--no-render" not in argv
    ids = [a for a in argv if not a.startswith("--")] or list(BUILDERS.keys())
    out_prev = os.path.join(ROOT, ".vibe", "out", "props")
    os.makedirs(out_prev, exist_ok=True)
    for wid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        mats = make_mats()
        objs = BUILDERS[wid](mats)
        tris = 0
        lo = Vector((1e9, 1e9, 1e9))
        hi = Vector((-1e9, -1e9, -1e9))
        for o in objs:
            o.data.calc_loop_triangles()
            tris += len(o.data.loop_triangles)
            for v in o.data.vertices:
                for k in range(3):
                    lo[k] = min(lo[k], v.co[k] + o.location[k])
                    hi[k] = max(hi[k], v.co[k] + o.location[k])
        if render:
            render_preview(os.path.join(out_prev, wid + ".png"), lo, hi)
        for o in bpy.context.scene.objects:
            o.select_set(o in objs)
        out_dir = os.path.join(ROOT, "assets", "models", "vegetation" if wid in VEGETATION else "props")
        os.makedirs(out_dir, exist_ok=True)
        path = os.path.join(out_dir, wid + ".glb")
        bpy.ops.export_scene.gltf(filepath=path, export_format='GLB', use_selection=True, export_yup=True,
                                  export_apply=False, export_materials='EXPORT', export_normals=True,
                                  export_texcoords=True, export_cameras=False, export_lights=False,
                                  export_animations=False)
        print("PROP %-20s tris=%5d size=%6.0f kB box=(%.2f, %.2f, %.2f)" % (
            wid, tris, os.path.getsize(path) / 1024.0, hi.x - lo.x, hi.y - lo.y, hi.z - lo.z))


if __name__ == "__main__":
    main()
