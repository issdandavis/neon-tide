"""Procedural car generator for NEON TIDE (Blender 4.3, headless).

Body: a lofted control cage (stations along Y, 8 rows per half section) with Catmull-Clark
subdivision. Details (lights, grille, handles) are patches projected onto the finished surface.
Nose points to +Y, right side +X, up +Z, ground at z = 0, origin on the ground under the middle
of the wheelbase. After glTF export (Y up) the nose points to -Z in Godot.
"""
import bpy
import bmesh
import math
from mathutils import Vector, Matrix
from mathutils.bvhtree import BVHTree

(PAINT, GLASS, TRIM, UNDER, PLASTIC, CHROME, HEAD, TAIL, IND, REV, PLATE, INTERIOR, SEAT, PAINT2,
 LBAR_R, LBAR_B, SIGN, GRILLE, TYRE, RIM, BRAKE, CALIPER, SCREEN) = range(23)

# name, base colour, metallic, roughness, emission, emission strength, alpha, coat
MAT_DEFS = {
    PAINT: ("paint", (0.6, 0.6, 0.6), 0.75, 0.3, None, 0.0, 1.0, 1.0),
    GLASS: ("glass", (0.015, 0.02, 0.025), 0.0, 0.04, None, 0.0, 0.55, 0.0),
    TRIM: ("trim", (0.03, 0.03, 0.035), 0.2, 0.45, None, 0.0, 1.0, 0.0),
    UNDER: ("underbody", (0.02, 0.02, 0.022), 0.0, 0.9, None, 0.0, 1.0, 0.0),
    PLASTIC: ("plastic", (0.035, 0.035, 0.04), 0.0, 0.6, None, 0.0, 1.0, 0.0),
    CHROME: ("chrome", (0.85, 0.85, 0.87), 1.0, 0.12, None, 0.0, 1.0, 0.0),
    HEAD: ("headlight", (0.9, 0.92, 1.0), 0.0, 0.15, (1.0, 0.97, 0.9), 1.5, 1.0, 0.0),
    TAIL: ("taillight", (0.45, 0.01, 0.01), 0.0, 0.2, (1.0, 0.05, 0.03), 0.6, 1.0, 0.0),
    IND: ("indicator", (0.8, 0.35, 0.02), 0.0, 0.2, (1.0, 0.5, 0.05), 0.3, 1.0, 0.0),
    REV: ("reverse", (0.85, 0.85, 0.85), 0.0, 0.2, None, 0.0, 1.0, 0.0),
    PLATE: ("plate", (0.85, 0.85, 0.8), 0.0, 0.5, None, 0.0, 1.0, 0.0),
    INTERIOR: ("interior", (0.045, 0.045, 0.05), 0.0, 0.8, None, 0.0, 1.0, 0.0),
    SEAT: ("seat", (0.09, 0.08, 0.075), 0.0, 0.7, None, 0.0, 1.0, 0.0),
    PAINT2: ("paint2", (0.9, 0.9, 0.9), 0.5, 0.35, None, 0.0, 1.0, 1.0),
    LBAR_R: ("lightbar_red", (0.6, 0.02, 0.02), 0.0, 0.2, (1.0, 0.05, 0.05), 1.0, 1.0, 0.0),
    LBAR_B: ("lightbar_blue", (0.02, 0.08, 0.6), 0.0, 0.2, (0.1, 0.2, 1.0), 1.0, 1.0, 0.0),
    SIGN: ("taxi_sign", (0.95, 0.8, 0.2), 0.0, 0.3, (1.0, 0.85, 0.3), 1.0, 1.0, 0.0),
    GRILLE: ("grille", (0.012, 0.012, 0.014), 0.3, 0.5, None, 0.0, 1.0, 0.0),
    TYRE: ("tyre", (0.018, 0.018, 0.02), 0.0, 0.85, None, 0.0, 1.0, 0.0),
    RIM: ("rim", (0.72, 0.73, 0.76), 0.8, 0.3, None, 0.0, 1.0, 0.0),
    BRAKE: ("brake", (0.22, 0.22, 0.23), 1.0, 0.4, None, 0.0, 1.0, 0.0),
    CALIPER: ("caliper", (0.7, 0.04, 0.03), 0.3, 0.4, None, 0.0, 1.0, 0.0),
    SCREEN: ("screen", (0.02, 0.05, 0.08), 0.0, 0.2, (0.25, 0.6, 1.0), 0.45, 1.0, 0.0),
}
_MATS = {}


def get_mats(paint=(0.6, 0.6, 0.6), paint2=(0.9, 0.9, 0.9)):
    """Returns the material list in index order (created once per Blender session)."""
    if _MATS:
        return [m for _, m in sorted(_MATS.items())]
    for idx, (name, col, metal, rough, emit, estr, alpha, coat) in MAT_DEFS.items():
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        b = m.node_tree.nodes["Principled BSDF"]
        c = paint if idx == PAINT else (paint2 if idx == PAINT2 else col)
        b.inputs["Base Color"].default_value = (c[0], c[1], c[2], 1.0)
        b.inputs["Metallic"].default_value = metal
        b.inputs["Roughness"].default_value = rough
        if emit is not None:
            b.inputs["Emission Color"].default_value = (emit[0], emit[1], emit[2], 1.0)
            b.inputs["Emission Strength"].default_value = estr
        if coat > 0.0:
            b.inputs["Coat Weight"].default_value = coat
            b.inputs["Coat Roughness"].default_value = 0.04
        if alpha < 1.0:
            b.inputs["Alpha"].default_value = alpha
            m.surface_render_method = 'BLENDED'
        _MATS[idx] = m
    return [m for _, m in sorted(_MATS.items())]


def lerp(a, b, t):
    return a + (b - a) * t


def sstep(a, b, x):
    t = max(0.0, min(1.0, (x - a) / (b - a)))
    return t * t * (3.0 - 2.0 * t)


def interp(prof, y):
    """profile rows: (tag, y, z_top, z_shoulder, z_bottom, half_width, roof_half_width)."""
    if y <= prof[0][1]:
        return prof[0][2:]
    if y >= prof[-1][1]:
        return prof[-1][2:]
    for i in range(len(prof) - 1):
        a, b = prof[i], prof[i + 1]
        if a[1] <= y <= b[1]:
            t = (y - a[1]) / max(1e-6, b[1] - a[1])
            return tuple(a[k] + (b[k] - a[k]) * t for k in range(2, 7))
    return prof[-1][2:]


def tag_y(spec, tag):
    for p in spec["profile"]:
        if p[0] == tag:
            return p[1]
    return None


def arch_height(spec, y):
    z = None
    ra = spec["arch_r"]
    for yw in spec["wheel_y"]:
        dy = y - yw
        if abs(dy) < ra - 1e-4:
            za = spec["wheel_r"] + math.sqrt(max(0.0, ra * ra - dy * dy))
            z = za if z is None else max(z, za)
    return z


def section(zt, zs, zb, w, wr, arch):
    """Half cross-section (x >= 0), 8 rows from the floor centre to the roof centre."""
    crown = 0.045
    d = zt - zs
    k = sstep(0.06, 0.16, d)
    z5 = lerp(zs + d * 0.72, zt - crown, k)
    z2 = zb if arch is None else max(zb, arch)
    zs_e = max(zs, z2 + 0.075)
    z3 = max(zb + (zs_e - zb) * 0.5, z2 + 0.035)
    z3 = min(z3, zs_e - 0.025)
    x2 = w - 0.06
    return [
        (0.0, zb),
        (x2 * 0.55, zb),
        (x2, z2),
        (w, z3),
        (w - 0.012, zs_e),
        (wr, z5),
        (wr * 0.55, zt - crown * 0.25),
        (0.0, zt),
    ]


def collect_stations(spec):
    prof = spec["profile"]
    keys = {p[1]: p[0] for p in prof}
    ys = list(keys.keys())
    for a, b in spec.get("side_glass", []):
        ys += [a, b]
    ra = spec["arch_r"]
    for yw in spec["wheel_y"]:
        zb = interp(prof, yw)[2]
        half = math.sqrt(max(0.0, ra * ra - (zb - spec["wheel_r"]) ** 2))
        n = 11
        for k in range(n + 1):
            ys.append(yw - half + 2.0 * half * k / n)
    ys = sorted(ys)
    out = []
    for y in ys:
        if out and y - out[-1][0] < 0.022:
            if y in keys and out[-1][1] is None:
                out[-1] = (y, keys[y])
            continue
        out.append((y, keys.get(y)))
    return out


def new_object(name, bm, mats):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    for m in mats:
        me.materials.append(m)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def build_body(spec, mats, debug=None):
    """Returns (object, BVH of the finished outer surface)."""
    prof = spec["profile"]
    st = collect_stations(spec)
    ys = [s[0] for s in st]
    cowl, roof_f = tag_y(spec, "cowl"), tag_y(spec, "roof_front")
    roof_r, deck = tag_y(spec, "roof_rear"), tag_y(spec, "deck")
    side = spec.get("side_glass", [])
    side_ys = set()
    for a, b in side:
        side_ys.add(a)
        side_ys.add(b)

    bm = bmesh.new()
    crease = bm.edges.layers.float.new("crease_edge")
    R, L = [], []
    for (y, _tag) in st:
        zt, zs, zb, w, wr = interp(prof, y)
        pts = section(zt, zs, zb, w, wr, arch_height(spec, y))
        rr = [bm.verts.new((x, y, z)) for (x, z) in pts]
        ll = [rr[j] if j in (0, 7) else bm.verts.new((-x, y, z)) for j, (x, z) in enumerate(pts)]
        R.append(rr)
        L.append(ll)

    regions = {}

    def add(region, f):
        regions.setdefault(region, []).append(f)

    def quad(a, b, c, d, mat, region=None):
        f = bm.faces.new((a, b, c, d))
        f.material_index = mat
        f.smooth = True
        if region:
            add(region, f)

    for i in range(len(ys) - 1):
        ym = 0.5 * (ys[i] + ys[i + 1])
        for j in range(7):
            mat, region = PAINT, None
            if j <= 1:
                mat = UNDER
            elif spec.get("two_tone") and j in (2, 3, 4) and spec["two_tone"][0] < ym < spec["two_tone"][1]:
                mat = PAINT2
            elif j == 4:
                for k, (a, b) in enumerate(side):
                    if a < ym < b:
                        mat, region = GLASS, "side%d" % k
            elif j >= 5:
                if min(cowl, roof_f) < ym < max(cowl, roof_f):
                    mat, region = GLASS, "windshield"
                elif min(roof_r, deck) < ym < max(roof_r, deck) and spec.get("rear_glass", True):
                    mat, region = GLASS, "rear"
            quad(R[i][j], R[i + 1][j], R[i + 1][j + 1], R[i][j + 1], mat, region)
            quad(L[i][j], L[i][j + 1], L[i + 1][j + 1], L[i + 1][j], mat, region)
    for idx in (0, len(ys) - 1):
        loop = [R[idx][j] for j in range(8)] + [L[idx][j] for j in range(6, 0, -1)]
        f = bm.faces.new(loop)
        f.material_index = PAINT
        f.smooth = True
    if debug:
        debug("cage", bm)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    if debug:
        debug("normals", bm)

    def cr(a, b, val):
        e = bm.edges.get((a, b))
        if e is not None and e[crease] < val:
            e[crease] = val

    n = len(ys)
    for i in range(n - 1):
        in_arch = arch_height(spec, 0.5 * (ys[i] + ys[i + 1])) is not None
        for j, v in ((1, 0.5), (2, 0.9 if in_arch else 0.7), (4, 0.45), (5, 0.25)):
            cr(R[i][j], R[i + 1][j], v)
            cr(L[i][j], L[i + 1][j], v)
    for i, (y, tag) in enumerate(st):
        for side_grid in (R, L):
            if tag in ("cowl", "deck"):
                for j in (4, 5, 6):
                    cr(side_grid[i][j], side_grid[i][j + 1], 0.3)
            if tag in ("roof_front", "roof_rear"):
                for j in (5, 6):
                    cr(side_grid[i][j], side_grid[i][j + 1], 0.2)
            if tag in ("tail_tip", "nose_tip"):
                for j in range(7):
                    cr(side_grid[i][j], side_grid[i][j + 1], 0.55)
            if y in side_ys:
                for j in (4, 5):
                    cr(side_grid[i][j], side_grid[i][j + 1], 0.5)

    if debug:
        debug("creases", bm)
    for name, faces in regions.items():
        thick = 0.03 if name.startswith("side") else 0.036
        res = bmesh.ops.inset_region(bm, faces=faces, thickness=thick, depth=-0.008,
                                     use_even_offset=True, use_boundary=True)
        for f in res["faces"]:
            f.material_index = TRIM
            f.smooth = True
        if debug:
            debug("inset " + name, bm)

    ob = new_object("body", bm, mats)
    mod = ob.modifiers.new("sub", 'SUBSURF')
    mod.levels = 2
    mod.render_levels = 2
    dg = bpy.context.evaluated_depsgraph_get()
    me2 = bpy.data.meshes.new_from_object(ob.evaluated_get(dg))
    ob.modifiers.clear()
    old = ob.data
    ob.data = me2
    bpy.data.meshes.remove(old)
    for p in me2.polygons:
        p.use_smooth = True
    if hasattr(me2, "set_sharp_from_angle"):
        me2.set_sharp_from_angle(angle=math.radians(38.0))
    bm2 = bmesh.new()
    bm2.from_mesh(me2)
    if debug:
        debug("subdiv", bm2)
    bvh = BVHTree.FromBMesh(bm2)
    return ob, bm2, bvh


def patch(bvh, center, ray, up, hw, hh, n=4.0, offset=0.004, rings=3, segs=28, mat=HEAD, squash=1.0):
    """Rounded-rectangle patch projected onto the body along `ray`; returns a new bmesh or None."""
    ray = Vector(ray).normalized()
    upv = Vector(up).normalized()
    right = upv.cross(ray).normalized()
    upv = ray.cross(right).normalized()
    c = Vector(center)

    def proj(px, py):
        o = c + right * px + upv * py - ray * 2.0
        loc, nrm, _idx, _dist = bvh.ray_cast(o, ray, 5.0)
        if loc is None:
            return None
        if nrm.dot(ray) > 0.0:
            nrm = -nrm
        return loc + nrm * offset

    pc = proj(0.0, 0.0)
    if pc is None:
        return None
    bm = bmesh.new()
    vc = bm.verts.new(pc)
    ringv = []
    for k in range(1, rings + 1):
        f = k / rings
        row = []
        for s in range(segs):
            a = 2.0 * math.pi * s / segs
            ca, sa = math.cos(a), math.sin(a)
            ex = 2.0 / n
            px = hw * math.copysign(abs(ca) ** ex, ca) * f
            py = hh * math.copysign(abs(sa) ** ex, sa) * f * squash
            p = proj(px, py)
            row.append(bm.verts.new(pc if p is None else p))
        ringv.append(row)
    faces = []
    for s in range(segs):
        faces.append(bm.faces.new((vc, ringv[0][s], ringv[0][(s + 1) % segs])))
        for k in range(rings - 1):
            faces.append(bm.faces.new((ringv[k][s], ringv[k + 1][s], ringv[k + 1][(s + 1) % segs],
                                       ringv[k][(s + 1) % segs])))
    bm.normal_update()
    tot = sum(f.normal.dot(-ray) * f.calc_area() for f in faces)
    if tot < 0.0:
        bmesh.ops.reverse_faces(bm, faces=faces)
    for f in faces:
        f.material_index = mat
        f.smooth = True
    return bm

def seam(bvh, pts, ray, width=0.008, offset=0.0025, mat=UNDER, closed=False, step=0.06):
    """Thin strip along a polyline of 3D points, each projected onto the body along `ray`.
    Returns a new bmesh, or None when nothing could be projected."""
    ray = Vector(ray).normalized()
    P = [Vector(p) for p in pts]
    if closed:
        P.append(P[0])
    samples = []
    for i in range(len(P) - 1):
        a, b = P[i], P[i + 1]
        n = max(1, int(math.ceil((b - a).length / step)))
        for k in range(n):
            samples.append(a.lerp(b, k / n))
    samples.append(P[-1])

    def proj(p):
        loc, nrm, _idx, _dist = bvh.ray_cast(p - ray * 2.0, ray, 5.0)
        if loc is None:
            return None
        if nrm.dot(ray) > 0.0:
            nrm = -nrm
        return loc + nrm * offset

    bm = bmesh.new()
    rows = []
    n = len(samples)
    for i, p in enumerate(samples):
        if closed:
            a = samples[i - 1] if i > 0 else samples[-2]
            b = samples[i + 1] if i < n - 1 else samples[1]
        else:
            a = samples[max(i - 1, 0)]
            b = samples[min(i + 1, n - 1)]
        t = b - a
        if t.length < 1e-6:
            t = Vector((1.0, 0.0, 0.0))
        side = t.cross(ray).normalized() * (width * 0.5)
        l = proj(p + side)
        r = proj(p - side)
        if l is None or r is None:
            rows.append(None)
            continue
        rows.append((bm.verts.new(l), bm.verts.new(r)))
    faces = []
    for i in range(len(rows) - 1):
        a, b = rows[i], rows[i + 1]
        if a is None or b is None:
            continue
        faces.append(bm.faces.new((a[0], a[1], b[1], b[0])))
    if not faces:
        bm.free()
        return None
    bm.normal_update()
    tot = sum(f.normal.dot(-ray) * f.calc_area() for f in faces)
    if tot < 0.0:
        bmesh.ops.reverse_faces(bm, faces=faces)
    for f in faces:
        f.material_index = mat
        f.smooth = True
    return bm

def merge_into(dst, src):
    """Append bmesh src into dst."""
    me = bpy.data.meshes.new("tmp")
    src.to_mesh(me)
    src.free()
    dst.from_mesh(me)
    bpy.data.meshes.remove(me)


def box(dst, center, size, mat, bevel=0.0, rot=None, smooth=True):
    """Axis-aligned (optionally rotated) box, optional bevel, appended to dst."""
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    for v in bm.verts:
        v.co.x *= size[0]
        v.co.y *= size[1]
        v.co.z *= size[2]
    if bevel > 0.0:
        bmesh.ops.bevel(bm, geom=bm.edges[:], offset=bevel, segments=2, affect='EDGES', profile=0.5)
    m = Matrix.Translation(Vector(center))
    if rot is not None:
        m = m @ rot
    bmesh.ops.transform(bm, matrix=m, verts=bm.verts[:])
    for f in bm.faces:
        f.material_index = mat
        f.smooth = smooth
    merge_into(dst, bm)


def lathe(dst, profile, segs, mat, x_sign=1.0, smooth=True):
    """Revolve (r, x) profile points about the X axis. The profile runs inner bead -> outer bead
    (see the notes in build_wheel for the winding)."""
    bm = bmesh.new()
    rings = []
    for (r, x) in profile:
        x *= x_sign
        if r < 1e-6:
            rings.append([bm.verts.new((x, 0.0, 0.0))])
        else:
            rings.append([bm.verts.new((x, r * math.cos(2.0 * math.pi * k / segs),
                                        r * math.sin(2.0 * math.pi * k / segs))) for k in range(segs)])
    for i in range(len(rings) - 1):
        a, b = rings[i], rings[i + 1]
        for k in range(segs):
            k2 = (k + 1) % segs
            if len(a) == 1 and len(b) == 1:
                continue
            if len(a) == 1:
                f = bm.faces.new((a[0], b[k2], b[k]))
            elif len(b) == 1:
                f = bm.faces.new((a[k], a[k2], b[0]))
            else:
                f = bm.faces.new((a[k], a[k2], b[k2], b[k]))
            f.material_index = mat
            f.smooth = smooth
    if x_sign < 0.0:
        bmesh.ops.reverse_faces(bm, faces=bm.faces[:])
    merge_into(dst, bm)


def cyl(dst, center, radius, depth, axis, mat, segs=18):
    """Capped cylinder along a principal axis ('X', 'Y' or 'Z')."""
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, cap_tris=False, segments=segs, radius1=radius, radius2=radius,
                          depth=depth)
    if axis == 'X':
        m = Matrix.Rotation(math.pi * 0.5, 4, 'Y')
    elif axis == 'Y':
        m = Matrix.Rotation(math.pi * 0.5, 4, 'X')
    else:
        m = Matrix.Identity(4)
    bmesh.ops.transform(bm, matrix=Matrix.Translation(Vector(center)) @ m, verts=bm.verts[:])
    for f in bm.faces:
        f.material_index = mat
        f.smooth = len(f.verts) == 4
    merge_into(dst, bm)


def torus(dst, center, rot, major, minor, mat, segs=24, tsegs=8):
    bm = bmesh.new()
    rings = []
    for i in range(segs):
        a = 2.0 * math.pi * i / segs
        ring = []
        for j in range(tsegs):
            b = 2.0 * math.pi * j / tsegs
            r = major + minor * math.cos(b)
            ring.append(bm.verts.new((r * math.cos(a), r * math.sin(a), minor * math.sin(b))))
        rings.append(ring)
    for i in range(segs):
        for j in range(tsegs):
            f = bm.faces.new((rings[i][j], rings[(i + 1) % segs][j], rings[(i + 1) % segs][(j + 1) % tsegs],
                              rings[i][(j + 1) % tsegs]))
            f.material_index = mat
            f.smooth = True
    bmesh.ops.transform(bm, matrix=Matrix.Translation(Vector(center)) @ rot, verts=bm.verts[:])
    merge_into(dst, bm)

def arc_tube(dst, center, radius, tube, a0, a1, mat, segs=22, tsegs=8):
    """Tube along an arc in the YZ plane (around the X axis through `center`), from angle a0 to a1
    (0 = +Y, 90 degrees = +Z)."""
    bm = bmesh.new()
    rings = []
    for i in range(segs + 1):
        a = a0 + (a1 - a0) * i / segs
        rad = Vector((0.0, math.cos(a), math.sin(a)))
        ring = []
        for j in range(tsegs):
            b = 2.0 * math.pi * j / tsegs
            ring.append(bm.verts.new(Vector(center) + rad * (radius + tube * math.cos(b))
                                     + Vector((tube * math.sin(b), 0.0, 0.0))))
        rings.append(ring)
    for i in range(segs):
        for j in range(tsegs):
            f = bm.faces.new((rings[i][j], rings[i + 1][j], rings[i + 1][(j + 1) % tsegs], rings[i][(j + 1) % tsegs]))
            f.material_index = mat
            f.smooth = True
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    merge_into(dst, bm)
def wedge_fin(dst, center, length, width, height, mat):
    """Shark-fin aerial: a low wedge, highest at the rear (-Y) and tapering to a point at the front."""
    bm = bmesh.new()
    hw, hl = width * 0.5, length * 0.5
    c = Vector(center)
    A = bm.verts.new(c + Vector((-hw, -hl, 0.0)))
    B = bm.verts.new(c + Vector((hw, -hl, 0.0)))
    C = bm.verts.new(c + Vector((hw, hl, 0.0)))
    D = bm.verts.new(c + Vector((-hw, hl, 0.0)))
    E = bm.verts.new(c + Vector((0.0, -hl, height)))
    F = bm.verts.new(c + Vector((0.0, -hl * 0.35, height * 0.8)))
    for vs in ((A, B, E), (A, E, F, D), (B, C, F, E), (C, D, F), (A, D, C, B)):
        f = bm.faces.new(vs)
        f.material_index = mat
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    merge_into(dst, bm)

def build_wheel(spec, name, x, y, side, mats):
    """Wheel centred on its own origin; side = +1 right (outer face +X), -1 left."""
    R = spec["wheel_r"]
    hw = spec["wheel_w"] * 0.5
    rr = spec["rim_r"]
    s = float(side)
    bm = bmesh.new()
    tyre = [
        (rr, -hw + 0.012), (rr + 0.022, -hw), (R - 0.038, -hw), (R - 0.010, -hw + 0.020), (R, -hw + 0.050),
        (R, hw - 0.050), (R - 0.010, hw - 0.020), (R - 0.038, hw), (rr + 0.022, hw), (rr, hw - 0.012),
    ]
    lathe(bm, tyre, 44, TYRE, s)
    # tread grooves
    for gx in (-0.045, 0.0, 0.045):
        lathe(bm, [(R + 0.0005, gx - 0.007), (R - 0.006, gx - 0.004), (R - 0.006, gx + 0.004), (R + 0.0005, gx + 0.007)],
              44, TYRE, s)
    rim = [
        (rr + 0.014, hw - 0.002), (rr + 0.004, hw + 0.002), (rr - 0.012, hw - 0.008), (rr - 0.020, hw - 0.050),
        (rr - 0.028, -hw + 0.040), (rr - 0.028, -hw + 0.012), (rr + 0.004, -hw + 0.012),
    ]
    lathe(bm, rim, 44, RIM, s)
    # spokes
    n = spec.get("spokes", 5)
    twin = spec.get("twin", False)
    x0 = hw - 0.050
    r0, r1 = 0.050, rr - 0.016
    groups = n
    for g in range(groups):
        base = 2.0 * math.pi * g / groups
        for off in ((-0.13, 0.13) if twin else (0.0,)):
            a = base + off
            w0 = 0.034 if twin else 0.060
            w1 = 0.024 if twin else 0.040
            t = 0.022
            sb = bmesh.new()
            vs = []
            for (r, w) in ((r0, w0), (r1, w1)):
                for sy in (-1.0, 1.0):
                    for sx in (-1.0, 1.0):
                        vs.append(sb.verts.new((s * (x0 + sx * t * 0.5), sy * w * 0.5, r)))
            for q in ((0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)):
                f = sb.faces.new([vs[k] for k in q])
                f.material_index = RIM
            bmesh.ops.recalc_face_normals(sb, faces=sb.faces[:])
            bmesh.ops.transform(sb, matrix=Matrix.Rotation(a, 4, 'X'), verts=sb.verts[:])
            merge_into(bm, sb)
    # hub, brake disc, caliper
    lathe(bm, [(0.0, x0 - 0.030), (0.072, x0 - 0.030), (0.072, x0 + 0.004), (0.066, x0 + 0.030), (0.0, x0 + 0.030)],
          20, RIM, s)
    rd = rr * 0.74
    xd = x0 - 0.075
    lathe(bm, [(0.03, xd - 0.012), (rd, xd - 0.012), (rd, xd + 0.012), (0.03, xd + 0.012)], 36, BRAKE, s)
    if spec.get("caliper", False):
        cb = bmesh.new()
        bmesh.ops.create_cube(cb, size=1.0)
        for v in cb.verts:
            v.co.x *= 0.07
            v.co.y *= 0.15
            v.co.z *= 0.085
        for f in cb.faces:
            f.material_index = CALIPER
        bmesh.ops.transform(cb, matrix=Matrix.Translation(Vector((s * (xd + 0.004), 0.0, rd - 0.035)))
                            @ Matrix.Rotation(math.radians(-35.0), 4, 'X'), verts=cb.verts[:])
        merge_into(bm, cb)
    ob = new_object(name, bm, mats)
    ob.location = (x, y, R)
    return ob


def empty(name, loc, parent=None):
    e = bpy.data.objects.new(name, None)
    e.empty_display_size = 0.1
    e.location = loc
    bpy.context.scene.collection.objects.link(e)
    return e
