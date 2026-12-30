"""Landmarks for NEON TIDE (Blender 4.3, headless).

    blender -b --python tools/blender/gen_landmarks.py -- [ids...] [--no-render]

Writes assets/models/landmarks/<id>.glb and preview renders to .vibe/out/landmarks/.
Convention: X east, Y north (Godot -Z), Z up; the origin is on the ground (sea level z = 0 for
things that stand in the water) unless stated.  Material names are the contract with
scripts/core/prop_mats.gd: "glow", "neon", "light_*", "glass", "tint", "ad", "text_<id>".
Child objects that Godot animates:
  ferris_wheel  "Wheel" (origin at the hub, turns about Blender Y = Godot Z) with "Gondola_00".."15"
                (origin at their pivot on the rim; they stay upright)
  hill_letters  "Letter_00".. (origin at the bottom centre of each letter, facing Blender -Y)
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
import gen_airport as ga  # noqa: E402
import gen_props as gp  # noqa: E402

ROOT = gp.ROOT
PI = math.pi
M = {}

# name, base colour, metallic, roughness, emission, strength, alpha
EXTRA_DEFS = [
    ("light_red", (0.8, 0.05, 0.05), 0.0, 0.3, (1.0, 0.06, 0.05), 6.0, 1.0),
    ("light_white", (1.0, 1.0, 1.0), 0.0, 0.3, (1.0, 0.95, 0.85), 6.0, 1.0),
    ("light_green", (0.05, 0.7, 0.2), 0.0, 0.3, (0.06, 1.0, 0.25), 6.0, 1.0),
    ("window", (0.03, 0.07, 0.10), 0.4, 0.08, None, 0.0, 1.0),
    ("wall", (0.90, 0.89, 0.86), 0.05, 0.5, None, 0.0, 1.0),
    ("wood_dark", (0.30, 0.19, 0.10), 0.0, 0.7, None, 0.0, 1.0),
    ("sail", (0.95, 0.94, 0.90), 0.0, 0.8, None, 0.0, 1.0),
    ("hull_navy", (0.05, 0.09, 0.20), 0.2, 0.35, None, 0.0, 1.0),
    ("hull_red", (0.45, 0.07, 0.05), 0.2, 0.5, None, 0.0, 1.0),
    ("sign_white", (0.93, 0.93, 0.90), 0.0, 0.6, (1.0, 0.96, 0.88), 0.9, 1.0),
    ("window_lit", (1.0, 0.86, 0.66), 0.0, 0.3, (1.0, 0.82, 0.58), 2.0, 1.0),
    ("car_window", (0.05, 0.09, 0.13), 0.30, 0.08, (1.0, 0.84, 0.60), 1.2, 1.0),
    ("wheel_neon", (0.05, 0.05, 0.06), 0.0, 0.4, (1.0, 0.30, 0.60), 3.0, 1.0),
]
_cache = {}


def make_mats():
    """The prop material set plus the extras this generator needs."""
    global M
    mats = gp.make_mats()
    M = dict(gp.M)
    for name, col, metal, rough, emit, estr, alpha in EXTRA_DEFS:
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (col[0], col[1], col[2], 1.0)
        b.inputs["Metallic"].default_value = metal
        b.inputs["Roughness"].default_value = rough
        if emit is not None:
            b.inputs["Emission Color"].default_value = (emit[0], emit[1], emit[2], 1.0)
            b.inputs["Emission Strength"].default_value = estr
        mats.append(m)
        M[name] = len(mats) - 1
    _cache.clear()
    return mats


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
    mats.append(m)
    M[key] = len(mats) - 1
    return M[key]


# ------------------------------------------------------------------ small helpers

def ring_xy(z, pts):
    return [(p[0], p[1], z) for p in pts]


def circle(cx, cy, r, n, z, phase=0.0):
    return [(cx + r * math.cos(2.0 * PI * k / n + phase), cy + r * math.sin(2.0 * PI * k / n + phase), z)
            for k in range(n)]


def stadium(cx, cy, half_len, r, n=8):
    """Outline of a shape with two half-circle ends, as (x, y) points, counter-clockwise."""
    pts = []
    for k in range(n + 1):
        a = -PI * 0.5 + PI * k / n
        pts.append((cx + half_len + r * math.cos(a), cy + r * math.sin(a)))
    for k in range(n + 1):
        a = PI * 0.5 + PI * k / n
        pts.append((cx - half_len + r * math.cos(a), cy + r * math.sin(a)))
    return pts


def rail(bm, a, b, z, mat, h=1.1, step=2.0, r=0.045):
    """Railing from a to b (2D points) at deck height z."""
    a2, b2 = Vector((a[0], a[1], 0.0)), Vector((b[0], b[1], 0.0))
    ln = (b2 - a2).length
    n = max(1, int(round(ln / step)))
    for i in range(n + 1):
        p = a2.lerp(b2, i / float(n))
        ga.strut(bm, (p.x, p.y, z), (p.x, p.y, z + h), r, r, mat, 5, caps=False)
    for hh in (h, h * 0.52):
        ga.strut(bm, (a[0], a[1], z + hh), (b[0], b[1], z + hh), r * 0.9, r * 0.9, mat, 5)


def lamp_post(bm, x, y, z, h, dx, dy, reach=1.1, mat="pole"):
    """A promenade lamp: pole, a short arm towards (dx, dy) and a glowing globe."""
    ga.strut(bm, (x, y, z), (x, y, z + 0.35), 0.11, 0.09, M[mat], 8)
    ga.strut(bm, (x, y, z + 0.35), (x, y, z + h), 0.06, 0.045, M[mat], 6, caps=False)
    ga.strut(bm, (x, y, z + h - 0.05), (x + dx * reach, y + dy * reach, z + h + 0.12), 0.035, 0.03, M[mat], 5)
    ga.ball(bm, (x + dx * reach, y + dy * reach, z + h - 0.02), 0.20, M["glow"], 8)
    ga.strut(bm, (x + dx * reach, y + dy * reach, z + h + 0.10), (x + dx * reach, y + dy * reach, z + h + 0.26),
             0.16, 0.03, M[mat], 8)


def bench(bm, x, y, z, yaw):
    """A simple bench; yaw 0 faces -Y."""
    c, s = math.cos(yaw), math.sin(yaw)

    def P(lx, ly, lz):
        return (x + lx * c - ly * s, y + lx * s + ly * c, z + lz)
    rot = Matrix.Rotation(yaw, 4, 'Z')
    ga.box(bm, P(0, 0, 0.45), (1.7, 0.45, 0.06), M["wood"], rot=rot)
    ga.box(bm, P(0, 0.22, 0.80), (1.7, 0.06, 0.40), M["wood"], rot=rot)
    for sx in (-0.75, 0.75):
        ga.box(bm, P(sx, 0.0, 0.22), (0.06, 0.45, 0.44), M["dark"], rot=rot)
        ga.box(bm, P(sx, 0.22, 0.72), (0.06, 0.06, 0.60), M["dark"], rot=rot)


def gable_roof(bm, cx, cy, w, d, z0, h, mat, over=0.4):
    """Gable roof over a w (x) by d (y) box; the ridge runs along X."""
    hw, hd = w * 0.5 + over, d * 0.5 + over
    r0 = [(cx - hw, cy - hd, z0), (cx - hw, cy + hd, z0), (cx - hw, cy, z0 + h)]
    r1 = [(cx + hw, cy - hd, z0), (cx + hw, cy + hd, z0), (cx + hw, cy, z0 + h)]
    ga.loft(bm, [r0, r1], mat, smooth=False)


def text_quad(bm, mat, center, right, up, w, h):
    """A lettering quad; right and up are unit vectors, the face looks along right x up."""
    c, r, u = Vector(center), Vector(right), Vector(up)
    pts = [c - r * w * 0.5 - u * h * 0.5, c + r * w * 0.5 - u * h * 0.5,
           c + r * w * 0.5 + u * h * 0.5, c - r * w * 0.5 + u * h * 0.5]
    gp.face(bm, [tuple(p) for p in pts], mat, uvs=[(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)])


def led_tube(bm, a, b, r, uv_a, uv_b, mat, segs=5):
    """Thin tube from a to b whose UVs run from uv_a to uv_b (the wheel light shader reads them)."""
    a, b = Vector(a), Vector(b)
    d = (b - a).normalized()
    ref = Vector((0.0, 1.0, 0.0)) if abs(d.y) < 0.9 else Vector((1.0, 0.0, 0.0))
    u = d.cross(ref).normalized()
    v = d.cross(u)
    ring_a, ring_b = [], []
    for i in range(segs):
        ang = 2.0 * PI * i / segs
        off = (u * math.cos(ang) + v * math.sin(ang)) * r
        ring_a.append(tuple(a + off))
        ring_b.append(tuple(b + off))
    for i in range(segs):
        j = (i + 1) % segs
        gp.face(bm, [ring_a[i], ring_a[j], ring_b[j], ring_b[i]], mat, uvs=[uv_a, uv_a, uv_b, uv_b], smooth=True)


# ------------------------------------------------------------------ pier and Ferris wheel

DECK_Z = 3.0
PIER_W = 14.0
PIER_LEN = 150.0
END_LEN = 46.0
END_W = 38.0
HUB_H = 28.0          # Ferris wheel hub above the deck
WHEEL_R = 22.0


def build_pier(mats):
    bm = bmesh.new()
    W, D, L = PIER_W, DECK_Z, PIER_LEN
    rnd = random.Random(21)
    # ramp from the sand
    ramp_len, z0 = 38.0, 1.99
    ang = math.atan2(D - z0, ramp_len)
    rl = math.hypot(ramp_len, D - z0)
    ga.box(bm, (-ramp_len * 0.5, 0.0, (D + z0) * 0.5 - 0.10), (rl, W, 0.20), M["wood"], rot=Matrix.Rotation(-ang, 4, 'Y'))
    for sx in range(9):
        x = -ramp_len + (sx + 0.5) * ramp_len / 9.0
        ga.box(bm, (x, 0.0, z0 + (D - z0) * (x + ramp_len) / ramp_len + 0.005), (ramp_len / 9.0 - 0.05, W, 0.03),
               M["wood_dark"] if sx % 2 else M["wood"], rot=Matrix.Rotation(-ang, 4, 'Y'))
    for sy in (-1.0, 1.0):
        ga.strut(bm, (-ramp_len, sy * W * 0.5, z0 + 1.1), (0.0, sy * W * 0.5, D + 1.1), 0.05, 0.05, M["white"], 5)
        for k in range(8):
            x = -ramp_len + k * ramp_len / 7.0
            zz = z0 + (D - z0) * (x + ramp_len) / ramp_len
            ga.strut(bm, (x, sy * W * 0.5, zz), (x, sy * W * 0.5, zz + 1.1), 0.045, 0.045, M["white"], 5)
    for k in range(1, 7):
        x = -ramp_len + k * ramp_len / 7.0
        zz = z0 + (D - z0) * (x + ramp_len) / ramp_len
        for sy in (-1.0, 1.0):
            ga.strut(bm, (x, sy * W * 0.42, zz - 0.15), (x, sy * W * 0.42, zz - 3.2), 0.2, 0.18, M["wood_dark"], 6)
        ga.box(bm, (x, 0.0, zz - 0.28), (0.26, W + 0.4, 0.26), M["wood_dark"])
    # main deck planks
    n = int(L / 0.75)
    for i in range(n):
        x = (i + 0.5) * L / n
        ga.box(bm, (x, 0.0, D - 0.06), (L / n - 0.03, W, 0.12), M["wood_dark"] if i % 4 == 0 else M["wood"])
    for y in (-W * 0.42, 0.0, W * 0.42):
        ga.box(bm, (L * 0.5, y, D - 0.30), (L, 0.30, 0.36), M["wood_dark"])
    # end platform
    n2 = int(END_LEN / 0.75)
    for i in range(n2):
        x = L + (i + 0.5) * END_LEN / n2
        ga.box(bm, (x, 0.0, D - 0.06), (END_LEN / n2 - 0.03, END_W, 0.12), M["wood_dark"] if i % 4 == 0 else M["wood"])
    for y in (-END_W * 0.45, -END_W * 0.15, END_W * 0.15, END_W * 0.45):
        ga.box(bm, (L + END_LEN * 0.5, y, D - 0.30), (END_LEN, 0.30, 0.36), M["wood_dark"])
    # piles and cross beams
    x = 3.0
    while x < L:
        for y in (-W * 0.42, W * 0.42):
            ga.strut(bm, (x, y, -9.0), (x, y, D - 0.12), 0.34, 0.30, M["wood_dark"], 8)
        ga.box(bm, (x, 0.0, D - 0.62), (0.36, W + 0.7, 0.36), M["wood_dark"])
        x += 9.0
    x = L + 2.0
    while x < L + END_LEN + 0.1:
        for y in (-END_W * 0.45, -END_W * 0.15, END_W * 0.15, END_W * 0.45):
            ga.strut(bm, (x, y, -9.0), (x, y, D - 0.12), 0.36, 0.32, M["wood_dark"], 8)
        ga.box(bm, (x, 0.0, D - 0.62), (0.36, END_W + 0.7, 0.36), M["wood_dark"])
        x += 8.8
    # railings
    hw, ew = W * 0.5, END_W * 0.5
    for sy in (-1.0, 1.0):
        rail(bm, (0.0, sy * hw), (L, sy * hw), D, M["white"])
        rail(bm, (L, sy * hw), (L, sy * ew), D, M["white"])
        rail(bm, (L, sy * ew), (L + END_LEN, sy * ew), D, M["white"])
    rail(bm, (L + END_LEN, -ew), (L + END_LEN, ew), D, M["white"])
    # promenade lamps
    k = 0
    x = 10.0
    while x < L - 4.0:
        sy = 1.0 if k % 2 == 0 else -1.0
        lamp_post(bm, x, sy * (hw - 0.45), D, 4.4, 0.0, -sy)
        x += 17.0
        k += 1
    for (lx, ly, dx, dy) in ((L + 3.0, ew - 0.5, 0.0, -1.0), (L + 3.0, -ew + 0.5, 0.0, 1.0),
                             (L + END_LEN - 1.0, ew - 0.5, 0.0, -1.0), (L + END_LEN - 1.0, -ew + 0.5, 0.0, 1.0),
                             (L + END_LEN * 0.5, ew - 0.5, 0.0, -1.0), (L + END_LEN * 0.5, -ew + 0.5, 0.0, 1.0)):
        lamp_post(bm, lx, ly, D, 4.4, dx, dy)
    # entrance arch with the neon name
    ax = 0.8
    for sy in (-1.0, 1.0):
        ga.box(bm, (ax, sy * (hw + 0.55), D + 4.4), (1.1, 1.1, 8.8), M["white"], bevel=0.06)
        ga.box(bm, (ax, sy * (hw + 0.55), D + 9.0), (1.4, 1.4, 0.5), M["accent2"], bevel=0.06)
        ga.ball(bm, (ax, sy * (hw + 0.55), D + 9.6), 0.42, M["glow"], 10)
        for k in range(5):
            ga.box(bm, (ax - 0.56, sy * (hw + 0.55), D + 1.2 + k * 1.6), (0.04, 0.5, 0.9), M["neon"])
    ga.box(bm, (ax, 0.0, D + 7.9), (0.9, W + 2.2, 1.9), M["dark"], bevel=0.05)
    ga.box(bm, (ax, 0.0, D + 8.95), (1.1, W + 2.6, 0.2), M["accent2"])
    ga.box(bm, (ax, 0.0, D + 6.85), (1.1, W + 2.6, 0.2), M["accent2"])
    tm = text_mat(mats, "pier")
    text_quad(bm, tm, (ax - 0.47, 0.0, D + 7.9), (0.0, -1.0, 0.0), (0.0, 0.0, 1.0), 13.0, 13.0 * 192.0 / 1024.0)
    text_quad(bm, tm, (ax + 0.47, 0.0, D + 7.9), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), 13.0, 13.0 * 192.0 / 1024.0)
    # benches along the deck, facing the sea side and the land side
    for k in range(8):
        x = 14.0 + k * 16.5
        sy = 1.0 if k % 2 == 0 else -1.0
        bench(bm, x, sy * (hw - 1.25), D, 0.0 if sy > 0 else PI)
    # kiosks on the end platform
    for (kx, ky, col) in ((L + 5.0, ew - 5.0, "accent"), (L + 5.0, -ew + 5.0, "accent2"), (L + END_LEN - 5.0, 0.0, "yellow")):
        ga.box(bm, (kx, ky, D + 1.45), (4.2, 3.2, 2.9), M["wall"], bevel=0.05)
        ga.box(bm, (kx, ky, D + 3.05), (4.9, 3.9, 0.25), M[col], bevel=0.05)
        ga.box(bm, (kx, ky - 1.62, D + 1.75), (3.2, 0.05, 1.1), M["window"])
        ga.box(bm, (kx, ky - 1.66, D + 1.15), (3.6, 0.30, 0.08), M["steel"])
        for sxx in (-1.2, 0.0, 1.2):
            ga.box(bm, (kx + sxx, ky - 1.95, D + 2.72), (1.15, 0.5, 0.05), M[col])
        ga.box(bm, (kx, ky - 1.64, D + 2.85), (4.4, 0.06, 0.14), M["neon"])
    # ticket booth and fence for the wheel
    wx = L + END_LEN * 0.5
    ga.box(bm, (wx - 12.5, 0.0, D + 1.3), (2.4, 3.0, 2.6), M["accent"], bevel=0.06)
    ga.box(bm, (wx - 12.5, 0.0, D + 2.75), (3.0, 3.6, 0.3), M["white"], bevel=0.05)
    ga.box(bm, (wx - 13.72, 0.0, D + 1.6), (0.05, 2.0, 0.9), M["window"])
    for sy in (-1.0, 1.0):
        rail(bm, (wx - 11.0, sy * 6.5), (wx + 11.0, sy * 6.5), D, M["yellow"], h=1.0, step=2.2)
    # the wheel's supports stand on the deck
    for sy in (-1.0, 1.0):
        for sx in (-1.0, 1.0):
            ga.box(bm, (wx + sx * 9.5, sy * 3.6, D + 0.3), (1.8, 1.4, 0.6), M["concrete"])
    # string lights between the lamp posts along the deck edges
    for sy in (-1.0, 1.0):
        x = 0.0
        while x < L - 1.0:
            x2 = min(x + 17.0, L)
            n = 8
            for k in range(n):
                t0, t1 = k / float(n), (k + 1) / float(n)
                z_a = D + 4.1 - 0.7 * math.sin(PI * t0)
                z_b = D + 4.1 - 0.7 * math.sin(PI * t1)
                ga.strut(bm, (x + (x2 - x) * t0, sy * (hw - 0.45), z_a), (x + (x2 - x) * t1, sy * (hw - 0.45), z_b),
                         0.012, 0.012, M["dark"], 3, caps=False)
                if k % 2 == 0:
                    ga.ball(bm, (x + (x2 - x) * (t0 + t1) * 0.5, sy * (hw - 0.45), (z_a + z_b) * 0.5 - 0.09), 0.075,
                            M["glow"] if rnd.random() < 0.7 else M["neon"], 6)
            x = x2
    # boarding platform for the wheel: 2.75 m above the deck, stairs down both sides
    px0, px1, py1, ptop = wx - 2.2, wx + 2.2, 1.9, D + 2.75
    n = 8
    for i in range(n):
        x = px0 + (i + 0.5) * (px1 - px0) / n
        ga.box(bm, (x, 0.0, ptop - 0.05), ((px1 - px0) / n - 0.02, py1 * 2.0, 0.10), M["wood_dark"] if i % 2 else M["wood"])
    for y in (-py1 + 0.1, 0.0, py1 - 0.1):
        ga.box(bm, (wx, y, ptop - 0.21), (px1 - px0, 0.14, 0.22), M["wood_dark"])
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ga.box(bm, (wx + sx * 2.05, sy * (py1 - 0.12), D + 1.24), (0.14, 0.14, 2.48), M["white"])
            ga.strut(bm, (wx + sx * 2.05, sy * (py1 - 0.12), ptop), (wx + sx * 2.05, sy * (py1 - 0.12), ptop + 2.2), 0.035, 0.03, M["white"], 6)
            ga.ball(bm, (wx + sx * 2.05, sy * (py1 - 0.12), ptop + 2.3), 0.13, M["glow"], 8)
    rise, run = 2.75 / 12.0, 0.30
    for sy in (-1.0, 1.0):
        for i in range(11):
            h = 2.75 - (i + 1) * rise
            ga.box(bm, (wx, sy * (py1 + (i + 0.5) * run), D + h * 0.5), (1.7, run, h), M["wood"] if i % 2 == 0 else M["wood_dark"])
        for sx in (-0.88, 0.88):
            ga.strut(bm, (wx + sx, sy * py1, ptop + 0.95), (wx + sx, sy * (py1 + 3.6), D + 0.95), 0.04, 0.04, M["white"], 5)
            for k in range(5):
                t = k / 4.0
                yy, zz = sy * (py1 + 3.6 * t), ptop - 2.75 * t
                ga.strut(bm, (wx + sx, yy, zz - 0.05), (wx + sx, yy, zz + 0.95), 0.03, 0.03, M["white"], 5)
        for sx in (-1.0, 1.0):
            rail(bm, (wx + sx * 0.88, sy * py1), (wx + sx * 2.2, sy * py1), ptop, M["yellow"], h=1.0, step=1.32)
        # arch over the foot of the stairs
        ay = sy * (py1 + 3.78)
        for sx in (-1.0, 1.0):
            ga.box(bm, (wx + sx * 1.08, ay, D + 1.4), (0.18, 0.18, 2.8), M["accent2"], bevel=0.02)
        ga.box(bm, (wx, ay, D + 2.92), (2.6, 0.24, 0.36), M["dark"], bevel=0.03)
        ga.box(bm, (wx, ay - sy * 0.13, D + 2.92), (2.2, 0.03, 0.16), M["neon"])
    return [ga.finish(bm, "Pier", mats)], 0.0


def build_ferris(mats):
    R, N = WHEEL_R, 16
    bm = bmesh.new()
    for sy in (-1.0, 1.0):
        for sx in (-1.0, 1.0):
            ga.strut(bm, (sx * 9.5, sy * 3.6, -HUB_H + 0.6), (0.0, sy * 2.55, 0.0), 0.52, 0.34, M["white"], 10)
        ga.strut(bm, (-5.2, sy * 3.07, -HUB_H * 0.45), (5.2, sy * 3.07, -HUB_H * 0.45), 0.2, 0.2, M["white"], 8)
        ga.box(bm, (0.0, sy * 2.75, 0.0), (1.5, 0.9, 1.5), M["accent"], bevel=0.08)
    ga.strut(bm, (0.0, -3.2, 0.0), (0.0, 3.2, 0.0), 0.5, 0.5, M["steel"], 12)
    support = ga.finish(bm, "Support", mats)
    bm = bmesh.new()
    for sy in (-1.5, 1.5):
        for k in range(48):
            a0, a1 = 2.0 * PI * k / 48.0, 2.0 * PI * (k + 1) / 48.0
            ga.strut(bm, (R * math.cos(a0), sy, R * math.sin(a0)), (R * math.cos(a1), sy, R * math.sin(a1)),
                     0.17, 0.17, M["white"], 6, caps=False)
            r2 = R - 0.95
            led_tube(bm, (r2 * math.cos(a0), sy * 1.08, r2 * math.sin(a0)), (r2 * math.cos(a1), sy * 1.08, r2 * math.sin(a1)),
                     0.10, (k / 48.0, r2 / R), ((k + 1) / 48.0, r2 / R), M["wheel_neon"])
            r3 = R * 0.55
            ga.strut(bm, (r3 * math.cos(a0), sy, r3 * math.sin(a0)), (r3 * math.cos(a1), sy, r3 * math.sin(a1)),
                     0.07, 0.07, M["steel"], 5, caps=False)
            led_tube(bm, (r3 * math.cos(a0), sy * 1.08, r3 * math.sin(a0)), (r3 * math.cos(a1), sy * 1.08, r3 * math.sin(a1)),
                     0.08, (k / 48.0, 0.55), ((k + 1) / 48.0, 0.55), M["wheel_neon"])
        for k in range(N):
            a = 2.0 * PI * k / N
            ga.strut(bm, (1.0 * math.cos(a), sy, 1.0 * math.sin(a)), (R * math.cos(a), sy, R * math.sin(a)),
                     0.09, 0.07, M["steel"], 6, caps=False)
            led_tube(bm, (2.2 * math.cos(a), sy * 1.07, 2.2 * math.sin(a)), ((R - 1.3) * math.cos(a), sy * 1.07, (R - 1.3) * math.sin(a)),
                     0.09, (k / float(N), 2.2 / R), (k / float(N), (R - 1.3) / R), M["wheel_neon"])
    for k in range(N):
        a = 2.0 * PI * k / N
        x, z = R * math.cos(a), R * math.sin(a)
        ga.strut(bm, (x, -1.5, z), (x, 1.5, z), 0.07, 0.07, M["steel"], 6)
        for sy in (-1.66, 1.66):
            ga.ball(bm, (x, sy, z), 0.17, M["window_lit"], 8)
        a2 = 2.0 * PI * (k + 1) / N
        x2, z2 = R * math.cos(a2), R * math.sin(a2)
        ga.strut(bm, (x, -1.5, z), (x2, 1.5, z2), 0.04, 0.04, M["steel"], 4, caps=False)
        ga.strut(bm, (x, 1.5, z), (x2, -1.5, z2), 0.04, 0.04, M["steel"], 4, caps=False)
    ga.strut(bm, (0.0, -1.9, 0.0), (0.0, 1.9, 0.0), 1.15, 1.15, M["accent"], 16)
    for sy in (-1.95, 1.95):
        ga.strut(bm, (0.0, sy - 0.03, 0.0), (0.0, sy + 0.03, 0.0), 0.7, 0.7, M["neon"], 16)
    wheel = ga.finish(bm, "Wheel", mats)
    cols = ["red", "yellow", "accent2", "orange", "blue", "green", "accent", "white"]
    gond = []
    for k in range(N):
        a = 2.0 * PI * k / N
        ob = build_gondola(k, cols[k % len(cols)], mats, (R * math.cos(a), 0.0, R * math.sin(a)))
        ob.parent = wheel
        gond.append(ob)
    return [support, wheel] + gond, -HUB_H


def build_gondola(k, col, mats, loc):
    """One cabin, built around its pivot on the rim.  Benches run along the two X walls and the
    doors are on the two Y sides; the floor is 2.90 m below the pivot."""
    g = bmesh.new()
    F, T = -2.90, -1.30                      # cabin floor, underside of the roof trim
    Y = 1.26                                # half length: the cabin clears the two rims of the wheel
    for sy in (-1.2, 1.2):
        ga.strut(g, (0.0, sy, 0.0), (0.0, sy, -1.09), 0.05, 0.05, M["steel"], 5)
    ga.strut(g, (0.0, -1.3, 0.0), (0.0, 1.3, 0.0), 0.07, 0.07, M["steel"], 6)
    ga.box(g, (0.0, 0.0, -1.15), (2.0, 2.60, 0.12), M["white"], bevel=0.04)
    ga.box(g, (0.0, 0.0, -1.25), (1.88, 2.48, 0.10), M[col])
    for sy in (-0.95, 0.95):                # two small lamps over the doors
        ga.ball(g, (0.0, sy, -1.315), 0.04, M["window_lit"], 6)
    ga.box(g, (0.0, 0.0, F - 0.05), (1.9, 2.60, 0.10), M["dark"])
    for sx in (-0.90, 0.90):
        for sy in (-Y, Y):
            ga.box(g, (sx, sy, (F + T) * 0.5), (0.09, 0.09, T - F), M["white"])
    WH = 0.70                               # lower walls, with a door gap on the Y sides
    for sx in (-0.90, 0.90):
        ga.box(g, (sx, 0.0, F + WH * 0.5), (0.06, 2.0 * Y, WH), M[col])
        ga.box(g, (sx, 0.0, F + WH + 0.025), (0.10, 2.0 * Y + 0.04, 0.05), M["white"])
        ga.box(g, (sx, 0.0, (F + WH + 0.05 + T) * 0.5), (0.03, 2.0 * Y, T - F - WH - 0.05), M["glass"])
    for sy in (-Y, Y):
        for sx in (-0.68, 0.68):
            ga.box(g, (sx, sy, F + WH * 0.5), (0.40, 0.06, WH), M[col])
            ga.box(g, (sx, sy, F + WH + 0.025), (0.44, 0.10, 0.05), M["white"])
            ga.box(g, (sx, sy, (F + WH + 0.05 + T) * 0.5), (0.40, 0.03, T - F - WH - 0.05), M["glass"])
        for sx in (-0.46, 0.46):
            ga.box(g, (sx, sy, (F + T) * 0.5), (0.05, 0.07, T - F), M["white"])
    for sx in (-1.0, 1.0):                  # benches along the X walls
        ga.box(g, (sx * 0.63, 0.0, F + 0.43), (0.42, 2.2, 0.06), M["wood"])
        ga.box(g, (sx * 0.845, 0.0, F + 0.70), (0.04, 2.2, 0.30), M["wood"])
        for sy in (-1.0, 0.0, 1.0):
            ga.box(g, (sx * 0.63, sy, F + 0.20), (0.38, 0.06, 0.40), M["dark"])
    return ga.finish(g, "Gondola_%02d" % k, mats, loc=loc)


# ------------------------------------------------------------------ lighthouse

def build_lighthouse(mats):
    bm = bmesh.new()
    H = 30.0

    def rad(z):
        return 5.4 - 2.1 * (z / H) ** 0.85
    zs = [0.0, 2.4, 6.8, 11.2, 15.6, 20.0, 24.4, 28.6]
    rings = [circle(0.0, 0.0, rad(z), 24, z) for z in zs]
    ga.loft(bm, rings, mat_fn=lambda i, j: M["red"] if i % 2 == 1 else M["white"], cap0=False, cap1=True)
    ga.strut(bm, (0.0, 0.0, 0.0), (0.0, 0.0, 0.9), 6.3, 5.9, M["concrete"], 24)
    # gallery
    ga.strut(bm, (0.0, 0.0, 28.5), (0.0, 0.0, 29.05), 4.9, 4.9, M["dark"], 24)
    for k in range(20):
        a0, a1 = 2.0 * PI * k / 20.0, 2.0 * PI * (k + 1) / 20.0
        ga.strut(bm, (4.7 * math.cos(a0), 4.7 * math.sin(a0), 29.05), (4.7 * math.cos(a0), 4.7 * math.sin(a0), 30.15),
                 0.04, 0.04, M["white"], 4)
        for hh in (30.15, 29.6):
            ga.strut(bm, (4.7 * math.cos(a0), 4.7 * math.sin(a0), hh), (4.7 * math.cos(a1), 4.7 * math.sin(a1), hh),
                     0.035, 0.035, M["white"], 4, caps=False)
    # lantern room
    ga.strut(bm, (0.0, 0.0, 29.05), (0.0, 0.0, 29.55), 2.55, 2.55, M["dark"], 20)
    ga.strut(bm, (0.0, 0.0, 29.55), (0.0, 0.0, 32.5), 2.3, 2.3, M["glass"], 20, caps=False)
    for k in range(10):
        a = 2.0 * PI * k / 10.0
        ga.strut(bm, (2.33 * math.cos(a), 2.33 * math.sin(a), 29.55), (2.33 * math.cos(a), 2.33 * math.sin(a), 32.5),
                 0.07, 0.07, M["white"], 5)
    ga.strut(bm, (0.0, 0.0, 29.6), (0.0, 0.0, 31.9), 0.5, 0.35, M["steel"], 10)
    ga.ball(bm, (0.0, 0.0, 31.0), 0.85, M["glow"], 12)
    ga.strut(bm, (0.0, 0.0, 32.5), (0.0, 0.0, 32.9), 2.9, 2.9, M["white"], 20)
    ga.strut(bm, (0.0, 0.0, 32.9), (0.0, 0.0, 35.4), 2.8, 0.35, M["red"], 20)
    ga.ball(bm, (0.0, 0.0, 35.6), 0.42, M["steel"], 10)
    ga.strut(bm, (0.0, 0.0, 35.6), (0.0, 0.0, 38.0), 0.05, 0.02, M["steel"], 5)
    ga.ball(bm, (0.0, 0.0, 38.1), 0.14, M["light_red"], 6)
    # door and windows
    ga.box(bm, (5.25, 0.0, 1.5), (0.7, 1.6, 2.6), M["dark"], bevel=0.05)
    ga.box(bm, (5.45, 0.0, 2.95), (0.9, 2.1, 0.25), M["white"])
    for (ang, zz) in ((0.5, 8.5), (2.6, 13.0), (4.4, 17.5), (1.2, 22.0), (5.5, 26.0)):
        r = rad(zz)
        ga.box(bm, (r * math.cos(ang), r * math.sin(ang), zz), (0.5, 0.8, 1.3), M["window"],
               rot=Matrix.Rotation(ang, 4, 'Z'))
    # keeper's house
    hx, hy = -11.0, 2.0
    ga.box(bm, (hx, hy, 1.9), (8.0, 6.0, 3.4), M["wall"], bevel=0.05)
    gable_roof(bm, hx, hy, 8.0, 6.0, 3.6, 2.0, M["red"])
    ga.box(bm, (hx + 4.02, hy, 1.25), (0.08, 1.1, 2.1), M["dark"])
    for sx in (-2.2, 2.0):
        ga.box(bm, (hx + sx, hy - 3.02, 2.1), (1.2, 0.06, 1.1), M["window"])
        ga.box(bm, (hx + sx, hy + 3.02, 2.1), (1.2, 0.06, 1.1), M["window"])
    ga.box(bm, (hx + 2.6, hy + 1.2, 4.9), (0.9, 0.9, 2.2), M["wall"])
    # flagpole and a bench looking at the sea
    ga.strut(bm, (6.0, -7.0, 0.9), (6.0, -7.0, 9.0), 0.07, 0.04, M["white"], 6)
    ga.quads(bm, [[(6.0, -7.0, 8.9), (6.0, -9.6, 8.7), (6.0, -9.6, 7.6), (6.0, -7.0, 7.8)]], M["accent"])
    ga.quads(bm, [[(6.0, -7.0, 7.8), (6.0, -9.6, 7.6), (6.0, -9.6, 8.7), (6.0, -7.0, 8.9)]], M["accent"])
    return [ga.finish(bm, "Lighthouse", mats)], 0.0


# ------------------------------------------------------------------ port

def build_crane(mats):
    """Ship-to-shore gantry crane; the boom reaches along -Y (the sea side)."""
    bm = bmesh.new()
    C, Wt = M["red"], M["white"]
    lx, ly, H = 9.0, 7.0, 44.0
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ga.box(bm, (sx * lx, sy * ly, H * 0.5), (1.5, 1.5, H), C)
            ga.box(bm, (sx * lx, sy * ly, 0.7), (3.2, 2.4, 1.4), M["dark"])
        ga.box(bm, (sx * lx, 0.0, 3.2), (1.2, 2.0 * ly, 1.5), C)
        ga.box(bm, (sx * lx, 0.0, H - 1.0), (1.4, 2.0 * ly + 1.5, 2.0), C)
        ga.strut(bm, (sx * lx, -ly, 4.0), (sx * lx, ly, H - 2.5), 0.36, 0.36, C, 6)
        ga.strut(bm, (sx * lx, ly, 4.0), (sx * lx, -ly, H - 2.5), 0.36, 0.36, C, 6)
    for sy in (-1.0, 1.0):
        ga.box(bm, (0.0, sy * ly, H - 1.0), (2.0 * lx, 1.4, 2.0), C)
        ga.box(bm, (0.0, sy * ly, 17.0), (2.0 * lx, 1.0, 1.2), C)
    zb = H + 1.5
    for sx in (-2.2, 2.2):
        ga.box(bm, (sx, -13.0, zb), (0.9, 70.0, 1.9), Wt)
    for y in range(-46, 23, 6):
        ga.box(bm, (0.0, float(y), zb - 0.5), (4.4, 0.5, 0.6), Wt)
    ga.box(bm, (0.0, 10.0, zb + 3.6), (7.0, 12.0, 5.0), Wt, bevel=0.15)
    ga.box(bm, (0.0, 10.0, zb + 6.25), (7.4, 12.4, 0.3), C)
    for sx in (-3.52, 3.52):
        ga.box(bm, (sx, 10.0, zb + 4.2), (0.05, 8.0, 1.2), M["window"])
    apex = (0.0, -ly, H + 20.0)
    for sx in (-1.0, 1.0):
        ga.strut(bm, (sx * 2.2, -ly, zb + 0.9), apex, 0.5, 0.4, C, 8)
        ga.strut(bm, (sx * 2.2, ly, zb + 0.9), apex, 0.4, 0.35, C, 8)
        ga.strut(bm, apex, (sx * 2.2, -46.0, zb + 0.9), 0.16, 0.16, M["steel"], 6)
        ga.strut(bm, apex, (sx * 2.2, -24.0, zb + 0.9), 0.16, 0.16, M["steel"], 6)
        ga.strut(bm, apex, (sx * 2.2, 21.0, zb + 0.9), 0.16, 0.16, M["steel"], 6)
    ga.box(bm, apex, (1.7, 1.7, 1.3), C)
    ga.ball(bm, (0.0, -ly, H + 21.3), 0.36, M["light_red"], 8)
    ga.ball(bm, (0.0, -47.2, zb + 1.4), 0.30, M["light_red"], 8)
    ga.ball(bm, (0.0, 21.6, zb + 1.4), 0.30, M["light_red"], 8)
    ty = -30.0
    ga.box(bm, (0.0, ty, zb - 1.4), (4.6, 3.6, 1.2), M["dark"])
    ga.box(bm, (2.7, ty, zb - 3.3), (2.2, 2.6, 2.4), Wt, bevel=0.1)
    ga.box(bm, (2.7, ty - 1.32, zb - 3.2), (1.8, 0.05, 1.2), M["window"])
    zc = zb - 18.0
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            ga.strut(bm, (sx * 0.9, ty + sy, zb - 2.0), (sx * 2.6, ty + sy * 1.2, zc + 2.9), 0.05, 0.05, M["dark"], 4)
    ga.box(bm, (0.0, ty, zc + 2.75), (6.4, 2.7, 0.35), M["yellow"])
    ga.box(bm, (0.0, ty, zc + 1.3), (6.06, 2.44, 2.59), M["blue"])
    for y in (-44.0, -30.0, -16.0, -2.0, 12.0):
        ga.box(bm, (0.0, y, zb - 1.05), (1.0, 0.5, 0.22), M["glow"])
    ga.box(bm, (lx + 1.5, ly, H * 0.5), (1.4, 1.7, H), M["steel"])
    for k in range(10):
        ga.box(bm, (lx + 2.22, ly, 3.0 + k * 4.2), (0.05, 1.2, 0.12), M["dark"])
    return [ga.finish(bm, "GantryCrane", mats)], 0.0


def build_cargo_ship(mats):
    """Container ship, bow towards +X, 150 m long."""
    bm = bmesh.new()
    rnd = random.Random(8)
    zd, zb, hb = 9.0, -3.0, 12.0
    stations = [(-75.0, 0.72, 1.0), (-70.0, 0.96, 0.2), (-62.0, 1.0, 0.0), (-30.0, 1.0, 0.0), (0.0, 1.0, 0.0),
                (34.0, 1.0, 0.0), (52.0, 0.90, 0.3), (64.0, 0.62, 1.6), (72.0, 0.28, 4.0), (75.5, 0.04, 7.0)]
    rings = []
    for x, k, rise in stations:
        b = hb * k
        rings.append([(x, -b, zd), (x, -b, zd - 3.2), (x, -b * 0.86, zb + 1.2 + rise), (x, b * 0.86, zb + 1.2 + rise),
                      (x, b, zd - 3.2), (x, b, zd)])

    def hull_mat(i, j):
        if j == 5:
            return M["steel"]
        return M["hull_red"] if j in (1, 2, 3) else M["hull_navy"]
    ga.loft(bm, rings, mat_fn=hull_mat, smooth=False)
    # white stripe along the hull
    for sy in (-1.0, 1.0):
        ga.box(bm, (-8.0, sy * (hb + 0.02), zd - 1.0), (120.0, 0.05, 0.5), M["white"])
    # forecastle
    ga.box(bm, (66.0, 0.0, zd + 1.3), (14.0, 12.0, 2.6), M["hull_navy"], bevel=0.2)
    ga.strut(bm, (68.0, 0.0, zd + 2.6), (68.0, 0.0, zd + 13.0), 0.22, 0.10, M["white"], 6)
    ga.box(bm, (68.0, 0.0, zd + 9.0), (0.3, 3.0, 0.3), M["white"])
    ga.ball(bm, (68.0, 0.0, zd + 13.2), 0.25, M["light_white"], 6)
    # superstructure at the stern
    sx = -60.0
    ga.box(bm, (sx, 0.0, zd + 7.5), (16.0, 21.0, 15.0), M["wall"], bevel=0.15)
    for k in range(5):
        zz = zd + 2.6 + k * 2.8
        for sy in (-1.0, 1.0):
            ga.box(bm, (sx, sy * 10.52, zz), (13.0, 0.05, 1.0), M["window"])
        ga.box(bm, (sx + 8.02, 0.0, zz), (0.05, 17.0, 1.0), M["window"])
    ga.box(bm, (sx + 1.0, 0.0, zd + 16.1), (12.0, 27.0, 2.2), M["wall"], bevel=0.1)
    ga.box(bm, (sx + 7.03, 0.0, zd + 16.3), (0.05, 24.0, 1.0), M["window"])
    ga.box(bm, (sx - 2.0, 0.0, zd + 20.5), (5.0, 6.0, 7.0), M["accent"], bevel=0.2)
    ga.box(bm, (sx - 2.0, 0.0, zd + 24.4), (5.3, 6.3, 0.9), M["dark"])
    ga.strut(bm, (sx + 2.0, 0.0, zd + 17.2), (sx + 2.0, 0.0, zd + 26.0), 0.18, 0.08, M["white"], 6)
    ga.box(bm, (sx + 2.0, 0.0, zd + 22.5), (0.3, 4.0, 0.25), M["white"])
    ga.ball(bm, (sx + 2.0, 0.0, zd + 26.2), 0.22, M["light_white"], 6)
    # containers on deck
    cols = ["red", "blue", "green", "orange", "yellow", "accent2", "steel", "white", "accent", "hull_red"]
    x = -48.0
    while x < 46.0:
        for row in range(8):
            y = (row - 3.5) * 2.62
            hgt = rnd.randint(2, 5)
            if abs(x - 0.0) < 8.0 and abs(y) > 5.0:
                hgt = min(hgt, 2)
            for k in range(hgt):
                ga.box(bm, (x, y, zd + 1.3 + k * 2.6), (12.19, 2.44, 2.59), M[rnd.choice(cols)])
        x += 13.4
    # deck cranes
    for cx in (-14.0, 20.0):
        ga.strut(bm, (cx, 0.0, zd), (cx, 0.0, zd + 17.0), 0.9, 0.7, M["yellow"], 8)
        ga.box(bm, (cx, 0.0, zd + 17.8), (3.0, 3.0, 2.4), M["yellow"], bevel=0.1)
        ga.strut(bm, (cx, 0.0, zd + 18.0), (cx + 17.0, 0.0, zd + 23.0), 0.35, 0.2, M["yellow"], 6)
        ga.strut(bm, (cx + 17.0, 0.0, zd + 23.0), (cx + 17.0, 0.0, zd + 14.0), 0.04, 0.04, M["dark"], 4)
        ga.box(bm, (cx + 17.0, 0.0, zd + 13.2), (1.2, 1.2, 1.4), M["dark"])
    # rail along the deck edge
    for sy in (-1.0, 1.0):
        ga.strut(bm, (-74.0, sy * hb * 0.98, zd + 1.05), (50.0, sy * hb * 0.98, zd + 1.05), 0.04, 0.04, M["white"], 4)
        for k in range(30):
            xx = -74.0 + k * 4.2
            ga.strut(bm, (xx, sy * hb * 0.98, zd), (xx, sy * hb * 0.98, zd + 1.05), 0.03, 0.03, M["white"], 4, caps=False)
    for sy in (-1.0, 1.0):
        ga.ball(bm, (73.0, sy * 2.0, zd + 2.9), 0.25, M["light_green"], 6)
        ga.ball(bm, (-74.0, sy * 6.0, zd + 2.2), 0.25, M["light_red"], 6)
    return [ga.finish(bm, "CargoShip", mats)], 0.0


# ------------------------------------------------------------------ marina

def build_dock(mats):
    """Floating marina walkway along X with seven finger piers on the sea side (-Y)."""
    bm = bmesh.new()
    DZ = 0.55
    Lw, Ww = 54.0, 2.6
    n = int(Lw / 0.6)
    for i in range(n):
        x = -Lw * 0.5 + (i + 0.5) * Lw / n
        ga.box(bm, (x, 0.0, DZ - 0.05), (Lw / n - 0.03, Ww, 0.10), M["wood_dark"] if i % 4 == 0 else M["wood"])
    ga.box(bm, (0.0, 0.0, DZ - 0.36), (Lw, Ww - 0.2, 0.5), M["concrete"])
    fl = 7.5
    nf = int(fl / 0.6)
    for k in range(7):
        x = -Lw * 0.5 + 3.0 + k * 8.0
        for i in range(nf):
            y = -Ww * 0.5 - (i + 0.5) * fl / nf
            ga.box(bm, (x, y, DZ - 0.05), (1.3, fl / nf - 0.03, 0.10), M["wood"] if i % 3 else M["wood_dark"])
        ga.box(bm, (x, -Ww * 0.5 - fl * 0.5, DZ - 0.36), (1.1, fl, 0.5), M["concrete"])
        for sx in (-0.78, 0.78):
            ga.strut(bm, (x + sx, -Ww * 0.5 - fl + 0.4, -7.0), (x + sx, -Ww * 0.5 - fl + 0.4, DZ + 1.3), 0.17, 0.15, M["dark"], 8)
            ga.strut(bm, (x + sx, -Ww * 0.5 - fl + 0.4, DZ + 1.3), (x + sx, -Ww * 0.5 - fl + 0.4, DZ + 1.46), 0.22, 0.05,
                     M["yellow"], 8)
        for yy in (-Ww * 0.5 - 1.5, -Ww * 0.5 - fl + 1.3):
            ga.box(bm, (x + 0.52, yy, DZ + 0.08), (0.10, 0.36, 0.16), M["dark"])
            ga.box(bm, (x - 0.52, yy, DZ + 0.08), (0.10, 0.36, 0.16), M["dark"])
    x = -Lw * 0.5 + 1.0
    while x <= Lw * 0.5 + 0.1:
        ga.strut(bm, (x, Ww * 0.5 + 0.3, -7.0), (x, Ww * 0.5 + 0.3, DZ + 1.2), 0.18, 0.16, M["dark"], 8)
        x += 8.0
    # gangway from the quay
    gl, qz = 7.0, 1.95
    ang = math.atan2(qz - DZ, gl)
    ga.box(bm, (0.0, Ww * 0.5 + gl * 0.5, (DZ + qz) * 0.5 - 0.05), (1.9, math.hypot(gl, qz - DZ), 0.12), M["steel"],
           rot=Matrix.Rotation(ang, 4, 'X'))
    for sx in (-0.9, 0.9):
        ga.strut(bm, (sx, Ww * 0.5, DZ + 1.0), (sx, Ww * 0.5 + gl, qz + 1.0), 0.035, 0.035, M["white"], 5)
        for k in range(5):
            t = k / 4.0
            ga.strut(bm, (sx, Ww * 0.5 + gl * t, DZ + (qz - DZ) * t), (sx, Ww * 0.5 + gl * t, DZ + (qz - DZ) * t + 1.0),
                     0.03, 0.03, M["white"], 4)
    for x in (-22.0, -6.0, 10.0, 24.0):
        lamp_post(bm, x, Ww * 0.5 - 0.25, DZ, 3.3, 0.0, -1.0, reach=0.7)
    for x in (-18.0, 2.0, 18.0):
        ga.box(bm, (x, Ww * 0.5 - 0.3, DZ + 0.45), (1.6, 0.5, 0.9), M["white"], bevel=0.05)
        ga.box(bm, (x, Ww * 0.5 - 0.3, DZ + 0.95), (1.7, 0.6, 0.1), M["accent2"])
    return [ga.finish(bm, "MarinaDock", mats)], 0.0


def build_sailboat(mats):
    """Sailing yacht, bow towards +X, 9.5 m."""
    bm = bmesh.new()
    zd, zb, hb = 0.95, -0.55, 1.45
    st = [(-4.7, 0.55, 0.25), (-4.0, 0.88, 0.05), (-2.0, 1.0, 0.0), (0.5, 1.0, 0.0), (2.6, 0.82, 0.05),
          (4.0, 0.42, 0.25), (4.75, 0.04, 0.6)]
    rings = []
    for x, k, rise in st:
        b = hb * k
        rings.append([(x, -b, zd), (x, -b * 0.92, zd - 0.5), (x, -b * 0.45, zb + rise), (x, b * 0.45, zb + rise),
                      (x, b * 0.92, zd - 0.5), (x, b, zd)])
    ga.loft(bm, rings, mat_fn=lambda i, j: M["wood"] if j == 5 else (M["hull_red"] if j == 2 else M["white"]), smooth=False)
    ga.box(bm, (-0.6, 0.0, zd + 0.30), (3.4, 1.7, 0.6), M["white"], bevel=0.12)
    for sy in (-1.0, 1.0):
        ga.box(bm, (-0.6, sy * 0.86, zd + 0.36), (2.6, 0.03, 0.22), M["window"])
    ga.box(bm, (1.11, 0.0, zd + 0.36), (0.03, 1.2, 0.22), M["window"])
    ga.box(bm, (-3.0, 0.0, zd + 0.12), (1.9, 1.6, 0.24), M["white"], bevel=0.05)
    ga.box(bm, (0.2, 0.0, zb - 0.75), (1.7, 0.12, 1.5), M["hull_navy"])
    ga.box(bm, (-4.2, 0.0, zb - 0.45), (0.5, 0.06, 1.4), M["hull_navy"])
    ga.strut(bm, (-3.9, 0.0, zd + 0.2), (-3.2, 0.0, zd + 0.75), 0.03, 0.025, M["wood"], 5)
    mx, mh = 0.9, 12.8
    ga.strut(bm, (mx, 0.0, zd), (mx, 0.0, zd + mh), 0.075, 0.045, M["steel"], 6)
    ga.strut(bm, (mx, 0.0, zd + 1.5), (-3.5, 0.0, zd + 1.45), 0.05, 0.04, M["steel"], 5)
    main = [(mx - 0.08, 0.0, zd + 1.7), (-3.4, 0.0, zd + 1.65), (mx - 0.08, 0.0, zd + mh - 0.4)]
    jib = [(mx + 0.1, 0.0, zd + mh - 1.2), (4.6, 0.0, zd + 0.35), (mx + 0.25, 0.0, zd + 0.9)]
    for tri in (main, jib):
        ga.quads(bm, [tri], M["sail"], ref=(0.0, 1.0, 0.0))
        ga.quads(bm, [tri], M["sail"], ref=(0.0, -1.0, 0.0))
    ga.strut(bm, (mx, 0.0, zd + mh), (4.7, 0.0, zd + 0.1), 0.012, 0.012, M["dark"], 3)
    ga.strut(bm, (mx, 0.0, zd + mh), (-4.6, 0.0, zd + 0.1), 0.012, 0.012, M["dark"], 3)
    ga.box(bm, (mx, 0.0, zd + mh * 0.55), (0.05, 2.2, 0.05), M["steel"])
    ga.ball(bm, (mx, 0.0, zd + mh + 0.06), 0.07, M["light_white"], 6)
    for sy in (-1.0, 1.0):
        ga.strut(bm, (-4.4, sy * 0.8, zd), (-4.4, sy * 0.8, zd + 0.7), 0.02, 0.02, M["steel"], 4)
        ga.strut(bm, (2.6, sy * 0.95, zd), (2.6, sy * 0.95, zd + 0.7), 0.02, 0.02, M["steel"], 4)
        ga.strut(bm, (-4.4, sy * 0.8, zd + 0.7), (2.6, sy * 0.95, zd + 0.7), 0.015, 0.015, M["steel"], 4)
    return [ga.finish(bm, "Sailboat", mats)], 0.0


def build_yacht(mats):
    """Motor yacht, bow towards +X, 15 m."""
    bm = bmesh.new()
    zd, zb, hb = 2.3, -0.9, 2.3
    st = [(-7.4, 0.80, 0.1), (-6.6, 0.96, 0.0), (-3.0, 1.0, 0.0), (1.0, 1.0, 0.0), (4.0, 0.80, 0.15),
          (6.2, 0.42, 0.6), (7.6, 0.04, 1.6)]
    rings = []
    for x, k, rise in st:
        b = hb * k
        rings.append([(x, -b, zd), (x, -b, zd - 0.9), (x, -b * 0.7, zb + rise), (x, b * 0.7, zb + rise),
                      (x, b, zd - 0.9), (x, b, zd)])
    ga.loft(bm, rings, mat_fn=lambda i, j: M["wood"] if j == 5 else (M["hull_red"] if j == 2 else M["hull_navy"]), smooth=False)
    for sy in (-1.0, 1.0):
        ga.box(bm, (-1.0, sy * (hb + 0.01), zd - 0.35), (11.0, 0.03, 0.18), M["white"])
    ga.box(bm, (-1.4, 0.0, zd + 0.95), (7.6, 3.5, 1.9), M["white"], bevel=0.2)
    for sy in (-1.0, 1.0):
        ga.box(bm, (-1.2, sy * 1.76, zd + 1.15), (5.6, 0.04, 0.7), M["window"])
    ga.box(bm, (2.42, 0.0, zd + 1.2), (0.04, 2.6, 0.7), M["window"])
    ga.box(bm, (-2.2, 0.0, zd + 2.75), (5.0, 3.1, 1.7), M["white"], bevel=0.2)
    for sy in (-1.0, 1.0):
        ga.box(bm, (-2.2, sy * 1.56, zd + 2.95), (3.8, 0.04, 0.65), M["window"])
    ga.box(bm, (0.32, 0.0, zd + 2.95), (0.04, 2.5, 0.7), M["window"])
    ga.box(bm, (-2.6, 0.0, zd + 3.7), (5.6, 3.5, 0.14), M["white"], bevel=0.05)
    for sy in (-1.0, 1.0):
        ga.strut(bm, (-3.6, sy * 1.4, zd + 3.75), (-4.2, sy * 1.4, zd + 5.6), 0.09, 0.07, M["white"], 6)
    ga.box(bm, (-4.2, 0.0, zd + 5.65), (0.5, 3.1, 0.14), M["white"])
    ga.ball(bm, (-4.2, 0.0, zd + 6.0), 0.34, M["white"], 8)
    ga.strut(bm, (-4.2, 0.9, zd + 5.7), (-4.2, 0.9, zd + 7.2), 0.03, 0.02, M["steel"], 4)
    ga.ball(bm, (-4.2, 0.9, zd + 7.25), 0.08, M["light_white"], 6)
    ga.box(bm, (4.4, 0.0, zd + 0.14), (2.4, 2.0, 0.22), M["accent"], bevel=0.08)
    ga.box(bm, (-8.0, 0.0, zd - 1.0), (1.3, 3.2, 0.14), M["wood"])
    pts = [(7.4, 0.0), (6.0, 1.2), (4.0, 1.85), (1.5, 2.15)]
    for sg in (-1.0, 1.0):
        for k in range(len(pts) - 1):
            a, b = pts[k], pts[k + 1]
            ga.strut(bm, (a[0], sg * a[1], zd + 0.9), (b[0], sg * b[1], zd + 0.9), 0.025, 0.025, M["steel"], 4)
            ga.strut(bm, (a[0], sg * a[1], zd), (a[0], sg * a[1], zd + 0.9), 0.02, 0.02, M["steel"], 4)
        ga.strut(bm, (1.5, sg * 2.15, zd + 0.9), (-6.6, sg * 2.15, zd + 0.9), 0.025, 0.025, M["steel"], 4)
    ga.ball(bm, (7.2, 0.0, zd + 1.0), 0.09, M["light_white"], 6)
    ga.ball(bm, (0.5, 2.2, zd + 0.2), 0.07, M["light_green"], 6)
    ga.ball(bm, (0.5, -2.2, zd + 0.2), 0.07, M["light_red"], 6)
    return [ga.finish(bm, "Yacht", mats)], 0.0


# ------------------------------------------------------------------ blimp

def build_blimp(mats):
    """Airship, nose towards +X, 34 m long; the ad panels look along +Y and -Y."""
    bm = bmesh.new()
    Lh, Rh, n = 17.0, 5.6, 18

    def rad(x):
        t = max(-1.0, min(1.0, x / Lh))
        return max(0.06, Rh * (1.0 - t * t) ** 0.45)
    rings = [[(x, rad(x) * math.cos(2.0 * PI * k / n), rad(x) * math.sin(2.0 * PI * k / n)) for k in range(n)]
             for x in [-Lh + 2.0 * Lh * i / 16.0 for i in range(17)]]

    def hm(i, j):
        s = math.sin(2.0 * PI * (j + 0.5) / n)
        return M["accent2"] if s < -0.40 else (M["accent"] if s < -0.22 else M["white"])
    ga.loft(bm, rings, mat_fn=hm)
    gp.set_ad(mats, "neon_tide")
    x0, x1, z0, z1 = -6.0, 6.0, -2.3, 2.7
    stn = [x0 + (x1 - x0) * i / 5.0 for i in range(6)]
    for sg in (-1.0, 1.0):
        for i in range(5):
            xa, xb = stn[i], stn[i + 1]
            ya0 = sg * (math.sqrt(max(rad(xa) ** 2 - z0 * z0, 0.01)) + 0.07)
            ya1 = sg * (math.sqrt(max(rad(xa) ** 2 - z1 * z1, 0.01)) + 0.07)
            yb0 = sg * (math.sqrt(max(rad(xb) ** 2 - z0 * z0, 0.01)) + 0.07)
            yb1 = sg * (math.sqrt(max(rad(xb) ** 2 - z1 * z1, 0.01)) + 0.07)
            if sg > 0:
                pts = [(xb, yb0, z0), (xa, ya0, z0), (xa, ya1, z1), (xb, yb1, z1)]
                uv = [(1.0 - (xb - x0) / (x1 - x0), 0.0), (1.0 - (xa - x0) / (x1 - x0), 0.0),
                      (1.0 - (xa - x0) / (x1 - x0), 1.0), (1.0 - (xb - x0) / (x1 - x0), 1.0)]
            else:
                pts = [(xa, ya0, z0), (xb, yb0, z0), (xb, yb1, z1), (xa, ya1, z1)]
                uv = [((xa - x0) / (x1 - x0), 0.0), ((xb - x0) / (x1 - x0), 0.0),
                      ((xb - x0) / (x1 - x0), 1.0), ((xa - x0) / (x1 - x0), 1.0)]
            gp.face(bm, pts, M["ad"], uvs=uv)
    # tail fins
    fr = rad(-13.5)
    for (cy, cz, sy, sz) in ((0.0, fr + 1.1, 0.24, 4.4), (0.0, -fr - 1.1, 0.24, 4.4), (fr + 1.1, 0.0, 4.4, 0.24),
                             (-fr - 1.1, 0.0, 4.4, 0.24)):
        ga.box(bm, (-13.6, cy, cz), (5.4, sy, sz), M["accent2"], bevel=0.05)
        ga.box(bm, (-15.4, cy * 1.25, cz * 1.25), (1.3, sy + 0.02, sz * 0.7), M["accent"])
    # gondola
    gz = -Rh - 0.75
    ga.box(bm, (-1.0, 0.0, gz), (6.6, 2.2, 2.0), M["white"], bevel=0.25)
    for sy in (-1.0, 1.0):
        ga.box(bm, (-1.0, sy * 1.11, gz + 0.25), (5.2, 0.03, 0.7), M["window"])
        ga.strut(bm, (-2.6, sy * 1.1, gz - 0.2), (-2.6, sy * 2.0, gz - 0.2), 0.08, 0.06, M["steel"], 5)
        ga.strut(bm, (-3.3, sy * 2.0, gz - 0.2), (-1.9, sy * 2.0, gz - 0.2), 0.34, 0.30, M["dark"], 8)
        ga.box(bm, (-1.9, sy * 2.0, gz - 0.2), (0.05, 1.2, 0.08), M["steel"])
    ga.box(bm, (2.31, 0.0, gz + 0.2), (0.03, 1.6, 0.8), M["window"])
    ga.box(bm, (-1.0, 0.0, gz - 1.02), (6.0, 1.8, 0.05), M["glow"])
    ga.ball(bm, (-16.4, 0.0, 0.0), 0.2, M["light_red"], 6)
    ga.ball(bm, (Lh - 0.1, 0.0, 0.0), 0.3, M["light_white"], 6)
    for x in (-8.0, 0.0, 8.0):
        ga.ball(bm, (x, 0.0, -rad(x) - 0.05), 0.16, M["light_red"] if x < 0 else M["light_green"], 6)
    return [ga.finish(bm, "Blimp", mats)], -Rh - 4.0


# ------------------------------------------------------------------ radio mast

def build_radio_mast(mats):
    """Lattice mast, 85 m; the origin is at the centre of the base."""
    bm = bmesh.new()
    H, secs = 85.0, 10

    def hw(z):
        return 4.6 - 3.7 * (z / H)
    for s in range(secs):
        z0, z1 = H * s / secs, H * (s + 1) / secs
        c = M["red"] if s % 2 == 0 else M["white"]
        a, b = hw(z0), hw(z1)
        cs = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        for k in range(4):
            x0, y0 = cs[k][0] * a, cs[k][1] * a
            x1, y1 = cs[k][0] * b, cs[k][1] * b
            ga.strut(bm, (x0, y0, z0), (x1, y1, z1), 0.20 - 0.008 * s, 0.19 - 0.008 * s, c, 6, caps=False)
            nx, ny = cs[(k + 1) % 4]
            ga.strut(bm, (x1, y1, z1), (nx * b, ny * b, z1), 0.07, 0.07, c, 4, caps=False)
            ga.strut(bm, (x0, y0, z0), (nx * b, ny * b, z1), 0.05, 0.05, c, 4, caps=False)
            ga.strut(bm, (nx * a, ny * a, z0), (x1, y1, z1), 0.05, 0.05, c, 4, caps=False)
    for z in (H * 0.36, H * 0.70, H + 0.3):
        ga.ball(bm, (0.0, 0.0, z), 0.38, M["light_red"], 8)
        for k in range(4):
            ga.ball(bm, (hw(min(z, H)) * cs[k][0], hw(min(z, H)) * cs[k][1], min(z, H)), 0.16, M["light_red"], 6)
    ga.strut(bm, (0.0, 0.0, H), (0.0, 0.0, H + 9.0), 0.12, 0.04, M["steel"], 6)
    for (z, ang) in ((62.0, 0.4), (70.0, 2.5), (55.0, 4.4)):
        d = Vector((math.cos(ang), math.sin(ang), 0.0))
        p = d * (hw(z) + 0.3)
        ga.strut(bm, (p.x, p.y, z), (p.x + d.x * 0.7, p.y + d.y * 0.7, z), 1.1, 1.1, M["white"], 14)
        ga.strut(bm, (p.x, p.y, z), (p.x + d.x * 0.74, p.y + d.y * 0.74, z), 0.2, 0.2, M["dark"], 8)
    for (z, ang) in ((40.0, 1.2), (47.0, 3.6), (76.0, 5.3)):
        d = Vector((math.cos(ang), math.sin(ang), 0.0))
        p = d * (hw(z) + 0.2)
        ga.box(bm, (p.x + d.x * 0.4, p.y + d.y * 0.4, z), (0.5, 2.6, 0.35), M["white"], rot=Matrix.Rotation(ang, 4, 'Z'))
    ga.box(bm, (0.0, 0.0, 0.3), (11.0, 11.0, 0.6), M["concrete"])
    ga.box(bm, (5.5, -4.0, 1.9), (4.0, 3.0, 2.6), M["wall"], bevel=0.05)
    ga.box(bm, (5.5, -4.0, 3.3), (4.5, 3.5, 0.2), M["concrete"])
    ga.box(bm, (5.5, -5.52, 1.3), (0.9, 0.05, 2.0), M["dark"])
    for k in range(4):
        a = PI * 0.25 + k * PI * 0.5
        ga.strut(bm, (4.2 * math.cos(a), 4.2 * math.sin(a), 0.6), (hw(30.0) * math.cos(a) * 1.41, hw(30.0) * math.sin(a) * 1.41, 30.0),
                 0.03, 0.03, M["dark"], 4)
    return [ga.finish(bm, "RadioMast", mats)], 0.0


# ------------------------------------------------------------------ hillside letters

def build_hill_letters(mats):
    """SAN VERANO in 13 m letters; one object per letter, each with its origin at the bottom centre."""
    text = "SAN VERANO"
    font = bpy.data.fonts.load(os.path.join(ROOT, "assets", "fonts", "FiraSans-Heavy.ttf"))
    objs = []
    x = 0.0
    idx = 0
    for ch in text:
        if ch == " ":
            x += 6.0
            continue
        cu = bpy.data.curves.new("L", 'FONT')
        cu.body = ch
        cu.font = font
        cu.size = 17.0
        cu.extrude = 0.55
        cu.align_x = 'CENTER'
        cu.align_y = 'BOTTOM_BASELINE'
        cu.resolution_u = 3
        tmp = bpy.data.objects.new("tmp", cu)
        bpy.context.scene.collection.objects.link(tmp)
        dg = bpy.context.evaluated_depsgraph_get()
        me = bpy.data.meshes.new_from_object(tmp.evaluated_get(dg))
        bpy.data.objects.remove(tmp)
        bm = bmesh.new()
        bm.from_mesh(me)
        bpy.data.meshes.remove(me)
        bmesh.ops.transform(bm, matrix=Matrix.Rotation(PI * 0.5, 4, 'X'), verts=bm.verts[:])
        bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=0.002)
        for f in bm.faces:
            f.material_index = M["sign_white"]
            f.smooth = False
        ob = ga.finish(bm, "Letter_%02d" % idx, mats, loc=(x, 0.0, 0.0))
        objs.append(ob)
        idx += 1
        x += 9.2 if ch != "I" else 6.0
    # thin supports behind each letter
    return objs, 0.0


# ------------------------------------------------------------------ gas station and diner

def build_gas_station(mats):
    """Canopy, pumps and shop on a 34 x 30 m lot; the shop front looks along -Y."""
    bm = bmesh.new()
    ga.box(bm, (0.0, 0.0, 5.6), (18.0, 10.0, 0.9), M["white"], bevel=0.06)
    ga.box(bm, (0.0, 0.0, 5.6), (18.1, 10.1, 0.5), M["accent"])
    for sx in (-9.04, 9.04):
        ga.box(bm, (sx, 0.0, 5.6), (0.06, 9.6, 0.16), M["neon"])
    for sy in (-5.04, 5.04):
        ga.box(bm, (0.0, sy, 5.6), (17.6, 0.06, 0.16), M["neon"])
    for sx in (-5.5, 5.5):
        for sy in (-3.0, 3.0):
            ga.box(bm, (sx, sy, 2.6), (0.5, 0.5, 5.2), M["white"])
            ga.box(bm, (sx, sy, 0.5), (0.8, 0.8, 1.0), M["yellow"])
        for sy in (-1.5, 1.5):
            ga.box(bm, (sx, sy, 5.1), (2.4, 0.6, 0.08), M["glow"])
    for sx in (-5.5, 5.5):
        ga.box(bm, (sx, 0.0, 0.1), (1.5, 7.6, 0.2), M["concrete"], bevel=0.03)
        for sy in (-2.2, 2.2):
            ga.box(bm, (sx, sy, 1.15), (0.95, 1.25, 1.9), M["white"], bevel=0.05)
            ga.box(bm, (sx, sy, 2.0), (1.0, 1.3, 0.22), M["accent"])
            for sxx in (-0.485, 0.485):
                ga.box(bm, (sx + sxx, sy, 1.45), (0.02, 0.7, 0.5), M["window"])
                ga.box(bm, (sx + sxx, sy, 0.75), (0.02, 0.9, 0.3), M["dark"])
        for sy in (-3.6, 3.6):
            ga.strut(bm, (sx, sy, 0.2), (sx, sy, 1.0), 0.09, 0.09, M["yellow"], 8)
    sy0 = 10.0
    ga.box(bm, (0.0, sy0, 2.2), (15.0, 8.0, 4.4), M["wall"], bevel=0.05)
    ga.box(bm, (0.0, sy0 - 0.3, 4.5), (16.0, 9.4, 0.3), M["white"])
    ga.box(bm, (0.0, sy0 - 4.02, 1.7), (11.0, 0.06, 2.6), M["window"])
    for x in (-5.5, -2.75, 0.0, 2.75, 5.5):
        ga.box(bm, (x, sy0 - 4.05, 1.7), (0.12, 0.1, 2.7), M["steel"])
    ga.box(bm, (0.0, sy0 - 4.05, 3.15), (11.2, 0.1, 0.12), M["steel"])
    ga.box(bm, (0.0, sy0 - 4.1, 3.9), (15.0, 0.12, 0.9), M["accent"])
    tm = text_mat(mats, "gasolina")
    text_quad(bm, tm, (0.0, sy0 - 4.18, 3.9), (1.0, 0.0, 0.0), (0.0, 0.0, 1.0), 8.0, 8.0 * 192.0 / 1024.0)
    for x in (-5.0, 5.0):
        ga.box(bm, (x, sy0 - 4.03, 4.05), (2.2, 0.05, 0.3), M["glow"])
    ga.box(bm, (-4.0, sy0 + 1.0, 5.1), (2.0, 1.6, 0.9), M["steel"])
    ga.box(bm, (3.5, sy0 + 1.5, 5.0), (1.2, 1.2, 0.7), M["steel"])
    px, py = 14.5, -11.0
    ga.strut(bm, (px, py, 0.0), (px, py, 9.5), 0.22, 0.18, M["pole"], 8)
    ga.box(bm, (px, py, 10.2), (4.6, 0.6, 3.4), M["accent"], bevel=0.1)
    ga.box(bm, (px, py, 10.2), (4.0, 0.66, 2.8), M["dark"])
    for sg in (-1.0, 1.0):
        ga.strut(bm, (px - 1.3, py + sg * 0.34, 10.2), (px + 1.3, py + sg * 0.34, 10.2), 1.15, 1.15, M["glow"], 20)
        ga.strut(bm, (px - 1.3, py + sg * 0.35, 10.2), (px + 1.3, py + sg * 0.35, 10.2), 0.75, 0.75, M["accent"], 20)
    # air and water station, bins, kerb
    ga.box(bm, (-12.5, 4.0, 0.9), (0.9, 0.7, 1.8), M["blue"], bevel=0.05)
    ga.box(bm, (-12.5, 4.0, 1.9), (1.0, 0.8, 0.2), M["white"])
    for x in (-9.0, 9.0):
        ga.box(bm, (x, sy0 - 5.2, 0.6), (0.7, 0.7, 1.2), M["green"], bevel=0.05)
    for x in range(-16, 17, 4):
        ga.box(bm, (float(x), -14.6, 0.08), (3.6, 0.3, 0.16), M["concrete"])
    return [ga.finish(bm, "GasStation", mats)], 0.0


def build_diner(mats):
    """Streamline diner, 20 x 8 m; the entrance and the sign look along -Y."""
    bm = bmesh.new()
    hl, r = 6.0, 4.0
    base = stadium(0.0, 0.0, hl, r, 8)
    inner = stadium(0.0, 0.0, hl, r - 0.3, 8)
    rings = [ring_xy(0.0, base), ring_xy(1.1, base), ring_xy(3.0, base), ring_xy(3.9, base), ring_xy(4.35, inner)]
    ga.loft(bm, rings, mat_fn=lambda i, j: [M["steel"], M["window_lit"], M["accent2"], M["white"]][i], smooth=False)
    # mullions
    x = -hl
    while x <= hl + 0.01:
        for sy in (-1.0, 1.0):
            ga.strut(bm, (x, sy * (r + 0.02), 1.1), (x, sy * (r + 0.02), 3.0), 0.07, 0.07, M["steel"], 5)
        x += 1.5
    for cx in (-hl, hl):
        for k in range(1, 6):
            a = -PI * 0.5 + PI * k / 6.0
            px, py = cx + (r + 0.02) * math.cos(a), (r + 0.02) * math.sin(a)
            ga.strut(bm, (px, py, 1.1), (px, py, 3.0), 0.07, 0.07, M["steel"], 5)
    # neon bands
    for (zz, rr) in ((3.06, r + 0.06), (3.95, r + 0.06), (1.04, r + 0.06)):
        pts = stadium(0.0, 0.0, hl, rr, 8)
        for k in range(len(pts)):
            a, b = pts[k], pts[(k + 1) % len(pts)]
            ga.strut(bm, (a[0], a[1], zz), (b[0], b[1], zz), 0.05, 0.05, M["neon"], 5, caps=False)
    # entrance
    ga.box(bm, (0.0, -r - 0.35, 1.35), (2.6, 0.7, 2.7), M["steel"], bevel=0.05)
    ga.box(bm, (0.0, -r - 0.72, 1.3), (2.0, 0.04, 2.4), M["window"])
    ga.box(bm, (0.0, -r - 1.2, 2.85), (4.4, 2.4, 0.22), M["white"], bevel=0.05)
    ga.box(bm, (0.0, -r - 2.42, 2.85), (4.4, 0.06, 0.16), M["neon"])
    ga.box(bm, (0.0, -r - 1.0, 0.08), (3.6, 2.0, 0.16), M["concrete"])
    ga.box(bm, (0.0, -r - 1.4, 0.0), (4.2, 1.4, 0.1), M["concrete"])
    for sx in (-2.0, 2.0):
        ga.strut(bm, (sx, -r - 2.1, 0.1), (sx, -r - 2.1, 2.75), 0.06, 0.06, M["steel"], 6)
    # roof: units and the sign
    ga.box(bm, (-3.5, 1.0, 4.8), (2.2, 1.6, 0.9), M["steel"], bevel=0.05)
    ga.box(bm, (4.0, 0.8, 4.7), (1.3, 1.3, 0.7), M["steel"], bevel=0.05)
    ga.box(bm, (0.0, 0.0, 6.25), (7.4, 0.4, 3.1), M["dark"], bevel=0.06)
    ga.box(bm, (0.0, 0.0, 7.86), (7.8, 0.5, 0.16), M["accent2"])
    for sx in (-2.6, 2.6):
        ga.strut(bm, (sx, 0.0, 4.3), (sx, 0.0, 4.8), 0.09, 0.09, M["steel"], 6)
    tm = text_mat(mats, "diner")
    for sg in (-1.0, 1.0):
        text_quad(bm, tm, (0.0, sg * 0.215, 6.25), (-sg, 0.0, 0.0), (0.0, 0.0, 1.0), 6.8, 6.8 * 192.0 / 512.0)
    ga.strut(bm, (0.0, 0.0, 7.9), (0.0, 0.0, 9.6), 0.04, 0.02, M["steel"], 5)
    ga.ball(bm, (0.0, 0.0, 9.7), 0.16, M["light_red"], 6)
    # terrace tables with umbrellas
    for (tx, ty, col) in ((-7.5, -7.5, "accent"), (7.5, -7.5, "yellow"), (-11.5, -5.0, "accent2")):
        ga.strut(bm, (tx, ty, 0.0), (tx, ty, 0.74), 0.05, 0.05, M["steel"], 6)
        ga.strut(bm, (tx, ty, 0.74), (tx, ty, 0.78), 0.55, 0.55, M["white"], 14)
        gp._umbrella(bm, tx, ty, 2.55, 1.45, M[col], M["white"], M["steel"], z0=0.0)
        for a in (0.4, 2.5, 4.6):
            ga.strut(bm, (tx + 0.85 * math.cos(a), ty + 0.85 * math.sin(a), 0.0),
                     (tx + 0.85 * math.cos(a), ty + 0.85 * math.sin(a), 0.46), 0.03, 0.03, M["steel"], 5)
            ga.strut(bm, (tx + 0.85 * math.cos(a), ty + 0.85 * math.sin(a), 0.46),
                     (tx + 0.85 * math.cos(a), ty + 0.85 * math.sin(a), 0.50), 0.2, 0.2, M[col], 10)
    return [ga.finish(bm, "Diner", mats)], 0.0


# ------------------------------------------------------------------ monorail

CAR_HW = 1.45
CAR_ZB = 0.30
CAR_ZT = 3.25
# material of each of the 16 profile segments of the car body
CAR_SEG = ['white', 'white', 'accent2', 'car_window', 'neon', 'white', 'white', 'white',
           'white', 'white', 'neon', 'car_window', 'accent2', 'white', 'white', 'dark']


def car_section(hw, zb, zt):
    """Body cross-section (y, z), 16 points, counter-clockwise seen from +X."""
    h = zt - zb
    us = [0.0, 0.1017, 0.2305, 0.2712, 0.7186, 0.7458, 0.9220, 1.0]
    ys = [0.862, 1.0, 1.0, 1.0, 1.0, 1.0, 0.841, 0.483]
    right = [(ys[k] * hw, zb + us[k] * h) for k in range(8)]
    left = [(-ys[k] * hw, zb + us[k] * h) for k in range(7, -1, -1)]
    return right + left


def build_monorail_car(mats, kind):
    """Monorail car, nose towards +X, origin on top of the guideway beam at the centre of its
    11.4 m slot.  kind: front (white lamps), tail (red lamps) or mid (no nose)."""
    bm = bmesh.new()
    nose = kind != 'mid'
    stations = [(-5.5, CAR_HW, CAR_ZB, CAR_ZT)]
    if nose:
        stations += [(3.3, 1.45, 0.30, 3.25), (3.9, 1.44, 0.31, 2.95), (4.5, 1.38, 0.34, 2.45),
                     (5.05, 1.24, 0.40, 1.90), (5.45, 1.00, 0.50, 1.42), (5.70, 0.62, 0.66, 1.08)]
    else:
        stations.append((5.5, CAR_HW, CAR_ZB, CAR_ZT))
    rings = [[(x, y, z) for (y, z) in car_section(hw, zb, zt)] for (x, hw, zb, zt) in stations]

    def cm(i, j):
        if j < 0:
            return M['dark'] if (i == 0 or not nose) else M['white']
        if nose and 1 <= i <= 3 and j in (6, 7, 8):
            return M['car_window']      # the windscreen
        return M[CAR_SEG[j]]
    ga.loft(bm, rings, mat_fn=cm)
    # the belly that wraps the beam, with its bogie fairings
    if nose:
        br = [(-5.35, 0.80, -0.95, 0.32), (3.3, 0.80, -0.95, 0.32), (4.4, 0.74, -0.70, 0.38), (5.1, 0.50, -0.25, 0.48)]
    else:
        br = [(-5.35, 0.80, -0.95, 0.32), (5.35, 0.80, -0.95, 0.32)]
    ga.loft(bm, [[(x, hw, zb), (x, hw, zt), (x, -hw, zt), (x, -hw, zb)] for (x, hw, zb, zt) in br], M['dark'], smooth=False)
    for sy in (-1.0, 1.0):
        for x in ((-3.6, 2.6) if nose else (-3.6, 3.6)):
            ga.box(bm, (x, sy * 0.83, -0.50), (1.7, 0.07, 0.55), M['steel'], bevel=0.02)
    # roof units
    for x in ((-2.7, 0.9) if nose else (-2.7, 2.7)):
        ga.box(bm, (x, 0.0, CAR_ZT + 0.11), (2.5, 1.5, 0.28), M['steel'], bevel=0.05)
        ga.box(bm, (x, 0.0, CAR_ZT + 0.255), (2.1, 1.1, 0.02), M['dark'])
    # window pillars, door seams and door sills
    pillars = [-5.42, -3.7, -1.85, 0.0, 1.85, 3.25] if nose else [-5.42, -3.7, -1.85, 0.0, 1.85, 3.7, 5.42]
    doors = (-2.775, 0.925) if nose else (-2.775, 2.775)
    for sy in (-1.0, 1.0):
        for x in pillars:
            ga.box(bm, (x, sy * (CAR_HW + 0.004), 1.76), (0.11, 0.02, 1.32), M['white'])
        for dx in doors:
            for off in (-0.72, 0.0, 0.72):
                ga.box(bm, (dx + off, sy * (CAR_HW + 0.005), 1.42), (0.035, 0.02, 2.0), M['dark'])
            ga.box(bm, (dx, sy * (CAR_HW + 0.006), 0.45), (1.44, 0.02, 0.05), M['yellow'])
    # gangway bellows at the flat end (both ends of a mid car)
    for ex in ((-5.5,) if nose else (-5.5, 5.5)):
        s = -1.0 if ex < 0 else 1.0
        ga.box(bm, (ex + s * 0.09, 0.0, 1.48), (0.18, 1.9, 2.25), M['dark'])
        for k in range(3):
            ga.box(bm, (ex + s * (0.03 + 0.06 * k), 0.0, 1.48), (0.025, 1.96, 2.31), M['rubber'])
    if nose:
        lm = M['light_white'] if kind == 'front' else M['light_red']
        for sy in (-1.0, 1.0):
            ga.box(bm, (5.705, sy * 0.40, 0.87), (0.05, 0.26, 0.13), lm)
        ga.box(bm, (5.705, 0.0, 0.87), (0.04, 0.40, 0.04), lm)
        ga.box(bm, (3.42, 0.0, 3.10), (0.10, 1.10, 0.20), M['glow'])      # destination display
        ga.ball(bm, (3.2, 0.0, CAR_ZT + 0.09), 0.07, M['light_red'] if kind == 'tail' else M['light_white'], 6)
    return [ga.finish(bm, 'Monorail' + kind.capitalize(), mats)], -1.2


def build_monorail_beam(mats):
    """One 6 m piece of the guideway beam along X, origin at the top centre."""
    bm = bmesh.new()
    ga.box(bm, (0.0, 0.0, -0.6), (6.0, 0.9, 1.2), M['concrete'], bevel=0.04)
    for sy in (-1.0, 1.0):
        ga.box(bm, (0.0, sy * 0.455, -0.34), (6.0, 0.03, 0.11), M['yellow'])
        ga.box(bm, (0.0, sy * 0.455, -0.78), (6.0, 0.03, 0.07), M['dark'])
    for ex in (-2.985, 2.985):
        ga.box(bm, (ex, 0.0, -0.6), (0.03, 0.93, 1.23), M['dark'])
    return [ga.finish(bm, 'MonorailBeam', mats)], -1.2


def build_monorail_pier(mats):
    """T-pier in the median, origin at the beam top centre, foot 16 m below."""
    bm = bmesh.new()
    corners = ((1, 1), (1, -1), (-1, -1), (-1, 1))
    ga.loft(bm, [[(sx * 0.5, sy * 1.15, -1.2) for sx, sy in corners],
                 [(sx * 0.5, sy * 0.70, -2.7) for sx, sy in corners]], M['concrete'], smooth=False)
    ga.box(bm, (0.0, 0.0, -9.1), (1.0, 1.4, 12.8), M['concrete'], bevel=0.16)
    ga.box(bm, (0.0, 0.0, -15.75), (1.5, 2.1, 0.5), M['concrete'], bevel=0.05)
    ga.box(bm, (0.0, 0.0, -3.3), (1.03, 1.43, 0.45), M['accent2'])
    ga.box(bm, (0.0, 0.0, -14.6), (1.03, 1.43, 0.30), M['yellow'])
    return [ga.finish(bm, 'MonorailPier', mats)], -16.0


def build_monorail_station(mats):
    """Elevated station over the median, 44 m along X, origin at the beam top centre.  Two side
    platforms at car-floor level, a glazed arched canopy and three wide piers of its own."""
    bm = bmesh.new()
    L = 44.0
    for sy in (-1.0, 1.0):
        ga.box(bm, (0.0, sy * 2.875, 0.125), (L, 2.65, 0.35), M['concrete'])
        ga.box(bm, (0.0, sy * 1.72, 0.306), (L, 0.26, 0.012), M['yellow'])
        ga.box(bm, (0.0, sy * 3.3, -0.52), (L, 0.7, 0.95), M['concrete'])
        rail(bm, (-L * 0.5, sy * 4.15), (L * 0.5, sy * 4.15), 0.30, M['steel'], h=1.1, step=2.2, r=0.04)
        for ex in (-1.0, 1.0):
            rail(bm, (ex * L * 0.5, sy * 1.6), (ex * L * 0.5, sy * 4.15), 0.30, M['steel'], h=1.1, step=1.3, r=0.04)
        for bx in (-13.5, -4.5, 4.5, 13.5):
            bench(bm, bx, sy * 3.55, 0.30, 0.0 if sy > 0 else PI)
        for tx in (-9.0, 9.0):
            ga.box(bm, (tx, sy * 3.7, 1.15), (0.55, 0.85, 1.7), M['dark'], bevel=0.03)
            ga.box(bm, (tx, sy * 3.265, 1.5), (0.42, 0.03, 0.55), M['glow'])
    for px in (-16.0, 0.0, 16.0):
        ga.box(bm, (px, 0.0, -9.0), (1.2, 1.4, 14.0), M['concrete'], bevel=0.16)
        ga.box(bm, (px, 0.0, -1.625), (1.5, 9.2, 0.75), M['concrete'], bevel=0.04)
        ga.box(bm, (px, 0.0, -15.75), (1.7, 2.1, 0.5), M['concrete'], bevel=0.05)
        for sy in (-1.0, 1.0):
            ga.box(bm, (px, sy * 3.3, -1.1), (0.8, 0.8, 0.32), M['concrete'])

    def roof_z(y):
        return 4.55 + 0.75 * (1.0 - (y / 4.9) ** 2)
    ys = [-4.9, -3.3, -1.65, 0.0, 1.65, 3.3, 4.9]
    rib_xs = [-22.0 + 5.5 * i for i in range(9)]
    for rx in rib_xs:
        for i in range(len(ys) - 1):
            ga.strut(bm, (rx, ys[i], roof_z(ys[i])), (rx, ys[i + 1], roof_z(ys[i + 1])), 0.09, 0.09, M['steel'], 6)
        for sy in (-1.0, 1.0):
            ga.strut(bm, (rx, sy * 4.05, 0.30), (rx, sy * 4.05, roof_z(4.05)), 0.08, 0.08, M['steel'], 6)
    for y in ys:
        ga.strut(bm, (-22.0, y, roof_z(y)), (22.0, y, roof_z(y)), 0.05, 0.05, M['steel'], 5)
    for i in range(len(rib_xs) - 1):
        for k in range(len(ys) - 1):
            x0, x1 = rib_xs[i], rib_xs[i + 1]
            gp.face(bm, [(x0, ys[k], roof_z(ys[k]) + 0.10), (x1, ys[k], roof_z(ys[k]) + 0.10),
                         (x1, ys[k + 1], roof_z(ys[k + 1]) + 0.10), (x0, ys[k + 1], roof_z(ys[k + 1]) + 0.10)], M['glass'])
        for sy in (-1.0, 1.0):
            ga.box(bm, (rib_xs[i] + 2.75, sy * 2.6, roof_z(2.6) - 0.14), (3.0, 0.14, 0.06), M['glow'])
    tm = text_mat(mats, 'metro')
    for sx_ in (-8.25, 8.25):
        for sy in (-1.0, 1.0):
            ga.box(bm, (sx_, sy * 2.4, 3.55), (3.4, 0.14, 0.8), M['dark'])
            for hx in (-1.4, 1.4):
                ga.strut(bm, (sx_ + hx, sy * 2.4, 3.95), (sx_ + hx, sy * 2.4, roof_z(2.4)), 0.03, 0.03, M['steel'], 5)
            text_quad(bm, tm, (sx_, sy * 2.325, 3.55), (sy, 0.0, 0.0), (0.0, 0.0, 1.0), 3.0, 0.56)
            text_quad(bm, tm, (sx_, sy * 2.475, 3.55), (-sy, 0.0, 0.0), (0.0, 0.0, 1.0), 3.0, 0.56)
    return [ga.finish(bm, 'MonorailStation', mats)], -16.0


BUILDERS = {
    'monorail_front': lambda m: build_monorail_car(m, 'front'),
    'monorail_mid': lambda m: build_monorail_car(m, 'mid'),
    'monorail_tail': lambda m: build_monorail_car(m, 'tail'),
    'monorail_beam': build_monorail_beam,
    'monorail_pier': build_monorail_pier,
    'monorail_station': build_monorail_station,    "pier": build_pier,
    "ferris_wheel": build_ferris,
    "lighthouse": build_lighthouse,
    "gantry_crane": build_crane,
    "cargo_ship": build_cargo_ship,
    "marina_dock": build_dock,
    "sailboat": build_sailboat,
    "yacht": build_yacht,
    "blimp": build_blimp,
    "radio_mast": build_radio_mast,
    "hill_letters": build_hill_letters,
    "gas_station": build_gas_station,
    "diner": build_diner,
}


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    render = "--no-render" not in argv
    ids = [a for a in argv if not a.startswith("--")] or list(BUILDERS.keys())
    out_models = os.path.join(ROOT, "assets", "models", "landmarks")
    out_prev = os.path.join(ROOT, ".vibe", "out", "landmarks")
    os.makedirs(out_models, exist_ok=True)
    os.makedirs(out_prev, exist_ok=True)
    for wid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        mats = make_mats()
        objs, ground_z = BUILDERS[wid](mats)
        bpy.context.view_layer.update()
        tris = 0
        lo = Vector((1e9, 1e9, 1e9))
        hi = Vector((-1e9, -1e9, -1e9))
        for o in objs:
            if o.type != 'MESH':
                continue
            o.data.calc_loop_triangles()
            tris += len(o.data.loop_triangles)
            for v in o.data.vertices:
                w = o.matrix_world @ v.co
                for k in range(3):
                    lo[k] = min(lo[k], w[k])
                    hi[k] = max(hi[k], w[k])
        if render:
            cam = ga.setup_preview(ground_z, max(60.0, (hi - lo).length * 3.0))
            bpy.context.scene.cycles.samples = 24
            bpy.context.scene.render.resolution_x = 800
            bpy.context.scene.render.resolution_y = 450
            ga.render_views(cam, out_prev, wid, lo, hi)
            for o in list(bpy.context.scene.objects):
                if o not in objs:
                    bpy.data.objects.remove(o)
        for o in bpy.context.scene.objects:
            o.select_set(o in objs)
        path = os.path.join(out_models, wid + ".glb")
        bpy.ops.export_scene.gltf(filepath=path, export_format='GLB', use_selection=True, export_yup=True,
                                  export_apply=False, export_materials='EXPORT', export_normals=True,
                                  export_texcoords=True, export_cameras=False, export_lights=False,
                                  export_animations=False)
        print("LANDMARK %-14s tris=%6d size=%6.0f kB box=(%.2f, %.2f, %.2f) z=[%.2f, %.2f] objects=%d" % (
            wid, tris, os.path.getsize(path) / 1024.0, hi.x - lo.x, hi.y - lo.y, hi.z - lo.z, lo.z, hi.z, len(objs)))


if __name__ == "__main__":
    main()

