"""Ground decals for the marina promenade (run with the texture venv).

    python3 tools/gen_plaza_textures.py

Writes assets/textures/props/plaza_mosaic.png (a round paved court for the fountain) and
assets/textures/props/lawn.png (grass with a soft edge for the cinema lawn).
"""
import math
import os

import numpy as np
from PIL import Image, ImageFilter

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
OUT = os.path.join(ROOT, "assets", "textures", "props")
N = 1024
TAU = math.pi * 2.0

COLS = {
    "terra": (0.66, 0.34, 0.24), "cream": (0.84, 0.78, 0.66), "teal": (0.20, 0.46, 0.48),
    "slate": (0.27, 0.29, 0.32), "sand": (0.76, 0.65, 0.48), "coral": (0.84, 0.42, 0.33),
}


def mosaic():
    yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
    c = (N - 1) / 2.0
    dx, dy = (xx - c) / (N / 2.0), (yy - c) / (N / 2.0)
    r = np.sqrt(dx * dx + dy * dy)
    ang = np.arctan2(dy, dx) + math.pi            # 0..TAU
    rgb = np.zeros((N, N, 3), np.float32)
    grout = np.zeros((N, N), np.float32)
    # (r0, r1, colour, tiles around, rows)
    bands = [(0.00, 0.22, "slate", 12, 4), (0.22, 0.29, "cream", 40, 1), (0.29, 0.52, "sand", 48, 3),
             (0.52, 0.58, "teal", 64, 1), (0.58, 0.76, "cream", 96, 3), (0.76, 0.82, "terra", 112, 1),
             (0.82, 0.95, "slate", 144, 2), (0.95, 1.00, "cream", 0, 1)]
    for bi, (r0, r1, name, tiles, rows) in enumerate(bands):
        m = (r >= r0) & (r < r1)
        if not m.any():
            continue
        col = np.array(COLS[name], np.float32)
        fr = np.clip((r - r0) / (r1 - r0), 0.0, 0.9999) * rows
        j = np.floor(fr)
        if tiles > 0:
            fa = ang / (TAU / tiles)
            k = np.floor(fa)
            edge = np.minimum(np.minimum(fa - k, 1.0 - (fa - k)) * (TAU / tiles) * r,
                              np.minimum(fr - j, 1.0 - (fr - j)) * (r1 - r0) / rows)
            if bi == 2:      # the compass star
                point = 0.5 + 0.5 * np.cos(16.0 * ang)
                s = (r - r0) / (r1 - r0)
                star = s < 0.30 + 0.70 * point
                scol = np.where(((k % 2) == 0)[..., None], np.array(COLS["coral"], np.float32),
                                 np.array(COLS["teal"], np.float32))
                scol = np.where(((j % 2) == 0)[..., None], scol, np.array(COLS["terra"], np.float32))
                colmap = np.where(star[..., None], scol, col)
            else:
                colmap = np.broadcast_to(col, (N, N, 3))
            seed = np.sin(k * 12.9898 + j * 78.233 + bi * 37.719) * 43758.5453
            var = (seed - np.floor(seed) - 0.5) * 0.14
        else:
            edge = np.minimum(fr - j, 1.0 - (fr - j)) * (r1 - r0) / rows
            colmap = np.broadcast_to(col, (N, N, 3))
            var = np.zeros((N, N), np.float32)
        rgb = np.where(m[..., None], colmap * (1.0 + var[..., None]), rgb)
        grout = np.where(m, np.clip(1.0 - edge / 0.0045, 0.0, 1.0), grout)
    rgb = rgb * (1.0 - 0.55 * grout[..., None])
    # worn, slightly uneven stone
    rng = np.random.default_rng(7)
    noise = rng.random((N // 8, N // 8)).astype(np.float32)
    noise = np.asarray(Image.fromarray((noise * 255).astype(np.uint8)).resize((N, N), Image.BICUBIC), np.float32) / 255.0
    rgb *= (0.92 + 0.16 * noise)[..., None]
    alpha = np.clip((0.992 - r) / 0.012, 0.0, 1.0)
    out = np.dstack([np.clip(rgb, 0.0, 1.0), alpha])
    Image.fromarray((out * 255).astype(np.uint8), "RGBA").save(os.path.join(OUT, "plaza_mosaic.png"))
    print("TEXTURE plaza_mosaic.png")


def lawn():
    g = Image.open(os.path.join(ROOT, "assets", "textures", "grass.png")).convert("RGB")
    t = g.size[0]
    reps = max(1, N // t)
    big = Image.new("RGB", (N, N))
    for iy in range(reps):
        for ix in range(reps):
            big.paste(g.resize((N // reps, N // reps), Image.LANCZOS), (ix * N // reps, iy * N // reps))
    a = np.asarray(big, np.float32) / 255.0
    yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
    u, v = xx / (N - 1), yy / (N - 1)
    rad = 0.10
    qx = np.maximum(np.abs(u - 0.5) - (0.5 - rad), 0.0)
    qy = np.maximum(np.abs(v - 0.5) - (0.5 - rad), 0.0)
    d = np.sqrt(qx * qx + qy * qy) - rad                 # < 0 inside the rounded rectangle
    rng = np.random.default_rng(11)
    wob = np.asarray(Image.fromarray((rng.random((N // 16, N // 16)) * 255).astype(np.uint8)).resize((N, N), Image.BICUBIC),
                      np.float32) / 255.0
    d = d + (wob - 0.5) * 0.018
    alpha = np.clip(-d / 0.012, 0.0, 1.0)
    soil = np.array((0.30, 0.22, 0.14), np.float32)
    rim = np.clip(1.0 - (-d) / 0.016, 0.0, 1.0)          # 1 at the very edge
    rgb = a * (1.0 - 0.75 * rim[..., None]) + soil * (0.75 * rim[..., None])
    out = np.dstack([np.clip(rgb, 0.0, 1.0), alpha])
    Image.fromarray((out * 255).astype(np.uint8), "RGBA").save(os.path.join(OUT, "lawn.png"))
    print("TEXTURE lawn.png")


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    mosaic()
    lawn()
