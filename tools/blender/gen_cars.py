"""Builds the NEON TIDE vehicles:  blender -b --python tools/blender/gen_cars.py -- [ids...] [--no-render]

Writes assets/models/vehicles/<id>.glb and preview renders to .vibe/out/cars/.
"""
import bpy
import bmesh
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import car_lib as cl
from car_lib import (PAINT, GLASS, TRIM, UNDER, PLASTIC, CHROME, HEAD, TAIL, IND, REV, PLATE, INTERIOR, SEAT,
                     PAINT2, LBAR_R, LBAR_B, SIGN, GRILLE, TYRE, RIM, BRAKE, CALIPER, SCREEN, get_mats, interp, tag_y,
                     patch, seam, merge_into, box, cyl, torus, arc_tube, wedge_fin)
from mathutils import Vector, Matrix

SPECS = {}

SPECS["sport"] = dict(
    id="sport", name="Cometa GT", paint=(0.62, 0.03, 0.03),
    wheel_r=0.345, wheel_w=0.27, arch_r=0.405, rim_r=0.235, spokes=5, twin=True, caliper=True,
    wheel_y=[1.38, -1.33],
    profile=[
        ("tail_tip", -2.24, 0.80, 0.76, 0.36, 0.74, 0.60),
        ("tail", -2.12, 0.93, 0.88, 0.28, 0.90, 0.74),
        ("deck", -1.62, 0.99, 0.93, 0.19, 0.97, 0.78),
        ("roof_rear", -0.72, 1.19, 0.92, 0.18, 0.975, 0.63),
        ("roof_mid", -0.10, 1.235, 0.90, 0.18, 0.975, 0.64),
        ("roof_front", 0.42, 1.20, 0.87, 0.18, 0.97, 0.62),
        ("cowl", 1.12, 0.86, 0.82, 0.18, 0.96, 0.78),
        ("hood", 1.72, 0.76, 0.72, 0.19, 0.94, 0.76),
        ("nose", 2.10, 0.62, 0.58, 0.24, 0.88, 0.70),
        ("nose_tip", 2.24, 0.50, 0.47, 0.30, 0.72, 0.58),
    ],
    side_glass=[(-0.66, 0.88)], doors=[0.78, -0.70],
    head=[dict(x=0.60, z=0.535, hw=0.16, hh=0.034, n=3.0)],
    tail=[dict(x=0.62, z=0.80, hw=0.21, hh=0.032, n=3.5)],
    grille=[dict(x=0.0, z=0.36, hw=0.46, hh=0.055, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.34, hw=0.52, hh=0.05, n=5.0)],
    plate_rear=(0.60, 0.24, 0.05),
    handles=[dict(y=-0.38, z=0.80, hw=0.075, hh=0.014)],
    mirrors=dict(y=0.98, z=0.90, out=0.085),
    exhaust=[(0.36, 0.30)], spoiler=dict(y=-2.02, z=1.10, w=1.62, chord=0.26),
    seat_y=-0.18, rear_seat=False,
    fog=(0.60, 0.40, 0.034), trunk=True,
)

SPECS["sedan"] = dict(
    id="sedan", name="Brisa", paint=(0.10, 0.22, 0.42),
    wheel_r=0.33, wheel_w=0.225, arch_r=0.39, rim_r=0.215, spokes=6,
    wheel_y=[1.45, -1.35],
    profile=[
        ("tail_tip", -2.375, 0.92, 0.88, 0.38, 0.74, 0.60),
        ("tail", -2.27, 1.02, 0.96, 0.30, 0.86, 0.70),
        ("deck", -1.78, 1.06, 1.00, 0.22, 0.91, 0.76),
        ("roof_rear", -1.02, 1.40, 0.99, 0.20, 0.92, 0.62),
        ("roof_mid", -0.25, 1.45, 0.97, 0.20, 0.92, 0.63),
        ("roof_front", 0.42, 1.41, 0.95, 0.20, 0.92, 0.61),
        ("cowl", 1.10, 1.02, 0.97, 0.20, 0.91, 0.76),
        ("hood", 1.75, 0.90, 0.85, 0.21, 0.90, 0.74),
        ("nose", 2.24, 0.76, 0.71, 0.26, 0.84, 0.68),
        ("nose_tip", 2.375, 0.62, 0.58, 0.32, 0.70, 0.56),
    ],
    side_glass=[(-0.98, -0.14), (-0.04, 0.86)], doors=[0.80, -0.09, -1.02],
    head=[dict(x=0.60, z=0.69, hw=0.17, hh=0.045, n=3.0)],
    tail=[dict(x=0.60, z=0.90, hw=0.20, hh=0.04, n=3.5)],
    grille=[dict(x=0.0, z=0.60, hw=0.40, hh=0.04, n=6.0, mat=GRILLE), dict(x=0.0, z=0.40, hw=0.52, hh=0.05, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.38, hw=0.56, hh=0.05, n=5.0)],
    plate_rear=(0.66, 0.26, 0.055), plate_front=(0.52, 0.26, 0.055),
    handles=[dict(y=0.02, z=0.86, hw=0.075, hh=0.014), dict(y=-0.90, z=0.88, hw=0.075, hh=0.014)],
    mirrors=dict(y=0.95, z=1.02, out=0.08),
    exhaust=[(0.45, 0.30)],
    seat_y=-0.12, rear_seat=True,
    fog=(0.63, 0.43, 0.040), trunk=True, beltline=True, sunroof=True,
)

SPECS["hatch"] = dict(
    id="hatch", name="Viento", paint=(0.85, 0.42, 0.06),
    wheel_r=0.315, wheel_w=0.21, arch_r=0.375, rim_r=0.20, spokes=5,
    wheel_y=[1.28, -1.22],
    profile=[
        ("tail_tip", -2.05, 0.95, 0.90, 0.38, 0.70, 0.58),
        ("tail", -1.98, 1.20, 0.96, 0.30, 0.82, 0.66),
        ("deck", -1.80, 1.40, 0.98, 0.24, 0.88, 0.66),
        ("roof_rear", -1.40, 1.45, 0.98, 0.22, 0.89, 0.62),
        ("roof_mid", -0.30, 1.46, 0.96, 0.22, 0.89, 0.63),
        ("roof_front", 0.35, 1.42, 0.94, 0.22, 0.89, 0.61),
        ("cowl", 1.00, 1.02, 0.97, 0.22, 0.88, 0.74),
        ("hood", 1.55, 0.90, 0.86, 0.23, 0.87, 0.72),
        ("nose", 1.95, 0.76, 0.72, 0.28, 0.80, 0.66),
        ("nose_tip", 2.05, 0.62, 0.60, 0.34, 0.66, 0.54),
    ],
    side_glass=[(-1.62, -0.22), (-0.12, 0.80)], doors=[0.74, -0.17, -1.10],
    head=[dict(x=0.56, z=0.69, hw=0.16, hh=0.045, n=3.0)],
    tail=[dict(x=0.58, z=0.92, hw=0.17, hh=0.05, n=3.5)],
    grille=[dict(x=0.0, z=0.58, hw=0.36, hh=0.035, n=6.0, mat=GRILLE), dict(x=0.0, z=0.40, hw=0.48, hh=0.05, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.38, hw=0.50, hh=0.05, n=5.0)],
    plate_rear=(0.66, 0.26, 0.055), plate_front=(0.52, 0.26, 0.055),
    handles=[dict(y=-0.06, z=0.86, hw=0.07, hh=0.014), dict(y=-1.00, z=0.88, hw=0.07, hh=0.014)],
    mirrors=dict(y=0.86, z=1.02, out=0.08),
    exhaust=[(0.40, 0.30)],
    seat_y=-0.10, rear_seat=True,
    fog=(0.58, 0.43, 0.038), sunroof=True,
)

SPECS["suv"] = dict(
    id="suv", name="Sierra", paint=(0.06, 0.07, 0.08),
    wheel_r=0.38, wheel_w=0.26, arch_r=0.445, rim_r=0.24, spokes=6,
    wheel_y=[1.45, -1.40],
    profile=[
        ("tail_tip", -2.42, 1.00, 0.96, 0.50, 0.80, 0.66),
        ("tail", -2.36, 1.14, 1.08, 0.42, 0.92, 0.74),
        ("deck", -2.28, 1.66, 1.10, 0.34, 0.965, 0.74),
        ("roof_rear", -1.90, 1.75, 1.10, 0.30, 0.975, 0.70),
        ("roof_mid", -0.40, 1.78, 1.08, 0.30, 0.975, 0.71),
        ("roof_front", 0.50, 1.73, 1.06, 0.30, 0.975, 0.69),
        ("cowl", 1.18, 1.22, 1.14, 0.30, 0.965, 0.80),
        ("hood", 1.80, 1.10, 1.03, 0.31, 0.95, 0.78),
        ("nose", 2.28, 0.98, 0.92, 0.36, 0.90, 0.72),
        ("nose_tip", 2.42, 0.84, 0.80, 0.44, 0.76, 0.60),
    ],
    side_glass=[(-2.20, -0.20), (-0.10, 0.92)], doors=[0.86, -0.15, -1.10],
    head=[dict(x=0.64, z=0.92, hw=0.17, hh=0.05, n=3.0)],
    tail=[dict(x=0.70, z=1.04, hw=0.10, hh=0.13, n=3.5)],
    grille=[dict(x=0.0, z=0.78, hw=0.42, hh=0.07, n=6.0, mat=GRILLE), dict(x=0.0, z=0.52, hw=0.55, hh=0.055, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.50, hw=0.60, hh=0.06, n=5.0)],
    plate_rear=(0.74, 0.26, 0.055), plate_front=(0.62, 0.26, 0.055),
    handles=[dict(y=0.02, z=0.98, hw=0.08, hh=0.015), dict(y=-1.00, z=1.00, hw=0.08, hh=0.015)],
    mirrors=dict(y=1.02, z=1.20, out=0.09),
    exhaust=[(0.50, 0.36)], roof_rails=(-1.75, 0.40, 1.80, 0.60),
    seat_y=-0.05, rear_seat=True,
    fog=(0.68, 0.55, 0.045), beltline=True, sunroof=True, flares=True,
)

SPECS["pickup"] = dict(
    id="pickup", name="Ranchero", paint=(0.30, 0.10, 0.05),
    wheel_r=0.40, wheel_w=0.27, arch_r=0.47, rim_r=0.24, spokes=8,
    wheel_y=[1.70, -1.65],
    profile=[
        ("tail_tip", -2.675, 1.02, 1.00, 0.50, 0.84, 0.70),
        ("tail", -2.60, 1.08, 1.06, 0.42, 0.95, 0.80),
        ("deck", -0.85, 1.04, 1.10, 0.34, 0.98, 0.82),
        ("roof_rear", -0.70, 1.74, 1.10, 0.34, 0.98, 0.72),
        ("roof_mid", 0.05, 1.80, 1.10, 0.34, 0.98, 0.72),
        ("roof_front", 0.75, 1.76, 1.08, 0.34, 0.98, 0.70),
        ("cowl", 1.35, 1.26, 1.18, 0.34, 0.97, 0.82),
        ("hood", 2.00, 1.14, 1.08, 0.35, 0.96, 0.80),
        ("nose", 2.52, 1.02, 0.97, 0.40, 0.92, 0.74),
        ("nose_tip", 2.675, 0.88, 0.84, 0.48, 0.78, 0.62),
    ],
    side_glass=[(-0.66, 1.00)], doors=[1.06, -0.74],
    head=[dict(x=0.66, z=0.94, hw=0.17, hh=0.055, n=3.0)],
    tail=[dict(x=0.74, z=0.94, hw=0.08, hh=0.13, n=3.5)],
    grille=[dict(x=0.0, z=0.80, hw=0.48, hh=0.085, n=6.0, mat=GRILLE), dict(x=0.0, z=0.52, hw=0.55, hh=0.055, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.52, hw=0.60, hh=0.06, n=5.0)],
    plate_rear=(0.72, 0.26, 0.055), plate_front=(0.64, 0.26, 0.055),
    handles=[dict(y=0.05, z=1.00, hw=0.08, hh=0.015)],
    mirrors=dict(y=1.20, z=1.24, out=0.10),
    exhaust=[(0.55, 0.38)],
    seat_y=0.15, rear_seat=False,
    fog=(0.70, 0.55, 0.045), flares=True,
)

SPECS["van"] = dict(
    id="van", name="Cargo", paint=(0.86, 0.86, 0.84), rear_glass=False,
    wheel_r=0.35, wheel_w=0.225, arch_r=0.41, rim_r=0.20, spokes=8,
    wheel_y=[1.55, -1.45],
    profile=[
        ("tail_tip", -2.50, 1.30, 1.26, 0.50, 0.86, 0.74),
        ("tail", -2.44, 2.02, 1.30, 0.42, 0.95, 0.80),
        ("deck", -2.30, 2.10, 1.30, 0.32, 0.975, 0.82),
        ("roof_rear", -1.90, 2.14, 1.30, 0.30, 0.98, 0.83),
        ("roof_mid", -0.30, 2.15, 1.30, 0.30, 0.98, 0.83),
        ("roof_front", 0.95, 2.10, 1.28, 0.30, 0.98, 0.80),
        ("cowl", 1.60, 1.42, 1.30, 0.30, 0.97, 0.84),
        ("hood", 2.05, 1.20, 1.12, 0.31, 0.95, 0.80),
        ("nose", 2.40, 1.02, 0.96, 0.36, 0.90, 0.72),
        ("nose_tip", 2.50, 0.86, 0.82, 0.44, 0.76, 0.60),
    ],
    side_glass=[(0.10, 1.32)], doors=[1.42, 0.02],
    head=[dict(x=0.66, z=0.92, hw=0.16, hh=0.055, n=3.0)],
    tail=[dict(x=0.80, z=1.10, hw=0.06, hh=0.24, n=3.5)],
    grille=[dict(x=0.0, z=0.78, hw=0.40, hh=0.065, n=6.0, mat=GRILLE), dict(x=0.0, z=0.52, hw=0.55, hh=0.055, n=5.0, mat=GRILLE)],
    rear_trim=[dict(x=0.0, z=0.50, hw=0.60, hh=0.06, n=5.0)],
    plate_rear=(0.72, 0.26, 0.055), plate_front=(0.64, 0.26, 0.055),
    handles=[dict(y=0.22, z=1.12, hw=0.08, hh=0.015)],
    mirrors=dict(y=1.45, z=1.36, out=0.12),
    exhaust=[(0.50, 0.36)],
    seat_y=0.45, rear_seat=False,
    fog=(0.68, 0.55, 0.042), fin=False,
)

_taxi = dict(SPECS["sedan"])
_taxi.update(id="taxi", name="Taxi", paint=(0.92, 0.66, 0.04), taxi_sign=(-0.25, 1.45), sunroof=False)
SPECS["taxi"] = _taxi

_police = dict(SPECS["sedan"])
_police.update(id="police", name="Police", paint=(0.015, 0.015, 0.02), paint2=(0.88, 0.88, 0.88),
               two_tone=(-1.02, 0.80), lightbar=(-0.25, 1.45), sunroof=False)
SPECS["police"] = _police


def build_car(spec):
    mats = get_mats(spec.get("paint", (0.6, 0.6, 0.6)), spec.get("paint2", (0.9, 0.9, 0.9)))
    body, bm, bvh = cl.build_body(spec, mats)
    prof = spec["profile"]
    nose_y = prof[-1][1]
    tail_y = prof[0][1]

    # inner shell: the cabin must not be see-through when the glass is transparent
    inner = bm.copy()
    bmesh.ops.delete(inner, geom=[f for f in inner.faces if f.material_index == GLASS], context='FACES')
    keep_y0, keep_y1 = tag_y(spec, "deck") - 0.25, tag_y(spec, "cowl") + 0.30
    bmesh.ops.delete(inner, geom=[f for f in inner.faces if not (keep_y0 < f.calc_center_median().y < keep_y1)],
                     context='FACES')
    for f in inner.faces:
        f.material_index = INTERIOR
    inner.normal_update()
    for v in inner.verts:
        v.co -= v.normal * 0.012
    bmesh.ops.reverse_faces(inner, faces=inner.faces[:])
    merge_into(bm, inner)

    det = bmesh.new()

    def add_patch(p, ray, mat, grow=0.0, offset=0.004, up=(0, 0, 1)):
        cy = p.get("y", nose_y + 1.0 if ray[1] < 0 else tail_y - 1.0)
        for sx in ((1.0, -1.0) if p.get("x", 0.0) != 0.0 else (1.0,)):
            b = patch(bvh, (sx * p.get("x", 0.0), cy, p["z"]), ray, up, p["hw"] + grow, p["hh"] + grow,
                      n=p.get("n", 4.0), offset=offset, mat=mat)
            if b is not None:
                merge_into(det, b)

    def top_patch(x, y, hw, hh, mat, n=4.0, offset=0.004, grow=0.0):
        add_patch(dict(x=x, y=y, z=3.0, hw=hw, hh=hh, n=n), (0, 0, -1), mat, grow=grow, offset=offset, up=(0, 1, 0))

    def side_patch(sx, y, z, hw, hh, mat, n=3.0, offset=0.004, grow=0.0):
        b = patch(bvh, (sx * 1.5, y, z), (-sx, 0, 0), (0, 0, 1), hw + grow, hh + grow, n=n, offset=offset, mat=mat)
        if b is not None:
            merge_into(det, b)

    def seam_at(pts, ray, width=0.008, mat=UNDER, closed=False):
        b = seam(bvh, pts, ray, width=width, offset=0.0025, mat=mat, closed=closed)
        if b is not None:
            merge_into(det, b)

    for p in spec.get("head", []):
        add_patch(p, (0, -1, 0), PLASTIC, grow=0.018, offset=0.003)
        add_patch(p, (0, -1, 0), CHROME, grow=0.007, offset=0.0045)
        add_patch(p, (0, -1, 0), HEAD, offset=0.007)
        # a projector lens in the inboard half and an indicator strip under the lamp
        pr = min(p["hh"] * 0.85, 0.036)
        add_patch(dict(x=p["x"] - p["hw"] * 0.42, z=p["z"], hw=pr, hh=pr, n=2.0), (0, -1, 0), PLASTIC, offset=0.0085)
        add_patch(dict(x=p["x"] - p["hw"] * 0.42, z=p["z"], hw=pr * 0.62, hh=pr * 0.62, n=2.0), (0, -1, 0), CHROME, offset=0.0095)
        add_patch(dict(x=p["x"], z=p["z"] - p["hh"] - 0.030, hw=p["hw"] * 0.75, hh=0.008, n=6.0), (0, -1, 0), IND, offset=0.004)
    if spec.get("fog"):
        fx, fz, fr = spec["fog"]
        add_patch(dict(x=fx, z=fz, hw=fr, hh=fr, n=2.0), (0, -1, 0), PLASTIC, grow=0.012, offset=0.003)
        add_patch(dict(x=fx, z=fz, hw=fr, hh=fr, n=2.0), (0, -1, 0), REV, offset=0.006)
    for p in spec.get("tail", []):
        add_patch(p, (0, 1, 0), PLASTIC, grow=0.016, offset=0.003)
        add_patch(p, (0, 1, 0), TAIL, offset=0.007)
        if p["hh"] > p["hw"]:
            # upright cluster: reverse lamp at the bottom, indicator at the top
            add_patch(dict(x=p["x"], z=p["z"] - p["hh"] * 0.55, hw=p["hw"] * 0.7, hh=p["hh"] * 0.22, n=5.0), (0, 1, 0), REV, offset=0.009)
            add_patch(dict(x=p["x"], z=p["z"] + p["hh"] * 0.55, hw=p["hw"] * 0.7, hh=p["hh"] * 0.22, n=5.0), (0, 1, 0), IND, offset=0.009)
        else:
            # wide cluster: reverse lamp inboard, indicator outboard, a bright strip between the lamps
            add_patch(dict(x=p["x"] - p["hw"] * 0.55, z=p["z"], hw=p["hw"] * 0.26, hh=p["hh"] * 0.5, n=5.0), (0, 1, 0), REV, offset=0.009)
            add_patch(dict(x=p["x"] + p["hw"] * 0.55, z=p["z"], hw=p["hw"] * 0.26, hh=p["hh"] * 0.5, n=5.0), (0, 1, 0), IND, offset=0.009)
            add_patch(dict(x=0.0, z=p["z"], hw=p["x"] - p["hw"] - 0.035, hh=0.010, n=8.0), (0, 1, 0), CHROME, offset=0.004)
    if spec.get("rear_glass", True):
        # high-mounted brake light at the top of the rear window
        z3 = interp(prof, tag_y(spec, "roof_rear"))[0] - 0.07
        add_patch(dict(x=0.0, z=z3, hw=0.19, hh=0.009, n=8.0), (0, 1, 0), TAIL, offset=0.006)
    grilles = spec.get("grille", [])
    for gi, p in enumerate(grilles):
        upper = gi == 0 and len(grilles) > 1
        add_patch(p, (0, -1, 0), CHROME if upper else PLASTIC, grow=0.013, offset=0.002)
        add_patch(p, (0, -1, 0), GRILLE, offset=0.004)
        bars = max(2, int(round(2.0 * p["hh"] / 0.026)))
        for k in range(bars):
            zc = p["z"] - p["hh"] + (k + 0.5) * (2.0 * p["hh"] / bars)
            add_patch(dict(x=0.0, z=zc, hw=p["hw"] - 0.03, hh=0.0035, n=10.0), (0, -1, 0), CHROME if upper else PLASTIC, offset=0.0065)
    for p in spec.get("rear_trim", []):
        add_patch(p, (0, 1, 0), PLASTIC)
    for key, ray in (("plate_rear", (0, 1, 0)), ("plate_front", (0, -1, 0))):
        if spec.get(key):
            z, hw, hh = spec[key]
            add_patch(dict(x=0.0, z=z, hw=hw, hh=hh, n=8.0), ray, PLASTIC, grow=0.012, offset=0.002)
            add_patch(dict(x=0.0, z=z, hw=hw, hh=hh, n=8.0), ray, PLATE, offset=0.004)
    for p in spec.get("handles", []):
        for sx in (1.0, -1.0):
            b = patch(bvh, (sx * 1.5, p["y"], p["z"]), (-sx, 0, 0), (0, 0, 1), p["hw"], p["hh"], n=4.0,
                      offset=0.006, mat=p.get("mat", CHROME))
            if b is not None:
                merge_into(det, b)

    # panel gaps: bonnet and boot shut lines, fuel flap, bright strip under the side windows
    cowl_y, hood_y, nose_st = tag_y(spec, "cowl"), tag_y(spec, "hood"), tag_y(spec, "nose")
    x0, x1, x2 = interp(prof, cowl_y)[4] - 0.075, interp(prof, hood_y)[4] - 0.075, interp(prof, nose_st)[4] - 0.10
    y0, y1 = cowl_y + 0.045, nose_st - 0.16
    seam_at([(-x0, y0, 3.0), (-x1, hood_y, 3.0), (-x2, y1, 3.0), (x2, y1, 3.0), (x1, hood_y, 3.0), (x0, y0, 3.0)],
            (0, 0, -1), width=0.009)
    if spec.get("trunk"):
        deck_y, tail_st = tag_y(spec, "deck"), tag_y(spec, "tail")
        xa, xb = interp(prof, deck_y)[4] - 0.075, interp(prof, tail_st)[4] - 0.085
        ya, yb = deck_y - 0.05, tail_st + 0.10
        seam_at([(-xa, ya, 3.0), (-xb, yb, 3.0), (xb, yb, 3.0), (xa, ya, 3.0)], (0, 0, -1), width=0.009)
    zs_r = interp(prof, spec["wheel_y"][1])[1]
    cy, cz, hy, hz, c = spec["wheel_y"][1] + 0.06, zs_r - 0.105, 0.075, 0.055, 0.02
    flap = [(cy - hy + c, cz - hz), (cy + hy - c, cz - hz), (cy + hy, cz - hz + c), (cy + hy, cz + hz - c),
            (cy + hy - c, cz + hz), (cy - hy + c, cz + hz), (cy - hy, cz + hz - c), (cy - hy, cz - hz + c)]
    seam_at([(-1.5, y, z) for (y, z) in flap], (1, 0, 0), width=0.007, closed=True)
    if spec.get("beltline"):
        for (a, b) in spec.get("side_glass", []):
            n = max(2, int((b - a) / 0.12))
            pts = [(a + (b - a) * k / n, interp(prof, a + (b - a) * k / n)[1] - 0.016) for k in range(n + 1)]
            for sx in (1.0, -1.0):
                seam_at([(sx * 1.5, y, z) for (y, z) in pts], (-sx, 0, 0), width=0.014, mat=CHROME)
    # repeaters on the front wings
    yi = spec["wheel_y"][0] - spec["arch_r"] - 0.11
    for sx in (1.0, -1.0):
        side_patch(sx, yi, interp(prof, yi)[1] - 0.075, 0.034, 0.011, IND)

    # wipers, roof fin, sunroof
    rf_y = tag_y(spec, "roof_front")
    zc_, zr_ = interp(prof, cowl_y)[0], interp(prof, rf_y)[0]
    ang = math.atan2(zr_ - zc_, cowl_y - rf_y)
    for sx in (1.0, -1.0):
        d = 0.085
        box(det, (sx * 0.30, cowl_y - d, zc_ + d * math.tan(ang) + 0.014), (0.50, 0.024, 0.016), PLASTIC, smooth=False,
            rot=Matrix.Rotation(-ang, 4, 'X'))
    if spec.get("fin", True):
        rr_y = tag_y(spec, "roof_rear") + 0.20
        wedge_fin(det, (0.0, rr_y, interp(prof, rr_y)[0] - 0.004), 0.15, 0.045, 0.05, PAINT)
    if spec.get("sunroof"):
        rm_y = tag_y(spec, "roof_mid") - 0.02
        wr = interp(prof, rm_y)[4] * 0.56
        top_patch(0.0, rm_y, wr, 0.30, PLASTIC, n=6.0, offset=0.003, grow=0.02)
        top_patch(0.0, rm_y, wr, 0.30, GLASS, n=6.0, offset=0.006)
    # wheel-arch flares
    if spec.get("flares"):
        for yw in spec["wheel_y"]:
            w = interp(prof, yw)[3]
            rad = spec["arch_r"] + 0.012
            # the arc ends where it meets the sill line, so no stub hangs below the body
            a0 = math.asin(max(-1.0, min(1.0, (interp(prof, yw)[2] - spec["wheel_r"]) / rad)))
            for sx in (1.0, -1.0):
                arc_tube(det, (sx * (w - 0.022), yw, spec["wheel_r"]), rad, 0.03, a0, math.pi - a0, PLASTIC)
    # door cut lines
    ymid = 0.5 * (spec["wheel_y"][0] + spec["wheel_y"][1])
    zt_, zs_, zb_, w_, _ = interp(prof, ymid)
    for y in spec.get("doors", []):
        zt2, zs2, zb2, _w2, _ = interp(prof, y)
        for sx in (1.0, -1.0):
            b = patch(bvh, (sx * 1.5, y, 0.5 * (zb2 + zs2)), (-sx, 0, 0), (0, 0, 1), 0.0045, 0.5 * (zs2 - zb2) - 0.03,
                      n=6.0, offset=0.0025, mat=UNDER)
            if b is not None:
                merge_into(det, b)

    # mirrors
    if spec.get("mirrors"):
        m = spec["mirrors"]
        w = interp(prof, m["y"])[3]
        for sx in (1.0, -1.0):
            box(det, (sx * (w + m["out"]), m["y"], m["z"]), (0.17, 0.085, 0.10), PAINT, bevel=0.03)
            box(det, (sx * (w + 0.02), m["y"] + 0.01, m["z"] - 0.03), (0.10, 0.05, 0.035), PLASTIC, smooth=False)

    # exhaust tips
    for (x, z) in spec.get("exhaust", []):
        for sx in ((1.0, -1.0) if x != 0.0 else (1.0,)):
            cyl(det, (sx * x, tail_y + 0.03, z), 0.038, 0.14, 'Y', CHROME)
            cyl(det, (sx * x, tail_y - 0.035, z), 0.030, 0.02, 'Y', UNDER)

    # front lip and side skirts
    nw = prof[-1][5]
    box(det, (0.0, nose_y - 0.13, prof[-1][4] - 0.012), (2.0 * nw * 0.93, 0.20, 0.045), PLASTIC, bevel=0.012, smooth=False)
    sk0 = spec["wheel_y"][1] + spec["arch_r"] + 0.05
    sk1 = spec["wheel_y"][0] - spec["arch_r"] - 0.05
    for sx in (1.0, -1.0):
        box(det, (sx * (w_ - 0.045), 0.5 * (sk0 + sk1), zb_ - 0.012), (0.075, sk1 - sk0, 0.06), PLASTIC, bevel=0.012,
            smooth=False)

    # spoiler
    if spec.get("spoiler"):
        s = spec["spoiler"]
        box(det, (0.0, s["y"], s["z"]), (s["w"], s["chord"], 0.028), PAINT, bevel=0.008, smooth=False,
            rot=Matrix.Rotation(math.radians(-8.0), 4, 'X'))
        for sx in (1.0, -1.0):
            box(det, (sx * s["w"] * 0.30, s["y"] + 0.02, s["z"] - 0.085), (0.03, 0.12, 0.16), PLASTIC, smooth=False)
        for sx in (1.0, -1.0):
            box(det, (sx * s["w"] * 0.5, s["y"], s["z"] + 0.02), (0.02, s["chord"] * 1.05, 0.10), PAINT, smooth=False)

    # roof extras
    if spec.get("lightbar"):
        y, z = spec["lightbar"]
        box(det, (0.0, y, z + 0.035), (1.16, 0.24, 0.05), PLASTIC, smooth=False)
        box(det, (-0.31, y, z + 0.085), (0.50, 0.20, 0.075), LBAR_R, bevel=0.015, smooth=False)
        box(det, (0.31, y, z + 0.085), (0.50, 0.20, 0.075), LBAR_B, bevel=0.015, smooth=False)
    if spec.get("taxi_sign"):
        y, z = spec["taxi_sign"]
        box(det, (0.0, y, z + 0.06), (0.42, 0.15, 0.12), SIGN, bevel=0.02, smooth=False)
    if spec.get("roof_rails"):
        y0, y1, z, x = spec["roof_rails"]
        for sx in (1.0, -1.0):
            box(det, (sx * x, 0.5 * (y0 + y1), z + 0.035), (0.04, y1 - y0, 0.03), PLASTIC, bevel=0.01, smooth=False)
            for yy in (y0 + 0.1, 0.5 * (y0 + y1), y1 - 0.1):
                box(det, (sx * x, yy, z + 0.012), (0.035, 0.08, 0.03), PLASTIC, smooth=False)

    # interior
    sy = spec.get("seat_y", -0.1)
    zf = interp(prof, sy)[2]
    cowl_y = tag_y(spec, "cowl")
    zc = interp(prof, cowl_y)[1]
    for sx in (1.0, -1.0):
        box(det, (sx * 0.37, sy, zf + 0.20), (0.50, 0.50, 0.14), SEAT, bevel=0.04)
        box(det, (sx * 0.37, sy - 0.27, zf + 0.52), (0.48, 0.13, 0.62), SEAT, bevel=0.04,
            rot=Matrix.Rotation(math.radians(-14.0), 4, 'X'))
        box(det, (sx * 0.37, sy - 0.34, zf + 0.90), (0.26, 0.10, 0.17), SEAT, bevel=0.03)
    if spec.get("rear_seat"):
        ry = sy - 0.85
        box(det, (0.0, ry, zf + 0.20), (1.30, 0.48, 0.14), SEAT, bevel=0.04)
        box(det, (0.0, ry - 0.26, zf + 0.50), (1.30, 0.13, 0.58), SEAT, bevel=0.04,
            rot=Matrix.Rotation(math.radians(-14.0), 4, 'X'))
    box(det, (0.0, cowl_y - 0.22, zc - 0.10), (1.60, 0.42, 0.20), INTERIOR, bevel=0.04)
    box(det, (0.0, sy + 0.25, zf + 0.18), (0.22, 0.60, 0.16), INTERIOR, bevel=0.03)
    box(det, (0.0, cowl_y - 0.435, zc + 0.035), (0.22, 0.012, 0.11), SCREEN, smooth=False,
        rot=Matrix.Rotation(math.radians(-12.0), 4, 'X'))
    torus(det, (-0.37, sy + 0.44, zc - 0.02), Matrix.Rotation(math.radians(68.0), 4, 'X'), 0.17, 0.016, INTERIOR)
    cyl(det, (-0.37, sy + 0.50, zc - 0.04), 0.025, 0.22, 'Y', INTERIOR, segs=8)

    # brake calipers stay with the body
    if spec.get("caliper", False):
        rd = spec["rim_r"] * 0.74
        for yw in spec["wheel_y"]:
            w = interp(prof, yw)[3]
            x = w - 0.06 - spec["wheel_w"] * 0.5
            for sx in (1.0, -1.0):
                box(det, (sx * x, yw + 0.02, spec["wheel_r"] + rd - 0.05), (0.07, 0.15, 0.085), CALIPER, smooth=False)

    merge_into(bm, det)
    bm.to_mesh(body.data)
    bm.free()

    objs = [body]
    for i, yw in enumerate(spec["wheel_y"]):
        w = interp(prof, yw)[3]
        x = w - 0.06 - spec["wheel_w"] * 0.5 - 0.015
        front = i == 0
        for sx, tag in ((-1.0, "l"), (1.0, "r")):
            nm = "wheel_%s%s" % ("f" if front else "r", tag)
            objs.append(cl.build_wheel(spec, nm, sx * x, yw, 1 if sx > 0 else -1, mats))
    for nm, loc in (("seat_driver", (-0.37, sy, zf + 0.28)), ("seat_passenger", (0.37, sy, zf + 0.28)),
                    ("door_driver", (-1.35, sy + 0.1, 0.0)), ("door_passenger", (1.35, sy + 0.1, 0.0)),
                    ("exhaust", (0.0, tail_y, 0.32)), ("light_head", (0.0, nose_y, 0.55)),
                    ("light_tail", (0.0, tail_y, 0.75))):
        objs.append(cl.empty(nm, loc))
    return objs


def setup_preview():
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
    sky.sun_elevation = math.radians(40.0)
    sky.sun_rotation = math.radians(32.0)
    nt.links.new(sky.outputs[0], nt.nodes['Background'].inputs[0])
    nt.nodes['Background'].inputs[1].default_value = 0.07
    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=1, y_segments=1, size=60.0)
    g = cl.new_object("ground", bm, [])
    gm = bpy.data.materials.new("ground")
    gm.use_nodes = True
    b = gm.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.22, 0.22, 0.23, 1.0)
    b.inputs["Roughness"].default_value = 0.55
    g.data.materials.append(gm)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    s.collection.objects.link(cam)
    s.camera = cam
    return cam


def render_views(cam, out_dir, cid):
    s = bpy.context.scene
    views = [
        ("front34", (-4.3, 6.1, 2.1), (0.0, 0.1, 0.55), 50),
        ("side", (-9.5, 0.0, 1.25), (0.0, 0.0, 0.6), 70),
        ("rear34", (4.4, -6.3, 2.3), (0.0, -0.1, 0.55), 50),
        ("front", (0.0, 9.0, 1.2), (0.0, 0.0, 0.6), 70),
    ]
    paths = []
    for name, pos, tgt, lens in views:
        cam.data.lens = lens
        cam.location = pos
        d = Vector(tgt) - Vector(pos)
        cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
        p = os.path.join(out_dir, "%s_%s.png" % (cid, name))
        s.render.filepath = p
        bpy.ops.render.render(write_still=True)
        paths.append(p)
    return paths


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    render = "--no-render" not in argv
    ids = [a for a in argv if not a.startswith("--")] or list(SPECS.keys())
    out_models = os.path.join(ROOT, "assets", "models", "vehicles")
    out_prev = os.path.join(ROOT, ".vibe", "out", "cars")
    os.makedirs(out_models, exist_ok=True)
    os.makedirs(out_prev, exist_ok=True)
    for cid in ids:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        cl._MATS.clear()
        spec = SPECS[cid]
        objs = build_car(spec)
        tris = 0
        for o in objs:
            if o.type == 'MESH':
                o.data.calc_loop_triangles()
                tris += len(o.data.loop_triangles)
        if render:
            cam = setup_preview()
            render_views(cam, out_prev, cid)
            for o in list(bpy.context.scene.objects):
                if o not in objs:
                    bpy.data.objects.remove(o)
        for o in bpy.context.scene.objects:
            o.select_set(o in objs)
        path = os.path.join(out_models, cid + ".glb")
        bpy.ops.export_scene.gltf(filepath=path, export_format='GLB', use_selection=True, export_yup=True,
                                  export_apply=False, export_materials='EXPORT', export_normals=True,
                                  export_cameras=False, export_lights=False, export_animations=False)
        print("CAR %s tris=%d size=%.0f kB -> %s" % (cid, tris, os.path.getsize(path) / 1024.0, path))


if __name__ == "__main__":
    main()
