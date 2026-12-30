"""Procedural weapon generator for NEON TIDE (Blender 4.3, headless).

    blender -b --python tools/blender/gen_weapons.py -- [ids...] [--no-render]

Writes assets/models/weapons/<id>.glb and preview renders to .vibe/out/weapons/.
Convention: origin at the centre of the firing-hand grip, muzzle towards +Y, up +Z, right +X
(after the glTF Y-up export the muzzle points to -Z in Godot).  Every model carries an empty
named "Muzzle" at the barrel mouth; the launcher also has a separate "Warhead" mesh.
"""
import bpy
import bmesh
import math
import os
import sys
from mathutils import Vector, Matrix

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))

(STEEL, POLY, WOOD, OLIVE, LENS, GLOW) = range(6)
# name, base colour, metallic, roughness, emission, emission strength
MAT_DEFS = {
    STEEL: ("steel", (0.075, 0.08, 0.09), 0.85, 0.4, None, 0.0),
    POLY: ("polymer", (0.02, 0.02, 0.023), 0.0, 0.6, None, 0.0),
    WOOD: ("wood", (0.28, 0.13, 0.05), 0.0, 0.48, None, 0.0),
    OLIVE: ("olive", (0.12, 0.15, 0.075), 0.4, 0.5, None, 0.0),
    LENS: ("lens", (0.02, 0.04, 0.06), 0.0, 0.05, (0.1, 0.55, 1.0), 0.8),
    GLOW: ("sight", (1.0, 0.9, 0.7), 0.0, 0.3, (1.0, 0.75, 0.3), 3.0),
}


def make_mats():
    out = []
    for idx in range(len(MAT_DEFS)):
        name, col, metal, rough, emit, estr = MAT_DEFS[idx]
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        b.inputs["Base Color"].default_value = (col[0], col[1], col[2], 1.0)
        b.inputs["Metallic"].default_value = metal
        b.inputs["Roughness"].default_value = rough
        if emit is not None:
            b.inputs["Emission Color"].default_value = (emit[0], emit[1], emit[2], 1.0)
            b.inputs["Emission Strength"].default_value = estr
        out.append(m)
    return out


# ------------------------------------------------------------------ geometry helpers
def add(bm, src, mat):
    for f in src.faces:
        f.material_index = mat
        f.smooth = True
    me = bpy.data.meshes.new("tmp")
    src.to_mesh(me)
    src.free()
    bm.from_mesh(me)
    bpy.data.meshes.remove(me)


def box(bm, c, size, mat, bevel=0.0, pitch=0.0, yaw=0.0):
    """Box centred at c, optional chamfer, pitched about X (front rises for positive pitch)."""
    s = bmesh.new()
    bmesh.ops.create_cube(s, size=1.0)
    for v in s.verts:
        v.co.x *= size[0]
        v.co.y *= size[1]
        v.co.z *= size[2]
    if bevel > 0.0:
        bmesh.ops.bevel(s, geom=s.edges[:], offset=bevel, segments=1, affect='EDGES', clamp_overlap=True)
    m = Matrix.Translation(Vector(c)) @ Matrix.Rotation(yaw, 4, 'Z') @ Matrix.Rotation(pitch, 4, 'X')
    bmesh.ops.transform(s, matrix=m, verts=s.verts[:])
    add(bm, s, mat)


def prism(bm, pts, hw, mat, bevel=0.0, x=0.0):
    """Extrude a (y, z) polygon along X (half width hw, centred on x), optional chamfer."""
    s = bmesh.new()
    a = [s.verts.new((x - hw, y, z)) for (y, z) in pts]
    b = [s.verts.new((x + hw, y, z)) for (y, z) in pts]
    n = len(pts)
    s.faces.new(a)
    s.faces.new(b[::-1])
    for i in range(n):
        j = (i + 1) % n
        s.faces.new((a[i], a[j], b[j], b[i]))
    bmesh.ops.recalc_face_normals(s, faces=s.faces[:])
    if bevel > 0.0:
        bmesh.ops.bevel(s, geom=s.edges[:], offset=bevel, segments=1, affect='EDGES', clamp_overlap=True)
    add(bm, s, mat)


def tube(bm, y0, y1, r0, r1, z, mat, x=0.0, segs=16, caps=True):
    """Cylinder / cone along Y from y0 (radius r0) to y1 (radius r1)."""
    s = bmesh.new()
    bmesh.ops.create_cone(s, cap_ends=caps, cap_tris=False, segments=segs, radius1=r0, radius2=r1,
                          depth=abs(y1 - y0))
    m = Matrix.Translation(Vector((x, (y0 + y1) * 0.5, z))) @ Matrix.Rotation(-math.pi * 0.5, 4, 'X')
    bmesh.ops.transform(s, matrix=m, verts=s.verts[:])
    add(bm, s, mat)


def post(bm, x, y, z0, z1, r0, r1, mat, segs=14):
    """Cylinder / cone along Z from z0 (radius r0) to z1 (radius r1)."""
    s = bmesh.new()
    bmesh.ops.create_cone(s, cap_ends=True, cap_tris=False, segments=segs, radius1=r0, radius2=r1,
                          depth=abs(z1 - z0))
    m = Matrix.Translation(Vector((x, y, (z0 + z1) * 0.5)))
    bmesh.ops.transform(s, matrix=m, verts=s.verts[:])
    add(bm, s, mat)


def pin(bm, y, z, r, hw, mat, x=0.0, segs=10):
    """Short cylinder across the weapon (along X)."""
    s = bmesh.new()
    bmesh.ops.create_cone(s, cap_ends=True, cap_tris=False, segments=segs, radius1=r, radius2=r, depth=hw * 2.0)
    m = Matrix.Translation(Vector((x, y, z))) @ Matrix.Rotation(math.pi * 0.5, 4, 'Y')
    bmesh.ops.transform(s, matrix=m, verts=s.verts[:])
    add(bm, s, mat)


def rail(bm, y0, y1, z, w=0.02, mat=STEEL):
    """Accessory rail with cross slots, top face at z."""
    box(bm, (0.0, (y0 + y1) * 0.5, z - 0.003), (w, y1 - y0, 0.006), mat, bevel=0.001)
    n = max(2, int((y1 - y0) / 0.02))
    step = (y1 - y0) / n
    for i in range(n):
        box(bm, (0.0, y0 + (i + 0.5) * step, z + 0.0015), (w + 0.002, step * 0.5, 0.003), mat)


def slots(bm, y0, y1, n, z, x, sz, mat):
    """Row of shallow dark slots on both sides (x is the half width of the part)."""
    step = (y1 - y0) / n
    for i in range(n):
        y = y0 + (i + 0.5) * step
        for sx in (-1.0, 1.0):
            box(bm, (sx * x, y, z), (0.003, step * 0.6, sz), mat)


GRIP = [(-0.016, 0.040), (0.036, 0.040), (0.028, -0.010), (0.016, -0.070), (-0.034, -0.062),
        (-0.028, -0.010), (-0.024, 0.020)]


def grip(bm, s=1.0, mat=POLY):
    prism(bm, [(y * s, z * s) for (y, z) in GRIP], 0.0145 * s, mat, bevel=0.004 * s)
    box(bm, (0.0, -0.009 * s, -0.069 * s), (0.031 * s, 0.058 * s, 0.008 * s), mat, bevel=0.002, pitch=0.16)


def trigger_group(bm, y0, y1, zf, zt):
    """Trigger guard between the grip front (y0) and y1, frame underside at zt, plus the trigger."""
    box(bm, (0.0, (y0 + y1) * 0.5, zf), (0.012, y1 - y0, 0.005), POLY)
    box(bm, (0.0, y1, (zf + zt) * 0.5), (0.012, 0.005, zt - zf), POLY)
    box(bm, (0.0, y0 + 0.022, (zf + zt) * 0.5 + 0.004), (0.006, 0.006, (zt - zf) * 0.6), STEEL, pitch=0.3)


def bore(bm, y, r, z):
    tube(bm, y - 0.002, y + 0.0006, r, r, z, POLY, segs=12)


# ------------------------------------------------------------------ the weapons
def build_pistol(bm):
    grip(bm)
    box(bm, (0.0, 0.055, 0.046), (0.027, 0.150, 0.014), POLY, bevel=0.002)          # frame
    box(bm, (0.0, 0.045, 0.068), (0.029, 0.175, 0.030), STEEL, bevel=0.004)         # slide
    for i in range(6):
        box(bm, (0.0, -0.036 + i * 0.006, 0.068), (0.0305, 0.0025, 0.022), STEEL)   # rear serrations
    box(bm, (0.005, 0.030, 0.079), (0.020, 0.040, 0.010), POLY)                     # ejection port
    tube(bm, 0.132, 0.138, 0.0065, 0.0065, 0.068, STEEL, segs=12)
    bore(bm, 0.138, 0.0042, 0.068)
    box(bm, (0.0, 0.122, 0.0855), (0.004, 0.008, 0.006), STEEL)                     # front sight
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.007, -0.034, 0.0855), (0.006, 0.008, 0.006), STEEL)         # rear sight
    trigger_group(bm, 0.030, 0.086, 0.006, 0.039)
    box(bm, (0.0, 0.105, 0.036), (0.020, 0.040, 0.006), STEEL)                      # accessory rail
    box(bm, (0.0, -0.044, 0.074), (0.008, 0.008, 0.014), STEEL, pitch=-0.3)         # hammer
    box(bm, (-0.0150, 0.020, 0.050), (0.003, 0.030, 0.006), STEEL)                  # slide stop
    pin(bm, 0.004, 0.030, 0.003, 0.0150, STEEL)
    return (0.0, 0.141, 0.068)


def build_smg(bm):
    grip(bm, 1.05)
    box(bm, (0.0, 0.070, 0.062), (0.044, 0.300, 0.052), STEEL, bevel=0.005)         # receiver
    box(bm, (0.0, 0.040, 0.030), (0.036, 0.120, 0.020), POLY, bevel=0.003)          # trigger housing
    prism(bm, [(0.085, 0.030), (0.125, 0.030), (0.142, -0.170), (0.100, -0.175)], 0.013, STEEL, bevel=0.003)
    box(bm, (0.0, 0.106, 0.022), (0.034, 0.050, 0.030), STEEL, bevel=0.003)         # magazine well
    trigger_group(bm, 0.030, 0.084, -0.004, 0.022)
    tube(bm, 0.220, 0.360, 0.020, 0.020, 0.064, POLY)                               # barrel shroud
    for i in range(4):
        tube(bm, 0.246 + i * 0.030, 0.252 + i * 0.030, 0.0215, 0.0215, 0.064, STEEL)
    tube(bm, 0.360, 0.395, 0.011, 0.011, 0.064, STEEL)
    bore(bm, 0.395, 0.0055, 0.064)
    box(bm, (0.0, 0.205, 0.040), (0.030, 0.040, 0.012), STEEL, bevel=0.002)         # foregrip mount
    post(bm, 0.0, 0.205, -0.075, 0.036, 0.016, 0.014, POLY)                         # vertical foregrip
    post(bm, 0.0, 0.205, -0.082, -0.075, 0.019, 0.019, POLY)
    rail(bm, -0.060, 0.210, 0.091)
    box(bm, (0.0, -0.048, 0.100), (0.018, 0.012, 0.014), STEEL, bevel=0.002)        # rear sight
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.008, 0.198, 0.103), (0.003, 0.010, 0.018), STEEL)           # front sight ears
    box(bm, (0.0, 0.198, 0.100), (0.003, 0.006, 0.012), STEEL)
    for sx in (-1.0, 1.0):                                                          # wire stock
        tube(bm, -0.270, -0.080, 0.005, 0.005, 0.076, STEEL, x=sx * 0.014, segs=8)
        tube(bm, -0.270, -0.080, 0.005, 0.005, 0.046, STEEL, x=sx * 0.014, segs=8)
    box(bm, (0.0, -0.275, 0.061), (0.040, 0.012, 0.062), POLY, bevel=0.004)
    pin(bm, 0.120, 0.075, 0.005, 0.010, STEEL, x=-0.027)                            # charging handle
    box(bm, (0.0215, 0.060, 0.070), (0.004, 0.050, 0.018), POLY)                    # ejection port
    box(bm, (-0.0225, 0.010, 0.045), (0.003, 0.022, 0.006), STEEL)                  # selector
    return (0.0, 0.400, 0.064)


def build_rifle(bm):
    grip(bm, 1.1)
    box(bm, (0.0, 0.060, 0.045), (0.042, 0.240, 0.030), STEEL, bevel=0.004)         # lower receiver
    box(bm, (0.0, 0.060, 0.078), (0.044, 0.260, 0.036), STEEL, bevel=0.005)         # upper receiver
    box(bm, (0.0, 0.098, 0.030), (0.046, 0.060, 0.030), STEEL, bevel=0.003)         # magazine well
    prism(bm, [(0.075, 0.032), (0.122, 0.032), (0.135, -0.060), (0.158, -0.165), (0.112, -0.180),
               (0.092, -0.065)], 0.0125, STEEL, bevel=0.003)
    trigger_group(bm, 0.030, 0.070, -0.002, 0.030)
    tube(bm, -0.250, -0.070, 0.013, 0.013, 0.075, STEEL)                            # buffer tube
    prism(bm, [(-0.110, 0.095), (-0.310, 0.095), (-0.315, -0.030), (-0.285, -0.035), (-0.220, 0.040),
               (-0.110, 0.050)], 0.019, POLY, bevel=0.005)
    box(bm, (0.0, -0.318, 0.032), (0.040, 0.008, 0.130), POLY, bevel=0.003)         # butt pad
    box(bm, (0.0, 0.345, 0.072), (0.046, 0.310, 0.050), POLY, bevel=0.008)          # handguard
    slots(bm, 0.215, 0.475, 6, 0.074, 0.0232, 0.014, STEEL)
    rail(bm, 0.200, 0.490, 0.100)
    rail(bm, -0.060, 0.190, 0.099)
    box(bm, (0.0, 0.300, 0.044), (0.020, 0.100, 0.006), STEEL)                      # lower rail
    tube(bm, 0.500, 0.660, 0.0085, 0.0085, 0.075, STEEL)                            # barrel
    box(bm, (0.0, 0.530, 0.082), (0.022, 0.030, 0.034), STEEL, bevel=0.003)         # gas block
    box(bm, (0.0, 0.530, 0.112), (0.004, 0.008, 0.030), STEEL)                      # front sight
    tube(bm, 0.660, 0.720, 0.0125, 0.0125, 0.075, STEEL)                            # muzzle brake
    for i in range(3):
        tube(bm, 0.672 + i * 0.016, 0.678 + i * 0.016, 0.0142, 0.0142, 0.075, STEEL)
    bore(bm, 0.720, 0.006, 0.075)
    box(bm, (0.0, 0.070, 0.106), (0.024, 0.060, 0.012), STEEL, bevel=0.002)         # optic mount
    tube(bm, 0.040, 0.100, 0.020, 0.020, 0.132, STEEL, caps=False)                  # optic body
    tube(bm, 0.097, 0.099, 0.017, 0.017, 0.132, LENS)
    tube(bm, 0.041, 0.043, 0.017, 0.017, 0.132, LENS)
    box(bm, (0.0, 0.070, 0.154), (0.010, 0.014, 0.006), STEEL)
    box(bm, (0.0, -0.076, 0.090), (0.050, 0.012, 0.008), STEEL)                     # charging handle
    box(bm, (0.0215, 0.080, 0.080), (0.004, 0.060, 0.016), POLY)                    # ejection port
    box(bm, (-0.0225, 0.030, 0.052), (0.003, 0.026, 0.007), STEEL)                  # selector
    pin(bm, 0.000, 0.045, 0.004, 0.0215, STEEL)
    pin(bm, 0.150, 0.045, 0.004, 0.0215, STEEL)
    return (0.0, 0.726, 0.075)


def build_shotgun(bm):
    grip(bm, 1.05)
    box(bm, (0.0, 0.080, 0.045), (0.044, 0.200, 0.070), STEEL, bevel=0.006)         # receiver
    trigger_group(bm, 0.030, 0.088, -0.006, 0.012)
    tube(bm, 0.180, 0.640, 0.0115, 0.0115, 0.064, STEEL)                            # barrel
    tube(bm, 0.180, 0.580, 0.0125, 0.0125, 0.034, STEEL)                            # magazine tube
    tube(bm, 0.580, 0.595, 0.0145, 0.0125, 0.034, STEEL)
    box(bm, (0.0, 0.560, 0.049), (0.022, 0.016, 0.052), STEEL, bevel=0.003)         # barrel clamp
    prism(bm, [(0.270, 0.058), (0.430, 0.058), (0.430, 0.012), (0.270, 0.012)], 0.024, WOOD, bevel=0.008)
    for i in range(8):
        for sx in (-1.0, 1.0):
            box(bm, (sx * 0.0245, 0.284 + i * 0.019, 0.035), (0.003, 0.008, 0.034), WOOD)
    for sx in (-1.0, 1.0):
        box(bm, (sx * 0.016, 0.225, 0.046), (0.003, 0.090, 0.008), STEEL)           # action bars
    prism(bm, [(0.000, 0.045), (-0.360, 0.040), (-0.365, -0.090), (-0.320, -0.095), (-0.100, -0.010),
               (0.000, -0.005)], 0.020, WOOD, bevel=0.008)
    box(bm, (0.0, -0.370, -0.025), (0.042, 0.012, 0.135), POLY, bevel=0.004)        # recoil pad
    box(bm, (0.0, 0.630, 0.078), (0.004, 0.004, 0.005), GLOW)                       # bead sight
    box(bm, (0.0215, 0.090, 0.055), (0.004, 0.070, 0.022), POLY)                    # ejection port
    pin(bm, 0.040, 0.030, 0.004, 0.0225, STEEL)
    pin(bm, 0.140, 0.030, 0.004, 0.0225, STEEL)
    bore(bm, 0.640, 0.0085, 0.064)
    return (0.0, 0.646, 0.064)


def build_rpg(bm, wh):
    """Launcher body in bm, the rocket warhead in wh (separate mesh so the game can hide it)."""
    grip(bm, 1.1, WOOD)
    box(bm, (0.0, 0.030, 0.045), (0.036, 0.110, 0.028), STEEL, bevel=0.004)         # trigger housing
    trigger_group(bm, 0.031, 0.078, -0.004, 0.031)
    tube(bm, -0.420, 0.400, 0.034, 0.034, 0.088, OLIVE, segs=20)                    # launch tube
    tube(bm, -0.100, 0.220, 0.043, 0.043, 0.088, WOOD, segs=20)                     # heat shield
    for y in (-0.090, 0.210):
        tube(bm, y - 0.007, y + 0.007, 0.0455, 0.0455, 0.088, STEEL, segs=20)
    tube(bm, -0.600, -0.420, 0.062, 0.034, 0.088, STEEL, segs=20)                   # venturi
    tube(bm, -0.5985, -0.5960, 0.056, 0.056, 0.088, POLY, segs=20)
    tube(bm, 0.400, 0.412, 0.0375, 0.0375, 0.088, STEEL, segs=20)
    box(bm, (0.0, 0.280, 0.052), (0.030, 0.045, 0.012), STEEL, bevel=0.002)         # second grip mount
    post(bm, 0.0, 0.280, -0.070, 0.050, 0.016, 0.015, WOOD)
    box(bm, (0.0, 0.060, 0.130), (0.020, 0.030, 0.030), STEEL, bevel=0.003)         # rear sight
    box(bm, (0.0, 0.330, 0.130), (0.012, 0.020, 0.028), STEEL, bevel=0.002)         # front sight
    box(bm, (0.0, 0.330, 0.146), (0.003, 0.004, 0.004), GLOW)
    pin(bm, -0.250, 0.088, 0.006, 0.040, STEEL, segs=12)                            # sling swivels
    pin(bm, 0.250, 0.088, 0.006, 0.040, STEEL, segs=12)
    tube(bm, 0.360, 0.400, 0.030, 0.046, 0.088, OLIVE, segs=20)                     # warhead
    tube(bm, 0.400, 0.520, 0.046, 0.046, 0.088, OLIVE, segs=20)
    tube(bm, 0.520, 0.700, 0.046, 0.012, 0.088, OLIVE, segs=20)
    tube(bm, 0.700, 0.730, 0.012, 0.004, 0.088, STEEL, segs=12)
    tube(bm, 0.455, 0.462, 0.0475, 0.0475, 0.088, STEEL, segs=20)
    return (0.0, 0.420, 0.088)


# ------------------------------------------------------------------ output
def finish(bm, name, mats):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in mats:
        me.materials.append(m)
    me.set_sharp_from_angle(angle=math.radians(38.0))
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def empty(name, loc):
    e = bpy.data.objects.new(name, None)
    e.empty_display_size = 0.03
    e.location = loc
    bpy.context.scene.collection.objects.link(e)
    return e


def setup_preview():
    s = bpy.context.scene
    s.render.engine = 'CYCLES'
    s.cycles.samples = 48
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
    bmesh.ops.create_grid(g, x_segments=1, y_segments=1, size=6.0)
    me = bpy.data.meshes.new("ground")
    g.to_mesh(me)
    g.free()
    gm = bpy.data.materials.new("ground")
    gm.use_nodes = True
    b = gm.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.10, 0.10, 0.11, 1.0)
    b.inputs["Roughness"].default_value = 0.6
    me.materials.append(gm)
    ob = bpy.data.objects.new("ground", me)
    ob.location = (0.0, 0.0, -0.22)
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
        ("side", (c.x + ln * 2.6 + 0.25, c.y, c.z + 0.05), c, 85),
        ("q34", (c.x + ln * 1.3 + 0.2, c.y + ln * 1.5 + 0.25, c.z + ln * 0.7 + 0.12), c, 85),
    ]
    for name, pos, tgt, lens in views:
        cam.data.lens = lens
        cam.data.clip_start = 0.01
        cam.location = pos
        d = Vector(tgt) - Vector(pos)
        cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
        s.render.filepath = os.path.join(out_dir, "%s_%s.png" % (wid, name))
        bpy.ops.render.render(write_still=True)


BUILDERS = {"pistol": build_pistol, "smg": build_smg, "rifle": build_rifle, "shotgun": build_shotgun,
            "rpg": build_rpg}


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    render = "--no-render" not in argv
    ids = [a for a in argv if not a.startswith("--")] or list(BUILDERS.keys())
    out_models = os.path.join(ROOT, "assets", "models", "weapons")
    out_prev = os.path.join(ROOT, ".vibe", "out", "weapons")
    os.makedirs(out_models, exist_ok=True)
    os.makedirs(out_prev, exist_ok=True)
    for wid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        mats = make_mats()
        bm = bmesh.new()
        wh = bmesh.new()
        muzzle = BUILDERS[wid](bm, wh) if wid == "rpg" else BUILDERS[wid](bm)
        objs = [finish(bm, "Body", mats)]
        if wid == "rpg":
            objs.append(finish(wh, "Warhead", mats))
        else:
            wh.free()
        objs.append(empty("Muzzle", muzzle))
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
                    lo[k] = min(lo[k], v.co[k])
                    hi[k] = max(hi[k], v.co[k])
        if render:
            cam = setup_preview()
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
        print("WEAPON %s tris=%d size=%.0f kB len=%.2f m muzzle=%s" % (
            wid, tris, os.path.getsize(path) / 1024.0, hi.y - lo.y, str(tuple(round(c, 3) for c in muzzle))))


if __name__ == "__main__":
    main()
