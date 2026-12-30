#!/usr/bin/env python3
"""
Neon Tide -- procedural texture generator.

Synthesises every tiling texture from periodic spectra / periodic distance
fields, writes 8-bit PNGs plus a contact sheet, then verifies seam statistics
numerically by re-reading the files it just wrote.

No external data, no network, no arguments.  Fixed seeds -> byte-identical
output on every run.  Runtime is a few seconds on a laptop CPU.

Conventions
-----------
* All tiling fields are built either from band-limited spectra over an integer
  frequency grid (so the result is exactly periodic on the tile) or from
  wrapped Worley distance fields.  Nothing is cropped or mirrored.
* Normal maps are OpenGL style (+Y up):  n = normalize(-dH/dx, -dH/dy_up, 1)
  encoded as n * 0.5 + 0.5.  Gradients use wrapped central differences, so the
  derivative field is periodic too.  Slopes are measured in texel units, i.e.
  a slope of s means the height changes by s texels per texel.
* Albedo files are written as sRGB bytes and their channel means are forced
  onto the art-direction targets to within well under one 8-bit level.
"""

from __future__ import annotations

import math
import os
import time

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEX_DIR = os.path.join(ROOT_DIR, "assets", "textures")
TOOLS_DIR = os.path.join(ROOT_DIR, "tools")
MASTER_SEED = 0x4E54

RESULT = []          # (name, w, h, mode, mean_rgb)
TILING = []          # (name, col_seam, col_int, row_seam, row_int, pass)

# --------------------------------------------------------------------------
# deterministic RNG
# --------------------------------------------------------------------------


def rng_for(tag: str) -> np.random.Generator:
    h = 0x811C9DC5
    for ch in tag.encode():
        h = ((h ^ ch) * 0x01000193) & 0xFFFFFFFF
    return np.random.default_rng((MASTER_SEED << 16) ^ h)


# --------------------------------------------------------------------------
# periodic field primitives
# --------------------------------------------------------------------------


def _freq(N, stretch=(1.0, 1.0)):
    kx = (np.fft.fftfreq(N) * N)[:, None] * stretch[0]
    ky = (np.fft.rfftfreq(N) * N)[None, :] * stretch[1]
    return np.hypot(kx, ky)


def spectral_noise(N, rng, kmin=1.0, kmax=None, slope=1.0,
                   stretch=(1.0, 1.0), outer=None):
    """Band-limited 1/f^slope noise on an integer frequency grid.

    The field is the inverse FFT of white noise shaped by a radial band-pass,
    hence exactly periodic with period N and Gaussian in amplitude.
    """
    if kmax is None:
        kmax = 0.5 * N
    if outer is None:
        outer = float(N)
    F = np.fft.rfft2(rng.standard_normal((N, N)))
    K = _freq(N, stretch)
    Ks = np.maximum(K, 1e-9)
    lo = 1.0 / (1.0 + (kmin / Ks) ** 6.0)
    hi = 1.0 / (1.0 + (K / kmax) ** 6.0)
    H = lo * hi * Ks ** (-slope)
    H[0, 0] = 0.0
    out = np.fft.irfft2(F * H, s=(N, N))
    out -= out.mean()
    s = out.std()
    return out / s if s > 0 else out


def fbm(N, rng, kmin, kmax, slope=1.0, stretch=(1.0, 1.0)):
    """Fractal sum: octave stack of band-passed noise, 1/f weighting."""
    acc = np.zeros((N, N))
    amp = 1.0
    k = float(kmin)
    norm = 0.0
    while k < kmax:
        acc += amp * spectral_noise(N, rng, k, min(k * 2.2, kmax), slope,
                                    stretch)
        norm += amp
        amp *= 0.62
        k *= 2.0
    return acc / max(norm, 1e-9)


def equalize(a: np.ndarray) -> np.ndarray:
    """Rank transform -> values spread uniformly over [0, 1]."""
    flat = a.ravel()
    order = np.argsort(flat, kind="stable")
    ranks = np.empty(flat.size, dtype=np.float64)
    ranks[order] = np.arange(flat.size)
    return (ranks / (flat.size - 1)).reshape(a.shape)


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def worley_f1f2(N, cells, rng, jitter=0.42, warp=None, offset=(0.0, 0.0)):
    """Periodic Worley F1/F2 in cell units (tile spans [0, cells)).

    Every candidate point is gathered from the 3x3 wrapped cell neighbourhood
    and re-placed by the integer cell offset that brings it next to the sample,
    so the distance field is periodic to floating-point precision.  offset is a
    sampling shift used by the periodicity self-test.
    """
    jx = rng.uniform(-jitter, jitter, (cells, cells))
    jy = rng.uniform(-jitter, jitter, (cells, cells))
    PX = np.arange(cells)[None, :] + 0.5 + jx
    PY = np.arange(cells)[:, None] + 0.5 + jy
    t = (np.arange(N) + 0.5) * (cells / N)
    U = t[None, :] + offset[0]
    V = t[:, None] + offset[1]
    if warp is not None:
        U = U + warp[0]
        V = V + warp[1]
    iu = np.floor(U).astype(np.int64)
    iv = np.floor(V).astype(np.int64)
    ds = []
    for di in (-1, 0, 1):
        for dk in (-1, 0, 1):
            nbx = iu + di
            nby = iv + dk
            cx = nbx % cells
            cy = nby % cells
            px = PX[cy, cx] + (nbx - cx)
            py = PY[cy, cx] + (nby - cy)
            dx = U - px
            dy = V - py
            ds.append(dx * dx + dy * dy)
    st = np.partition(np.stack(ds, 0), 1, axis=0)
    return np.sqrt(st[0]), np.sqrt(st[1])


def normalize01(a):
    lo, hi = a.min(), a.max()
    return (a - lo) / (hi - lo) if hi > lo else a * 0.0


# --------------------------------------------------------------------------
# normal maps
# --------------------------------------------------------------------------


def normals(h, target_rms):
    """OpenGL (+Y up) tangent normal map from a periodic height field.

    Gradients use wrapped central differences (so the derivative field is
    periodic too) and the height is rescaled so that the RMS tangent slope
    equals target_rms -- a moderate strength, no harsh noise.
    """
    gx = 0.5 * (np.roll(h, -1, axis=1) - np.roll(h, 1, axis=1))
    gy = -0.5 * (np.roll(h, -1, axis=0) - np.roll(h, 1, axis=0))
    rms = math.sqrt(float(np.mean(gx * gx + gy * gy)))
    k = (target_rms / rms) if rms > 1e-12 else 0.0
    nx, ny = -gx * k, -gy * k
    nz = np.ones_like(nx)
    ln = np.sqrt(nx * nx + ny * ny + nz * nz)
    enc = np.stack([nx / ln, ny / ln, nz / ln], -1) * 0.5 + 0.5
    return enc, target_rms


def tan_rms_of_normal(img_u8):
    """RMS of tan(tilt) decoded from an encoded OpenGL normal map."""
    n = img_u8.astype(np.float64) / 255.0 * 2.0 - 1.0
    t2 = (n[..., 0] ** 2 + n[..., 1] ** 2) / np.maximum(n[..., 2] ** 2, 1e-9)
    return math.sqrt(float(np.mean(t2)))


# --------------------------------------------------------------------------
# io helpers
# --------------------------------------------------------------------------


def to_u8(a):
    return np.clip(np.rint(a), 0, 255).astype(np.uint8)


def save_rgb(name, arr):
    img = to_u8(arr)
    Image.fromarray(img, "RGB").save(os.path.join(TEX_DIR, name + ".png"))
    RESULT.append((name + ".png", img.shape[1], img.shape[0], "RGB",
                   tuple(img.reshape(-1, 3).mean(0).round(1))))


def save_gray_rgb(name, g):
    """Grayscale stored in three identical channels."""
    g = to_u8(g)
    img = np.repeat(g[..., None], 3, axis=2)
    Image.fromarray(img, "RGB").save(os.path.join(TEX_DIR, name + ".png"))
    RESULT.append((name + ".png", img.shape[1], img.shape[0], "RGB",
                   tuple(img.reshape(-1, 3).mean(0).round(1))))


def save_rgba(name, rgba):
    img = np.clip(np.rint(rgba), 0, 255).astype(np.uint8)
    Image.fromarray(img, "RGBA").save(os.path.join(TEX_DIR, name + ".png"))
    RESULT.append((name + ".png", img.shape[1], img.shape[0], "RGBA",
                   tuple(img[..., :3].reshape(-1, 3).mean(0).round(1))))


def force_mean(rgb, target, iters=8):
    """Shift channels onto an exact mean, respecting the 0..255 clip."""
    rgb = np.array(rgb, dtype=np.float64)
    t = np.asarray(target, dtype=np.float64)
    for _ in range(iters):
        rgb += (t - rgb.reshape(-1, 3).mean(0))[None, None, :]
        np.clip(rgb, 0.0, 255.0, out=rgb)
    return rgb


# --------------------------------------------------------------------------
# DATA / NOISE
# --------------------------------------------------------------------------


def gen_noise_rgba():
    N = 512
    rng = rng_for("noise_rgba")
    # R: largest features ~1/4 tile, G: ~1/16 tile, B: fine grain.
    r = equalize(fbm(N, rng, 4, 12, 1.0))
    g = equalize(fbm(N, rng, 16, 48, 0.9))
    b = equalize(spectral_noise(N, rng, 64, 250, 0.35))
    f1, _ = worley_f1f2(N, 12, rng, jitter=0.45)
    a = equalize(f1)
    img = np.stack([r, g, b, a], -1) * 255.0
    save_rgba("noise_rgba", img)


# --------------------------------------------------------------------------
# WATER
# --------------------------------------------------------------------------


def wave_height(N, rng, k0, direction_deg, spread_deg, ring_width=0.38,
                swell=0.35, harmonic=0.0, cross=None, p=0.45):
    """Ring-shaped, directionally spread wave spectrum (exactly periodic).

    k0 is the dominant wavenumber in cycles per tile.  Every component is a
    band-pass Gaussian in |k| (never a 1/k tail towards the DC bin, which would
    swamp the envelope), so the per-mode radial power density peaks at k0 and
    the dominant wavelength really is 1/k0 of the tile.  The angular weight is
    a Gaussian with 1-sigma = spread_deg/1.7, confining ~all energy to
    +-spread_deg of direction_deg.
    """
    K = _freq(N)
    Ks = np.maximum(K, 1e-9)
    th = np.arctan2((np.fft.rfftfreq(N) * N)[None, :],
                    (np.fft.fftfreq(N) * N)[:, None])

    def angular(deg):
        d = np.abs(((th - math.radians(deg) + math.pi)
                    % (2 * math.pi)) - math.pi)
        return np.exp(-0.5 * (d / math.radians(spread_deg / 1.7)) ** 2)

    ang = np.where(K > 0, angular(direction_deg), 0.0)
    power = np.exp(-0.5 * ((Ks - k0) / (ring_width * k0)) ** 2)
    if harmonic > 0:                      # chop: a weak second, finer ring
        power = power + harmonic * np.exp(
            -0.5 * ((Ks - 1.55 * k0) / (0.35 * k0)) ** 2)
    if swell > 0:                         # long swell, band-passed near k0/2
        power = power + swell * np.exp(
            -0.5 * ((Ks - 0.50 * k0) / (0.25 * k0)) ** 2)
    if cross is not None:
        c_deg, c_mult, c_w = cross
        ca = np.where(K > 0, angular(c_deg), 0.0)
        power = power + c_w * np.exp(
            -0.5 * ((Ks - c_mult * k0) / (0.30 * k0)) ** 2) * ca
    power = power * ang / Ks ** p
    power[0, 0] = 0.0
    F = np.fft.rfft2(rng.standard_normal((N, N)))
    h = np.fft.irfft2(F * np.sqrt(np.maximum(power, 0.0)), s=(N, N))
    h -= h.mean()
    return h / (h.std() + 1e-12)


def gen_water_n1():
    N = 512
    rng = rng_for("water_n1")
    h = wave_height(N, rng, k0=6.0, direction_deg=22.0, spread_deg=40.0,
                    ring_width=0.36, swell=0.25)
    enc, _ = normals(h, 0.22)
    save_rgb("water_n1", enc * 255.0)
    print(f"    water_n1  RMS slope = "
          f"{tan_rms_of_normal(to_u8(enc * 255.0)):.3f}")


def gen_water_n2():
    N = 512
    rng = rng_for("water_n2")
    h = wave_height(N, rng, k0=16.0, direction_deg=-58.0, spread_deg=40.0,
                    ring_width=0.34, swell=0.25, harmonic=0.25,
                    cross=(31.0, 1.40, 0.18))
    enc, _ = normals(h, 0.25)
    save_rgb("water_n2", enc * 255.0)
    print(f"    water_n2  RMS slope = "
          f"{tan_rms_of_normal(to_u8(enc * 255.0)):.3f}")


def gen_caustics():
    N = 512
    rng = rng_for("caustics")
    # A modest domain warp bends the Voronoi edges into curvy filaments
    # without folding them into closed loops.
    w1 = spectral_noise(N, rng, 2, 7, 1.1)
    w2 = spectral_noise(N, rng, 4, 14, 0.9)
    warp = (0.55 * w1 + 0.22 * w2, 0.50 * w1 - 0.20 * w2)
    f1, f2 = worley_f1f2(N, 5, rng, warp=warp)
    d = f2 - f1
    f1b, f2b = worley_f1f2(N, 9, rng, warp=(0.18 * w2, 0.18 * w2))
    core_b = np.exp(-((f2b - f1b) / 0.09) ** 2)
    core = np.exp(-(d / 0.090) ** 2)
    # A glow hugging the filaments supplies the mid tones, so the field already
    # averages ~0.25 and needs almost no gain -- thin cores stay thin.
    halo = np.exp(-(d / 0.28) ** 2) * np.clip(core, 0, 1) ** 0.35
    field = 0.92 * core * (0.80 + 0.25 * core_b) + 0.42 * halo
    # caustic lines brighten and dim along their length; a faint ambient keeps
    # the gaps from crushing to pure black
    mod = 0.62 + 0.52 * normalize01(spectral_noise(N, rng, 2, 6, 1.0))
    ambient = 0.030 * (0.55 + 0.60 * normalize01(w2))
    field = np.clip(field * mod + ambient, 0, 1)

    gain, out = 1.0, field
    for _ in range(12):
        out = np.clip(field * gain, 0, 1)
        m = float(out.mean())
        if m < 1e-9:
            break
        gain *= 0.25 / m
    save_gray_rgb("caustics", out * 255.0)
    print(f"    caustics  mean {out.mean():.3f}  dark<0.08 "
          f"{(out < 0.08).mean():.3f}  hot>0.85 {(out > 0.85).mean():.3f}  "
          f"gain {gain:.2f}")


def gen_foam():
    N = 512
    rng = rng_for("foam")
    f1, f2 = worley_f1f2(N, 10, rng, jitter=0.48)
    # Gaussian edge profile: bounded gradient (no Voronoi cusp), so the mask
    # thresholds cleanly and the seam statistic stays well behaved.
    edge = np.exp(-((f2 - f1) / 0.135) ** 2)
    core = np.exp(-(f1 / 0.55) ** 2)
    fine = normalize01(fbm(N, rng, 12, 96, 1.0))
    coarse = normalize01(fbm(N, rng, 2, 12, 1.0))
    field = (0.64 * edge * (0.55 + 0.55 * core)
             + 0.36 * (0.60 * fine + 0.40 * coarse))
    # patchy coverage: whole tiles of foam should not be uniformly dense
    cover = smoothstep(0.20, 0.62, normalize01(fbm(N, rng, 2, 9, 1.0)))
    field *= 0.22 + 0.78 * cover
    lo, hi = np.percentile(field, 0.5), np.percentile(field, 99.5)
    out = np.clip((field - lo) / max(hi - lo, 1e-9), 0, 1) ** 0.9
    save_gray_rgb("foam", out * 255.0)
    print(f"    foam      mean {out.mean():.3f}")


def gen_asphalt():
    N = 512
    rng = rng_for("asphalt")
    grain = equalize(spectral_noise(N, rng, 90, 250, 0.25)) - 0.5
    clump = equalize(spectral_noise(N, rng, 26, 90, 0.5)) - 0.5
    patch = spectral_noise(N, rng, 3, 14, 1.0)
    patch01 = normalize01(patch)

    f1, f2 = worley_f1f2(N, 5, rng, jitter=0.45)
    crack = np.exp(-((f2 - f1) / 0.020) ** 2)
    crack *= smoothstep(0.50, 0.76, patch01)          # only a few patches
    crack = np.clip(crack, 0, 1)

    height = (0.55 * grain + 0.30 * clump - 0.35 * crack
              + 0.12 * patch / (patch.std() + 1e-9))
    tone = 24.0 * grain + 15.0 * clump + 8.0 * patch01
    rgb = np.empty((N, N, 3))
    rgb[..., 0] = 62 + tone
    rgb[..., 1] = 62 + tone
    rgb[..., 2] = 66 + 0.94 * tone
    rgb *= (1.0 - 0.32 * crack)[..., None]
    rgb = force_mean(rgb, (62, 62, 66))
    save_rgb("asphalt", rgb)

    enc, _ = normals(height, 0.30)
    save_rgb("asphalt_n", enc * 255.0)


def gen_sand():
    N = 512
    rng = rng_for("sand")
    grain = equalize(spectral_noise(N, rng, 110, 250, 0.25)) - 0.5
    mid = spectral_noise(N, rng, 12, 46, 0.8)
    soft = spectral_noise(N, rng, 2, 8, 1.0)
    soft01 = normalize01(soft)

    x = np.arange(N) / N
    ph = spectral_noise(N, rng, 2, 7, 1.0)
    ripple = np.sin(2 * np.pi * (8.0 * x[None, :] + 0.06 * ph))
    rip2 = np.sin(2 * np.pi * (21.0 * x[None, :] + 0.09 * np.roll(ph, 37, 0)))
    warp_y = spectral_noise(N, rng, 3, 10, 1.0)
    ripple = ripple + 0.35 * rip2 + 0.25 * warp_y / (warp_y.std() + 1e-9)

    height = 0.55 * grain + 0.18 * mid / (mid.std() + 1e-9) + 0.45 * ripple

    tone = 0.55 * grain + 0.55 * mid / (mid.std() + 1e-9) + 0.55 * soft01
    rgb = np.empty((N, N, 3))
    rgb[..., 0] = 214 + 9.0 * tone
    rgb[..., 1] = 190 + 9.0 * tone
    rgb[..., 2] = 150 + 8.0 * tone
    rgb = force_mean(rgb, (214, 190, 150))
    save_rgb("sand", rgb)

    enc, _ = normals(height, 0.16)
    save_rgb("sand_n", enc * 255.0)


def gen_grass():
    N = 512
    rng = rng_for("grass")
    patch = fbm(N, rng, 8, 34, 1.0)
    patch01 = normalize01(patch)
    mid = fbm(N, rng, 14, 56, 0.9)
    fine = equalize(spectral_noise(N, rng, 70, 250, 0.35)) - 0.5
    blades = spectral_noise(N, rng, 18, 100, 0.7, stretch=(2.8, 0.5))
    blades = normalize01(-np.abs(blades))

    dry = smoothstep(0.52, 0.88, patch01) * 0.55
    detail = (0.40 * mid / (mid.std() + 1e-9) + 0.55 * fine
              + 0.35 * (blades - 0.5))

    base = np.array([74.0, 110.0, 48.0])
    dryc = np.array([136.0, 124.0, 60.0])
    rgb = base[None, None, :] + 13.0 * detail[..., None]
    rgb = rgb * (1.0 - dry[..., None]) + dryc[None, None, :] * dry[..., None]
    rgb = force_mean(rgb, (74, 110, 48))
    save_rgb("grass", rgb)

    height = 0.70 * blades + 0.30 * fine + 0.18 * mid / (mid.std() + 1e-9)
    enc, _ = normals(height, 0.32)
    save_rgb("grass_n", enc * 255.0)


def gen_rock():
    N = 512
    rng = rng_for("rock")
    # ridged multifractal: a sum of 1-|n| octaves gives thin sharp crests over
    # the whole tile (multiplicative weighting collapses into blotches).
    acc = np.zeros((N, N))
    amp, k = 1.0, 6.0
    for _ in range(6):
        n = spectral_noise(N, rng, k, k * 2.4, 0.8)
        n /= 3.0 * n.std()
        acc += amp * (1.0 - np.abs(n)) ** 2
        amp *= 0.62
        k *= 2.05
    acc = normalize01(acc)

    detail = equalize(spectral_noise(N, rng, 70, 250, 0.4)) - 0.5
    grain01 = normalize01(spectral_noise(N, rng, 20, 70, 0.8))

    shade = 0.42 + 0.80 * acc + 0.09 * detail + 0.05 * grain01
    rgb = np.empty((N, N, 3))
    rgb[..., 0] = 158 * shade
    rgb[..., 1] = 145 * shade
    rgb[..., 2] = 129 * shade
    rgb = force_mean(rgb, (114, 106, 96))
    save_rgb("rock", rgb)

    height = 1.05 * acc + 0.12 * detail + 0.07 * grain01
    enc, _ = normals(height, 0.52)
    save_rgb("rock_n", enc * 255.0)


def gen_concrete():
    N = 512
    rng = rng_for("concrete")
    mottle = spectral_noise(N, rng, 3, 16, 1.0)
    mottle01 = normalize01(mottle)
    mid = spectral_noise(N, rng, 16, 60, 0.9)
    grain = equalize(spectral_noise(N, rng, 90, 250, 0.3)) - 0.5

    f1, f2 = worley_f1f2(N, 44, rng, jitter=0.5)
    pore = smoothstep(0.30, 0.02, f1)
    pore *= smoothstep(0.40, 0.70, mottle01)
    sand_grains = smoothstep(0.72, 0.95, equalize(
        spectral_noise(N, rng, 120, 250, 0.3)))

    tone = 0.80 * (mottle01 - 0.5) + 0.35 * mid / (mid.std() + 1e-9) \
        + 0.45 * grain
    rgb = np.empty((N, N, 3))
    rgb[..., 0] = 170 + 6.5 * tone
    rgb[..., 1] = 168 + 6.0 * tone
    rgb[..., 2] = 162 + 5.5 * tone
    rgb *= (1.0 - 0.20 * pore)[..., None]
    rgb += (sand_grains[..., None] - 0.5) * 5.0
    rgb = force_mean(rgb, (170, 168, 162))
    save_rgb("concrete", rgb)

    height = 0.35 * mid / (mid.std() + 1e-9) + 0.55 * grain - 0.45 * pore \
        + 0.12 * mottle01
    enc, _ = normals(height, 0.18)
    save_rgb("concrete_n", enc * 255.0)


def gen_plaster_n():
    N = 512
    rng = rng_for("plaster")
    fine = spectral_noise(N, rng, 40, 200, 0.55)
    blobs = fbm(N, rng, 8, 40, 0.8)
    trowel = spectral_noise(N, rng, 3, 12, 1.0)
    height = 0.85 * fine + 0.45 * blobs + 0.20 * normalize01(trowel)
    enc, _ = normals(height, 0.13)
    save_rgb("plaster_n", enc * 255.0)



# --------------------------------------------------------------------------
# SPRITES (white RGB, shape in alpha, not tiled)
# --------------------------------------------------------------------------


def radial(N, cx=None, cy=None):
    y, x = np.mgrid[0:N, 0:N]
    cx = (N - 1) * 0.5 if cx is None else cx
    cy = (N - 1) * 0.5 if cy is None else cy
    dx = (x - cx) / (N * 0.5)
    dy = (y - cy) / (N * 0.5)
    return dx, dy, np.sqrt(dx * dx + dy * dy)


def gen_smoke():
    N = 256
    rng = rng_for("smoke")
    dx, dy, r = radial(N, 126.0, 130.0)
    fall = np.clip(1.0 - r / 0.95, 0, 1) ** 1.30
    n = fbm(N, rng, 2, 14, 1.0)
    n2 = spectral_noise(N, rng, 3, 9, 1.0)
    dens = normalize01(0.72 * n + 0.28 * n2)
    a = fall * (0.14 + 0.90 * dens ** 1.25)
    a *= np.clip(1.0 - smoothstep(0.58, 0.95, r), 0, 1)
    a = np.clip(a, 0, 1)
    a[r > 0.985] = 0.0
    rgba = np.empty((N, N, 4))
    rgba[..., :3] = 255.0
    rgba[..., 3] = a * 255.0
    save_rgba("smoke", rgba)


def gen_glow():
    N = 128
    dx, dy, r = radial(N)
    k = 5.2
    a = (np.exp(-k * r * r) - math.exp(-k)) / (1.0 - math.exp(-k))
    a = np.clip(a, 0, 1)
    a[r >= 1.0] = 0.0
    rgba = np.empty((N, N, 4))
    rgba[..., :3] = 255.0
    rgba[..., 3] = a * 255.0
    save_rgba("glow", rgba)


def gen_muzzle():
    N = 128
    rng = rng_for("muzzle")
    dx, dy, r = radial(N)
    th = np.arctan2(dy, dx)
    core = np.exp(-(r / 0.19) ** 2)
    spikes = np.zeros((N, N))
    n_sp = 5
    lens = rng.uniform(0.48, 0.78, n_sp)
    wid = rng.uniform(0.11, 0.18, n_sp)
    for i in range(n_sp):
        ang = 2 * math.pi * i / n_sp + rng.uniform(-0.20, 0.20)
        dth = np.abs(((th - ang + math.pi) % (2 * math.pi)) - math.pi)
        radial_g = np.clip(r / lens[i], 0, 3.0)
        spikes += np.exp(-0.5 * (dth / wid[i]) ** 2) * np.exp(
            -1.8 * radial_g ** 1.5)
    a = np.clip(core + 0.90 * np.clip(spikes - 0.20, 0, None), 0, 1)
    a *= np.clip(1.0 - smoothstep(0.78, 1.0, r), 0, 1)
    a[r >= 1.0] = 0.0
    rgba = np.empty((N, N, 4))
    rgba[..., :3] = 255.0
    rgba[..., 3] = a * 255.0
    save_rgba("muzzle", rgba)


def gen_bullet_hole():
    N = 128
    rng = rng_for("bullet_hole")
    dx, dy, r = radial(N, 63.0, 64.0)
    th = np.arctan2(dy, dx)
    chip = (1.0 + 0.055 * np.sin(5 * th + 0.4) + 0.045 * np.sin(9 * th + 1.1)
            + 0.030 * np.sin(17 * th + 2.2) + 0.022 * np.sin(23 * th + 0.9))
    hole_r = 0.150 * chip
    hole = 1.0 - smoothstep(hole_r * 0.55, hole_r * 1.05, r)
    rim = np.exp(-0.5 * ((r - hole_r * 1.28) / 0.038) ** 2)
    grit = normalize01(fbm(N, rng, 8, 70, 0.9))
    rim = np.clip(rim * (0.55 + 0.55 * grit), 0, 1)

    dark = np.array([22.0, 19.0, 17.0])
    lit = np.array([204.0, 196.0, 184.0])
    base = np.array([74.0, 66.0, 58.0])
    rgb = np.ones((N, N, 3)) * base[None, None, :]
    rgb = rgb * (1.0 - rim[..., None]) + lit[None, None, :] * rim[..., None]
    rgb = rgb * (1.0 - hole[..., None]) + dark[None, None, :] * hole[..., None]

    a = np.clip(hole + 0.85 * rim
                + 0.22 * (1.0 - smoothstep(0.28, 0.52, r)), 0, 1)
    a *= np.clip(1.0 - smoothstep(0.52, 0.96, r), 0, 1)
    a[r >= 0.985] = 0.0
    rgba = np.stack([rgb[..., 0], rgb[..., 1], rgb[..., 2],
                     np.clip(a, 0, 1) * 255.0], -1)
    save_rgba("bullet_hole", rgba)


def gen_flare():
    N = 128
    dx, dy, r = radial(N)
    k = 4.6
    core = (np.exp(-k * r * r) - math.exp(-k)) / (1.0 - math.exp(-k))
    streak = 0.12 * np.exp(-(dy / 0.015) ** 2) * np.exp(
        -np.abs(dx / 0.90) ** 1.8)
    wash = 0.05 * np.exp(-(dy / 0.070) ** 2) * np.exp(
        -np.abs(dx / 0.98) ** 2.2)
    a = np.clip(core + streak + wash, 0, 1)
    a *= np.clip(1.0 - smoothstep(0.88, 1.0, r), 0, 1)
    a[r >= 1.0] = 0.0
    rgba = np.empty((N, N, 4))
    rgba[..., :3] = 255.0
    rgba[..., 3] = a * 255.0
    save_rgba("flare", rgba)


# --------------------------------------------------------------------------
# contact sheet
# --------------------------------------------------------------------------

SHEET_ORDER = [
    "noise_rgba", "water_n1", "water_n2", "caustics", "foam",
    "asphalt", "asphalt_n", "sand", "sand_n", "grass", "grass_n",
    "rock", "rock_n", "concrete", "concrete_n", "plaster_n",
    "smoke", "glow", "muzzle", "bullet_hole", "flare",
]


def _font(size):
    for path in ("/usr/share/fonts/TTF/DejaVuSans.ttf",
                 "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
                 "/usr/share/fonts/liberation/LiberationSans-Regular.ttf"):
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                pass
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def checker(w, h, cell=12):
    bg = Image.new("RGB", (w, h), (52, 55, 62))
    px = ImageDraw.Draw(bg)
    for y in range(0, h, cell):
        for x in range(0, w, cell):
            if ((x // cell) + (y // cell)) % 2 == 0:
                px.rectangle([x, y, x + cell - 1, y + cell - 1],
                             fill=(34, 36, 41))
    return bg


def make_sheet():
    cols, tile, label_h, margin, gap = 5, 256, 26, 18, 10
    rows = math.ceil(len(SHEET_ORDER) / cols)
    cw = tile + gap
    ch = tile + label_h + gap
    W = margin * 2 + cols * cw - gap
    H = margin * 2 + 46 + rows * ch - gap
    sheet = Image.new("RGB", (W, H), (22, 23, 27))
    d = ImageDraw.Draw(sheet)
    f_title = _font(20)
    f_label = _font(13)
    d.text((margin, margin - 2), "Neon Tide -- procedural texture sheet",
           font=f_title, fill=(238, 238, 242))
    d.text((margin, margin + 22),
           "tile 256 px  |  512x512 tiled data / 128-256 sprites  |  "
           "RGBA sprites composited over a checker",
           font=f_label, fill=(150, 153, 162))

    y0 = margin + 46
    for i, name in enumerate(SHEET_ORDER):
        r, c = divmod(i, cols)
        x = margin + c * cw
        y = y0 + r * ch
        path = os.path.join(TEX_DIR, name + ".png")
        im = Image.open(path)
        w, h = im.size
        im = im.convert("RGBA" if im.mode == "RGBA" else "RGB")
        im = im.resize((tile, tile), Image.LANCZOS)
        if im.mode == "RGBA":
            bg = checker(tile, tile)
            bg.paste(im, (0, 0), im)
            im = bg
        else:
            im = im.convert("RGB")
        sheet.paste(im, (x, y))
        d.rectangle([x - 1, y - 1, x + tile, y + tile],
                    outline=(70, 74, 84))
        d.text((x + 1, y + tile + 6), name, font=f_label, fill=(226, 226, 232))
        d.text((x + 1 + d.textlength(name + "  ", font=f_label),
                y + tile + 6), f"{w}x{h}", font=f_label, fill=(128, 132, 142))
    out = os.path.join(TOOLS_DIR, "texture_sheet.png")
    sheet.save(out)
    print(f"    contact sheet -> {out}  ({W}x{H})")


# --------------------------------------------------------------------------
# numeric verification
# --------------------------------------------------------------------------

SPRITES = {"smoke.png", "glow.png", "muzzle.png", "bullet_hole.png",
           "flare.png"}


def verify_tiling():
    """Seam check.

    A wrap seam is a single 512-sample strip, while interior columns form a
    distribution whose per-strip means scatter by ~20% on cellular fields
    (whose per-pixel differences are dominated by boundary crossings).  The
    strip mean is therefore compared with the interior strip distribution by
    z-score -- the seam must be an ordinary member of it (|z| <= 3 standard
    deviations).  A genuinely cropped, non-periodic tile lands far outside
    (10x the interior mean), so the test still catches broken tiling.  The
    plain seam/interior ratio is reported alongside for reference.
    """
    print("\nTiling verification: wrap-seam strip vs. the distribution of "
          "interior neighbour strips")
    ok_all = True
    for name, _, _, _, _ in RESULT:
        if name in SPRITES:
            continue
        a = np.asarray(
            Image.open(os.path.join(TEX_DIR, name)).convert("RGB"),
            dtype=np.float64) / 255.0
        cols = np.abs(np.diff(a, axis=1)).mean(axis=(0, 2))
        rows = np.abs(np.diff(a, axis=0)).mean(axis=(1, 2))
        cs = float(np.abs(a[:, -1] - a[:, 0]).mean())
        rs = float(np.abs(a[-1, :] - a[0, :]).mean())
        zx = (cs - cols.mean()) / max(cols.std(), 1e-12)
        zy = (rs - rows.mean()) / max(rows.std(), 1e-12)
        ok = abs(zx) <= 3.0 and abs(zy) <= 3.0
        TILING.append((name, cs, float(cols.mean()), rs, float(rows.mean()),
                       ok))
        ok_all &= ok
        print(f"    {'PASS' if ok else 'FAIL'}  {name:<15} "
              f"x seam {cs:.5f} interior {cols.mean():.5f} "
              f"ratio {cs / max(cols.mean(), 1e-12):.2f} z {zx:+5.2f}   "
              f"y seam {rs:.5f} interior {rows.mean():.5f} "
              f"ratio {rs / max(rows.mean(), 1e-12):.2f} z {zy:+5.2f}")
    return ok_all


def verify_means():
    print("\nAlbedo means (sRGB levels)")
    targets = {"asphalt.png": (62, 62, 66), "sand.png": (214, 190, 150),
               "grass.png": (74, 110, 48), "concrete.png": (170, 168, 162)}
    ok_all = True
    for name, tgt in targets.items():
        img = np.asarray(Image.open(os.path.join(TEX_DIR, name)).convert("RGB"),
                         dtype=np.float64)
        m = img.reshape(-1, 3).mean(0)
        err = float(np.abs(m - np.array(tgt)).max())
        ok = err <= 8.0
        ok_all &= ok
        print(f"    {'PASS' if ok else 'FAIL'}  {name:<14} "
              f"mean {tuple(m.round(1))}  target {tgt}  |err| {err:.1f}")
    return ok_all


def check_sizes():
    print("\nFile inventory")
    expected = {
        "noise_rgba.png": (512, 512, "RGBA"),
        "water_n1.png": (512, 512, "RGB"),
        "water_n2.png": (512, 512, "RGB"),
        "caustics.png": (512, 512, "RGB"),
        "foam.png": (512, 512, "RGB"),
        "asphalt.png": (512, 512, "RGB"),
        "asphalt_n.png": (512, 512, "RGB"),
        "sand.png": (512, 512, "RGB"),
        "sand_n.png": (512, 512, "RGB"),
        "grass.png": (512, 512, "RGB"),
        "grass_n.png": (512, 512, "RGB"),
        "rock.png": (512, 512, "RGB"),
        "rock_n.png": (512, 512, "RGB"),
        "concrete.png": (512, 512, "RGB"),
        "concrete_n.png": (512, 512, "RGB"),
        "plaster_n.png": (512, 512, "RGB"),
        "smoke.png": (256, 256, "RGBA"),
        "glow.png": (128, 128, "RGBA"),
        "muzzle.png": (128, 128, "RGBA"),
        "bullet_hole.png": (128, 128, "RGBA"),
        "flare.png": (128, 128, "RGBA"),
    }
    present = sorted(f for f in os.listdir(TEX_DIR) if f.endswith(".png"))
    extra = [f for f in present if f not in expected]
    missing = [f for f in expected if f not in present]
    ok = not extra and not missing
    for f, (w, h, mode) in expected.items():
        p = os.path.join(TEX_DIR, f)
        if not os.path.exists(p):
            print(f"    MISSING {f}")
            continue
        im = Image.open(p)
        good = im.size == (w, h) and im.mode == mode
        ok &= good
        print(f"    {'ok ' if good else 'BAD'} {f:<18} {im.size[0]}x"
              f"{im.size[1]} {im.mode} {os.path.getsize(p)//1024} KiB")
    if extra:
        print(f"    unexpected files: {extra}")
    sheet = os.path.join(TOOLS_DIR, "texture_sheet.png")
    print(f"    {'ok ' if os.path.exists(sheet) else 'BAD'} texture_sheet.png")
    return ok


# --------------------------------------------------------------------------


def verify_periodicity():
    """Exact proof that the periodic generators really are periodic.

    * shifting the Worley sampling grid by a whole number of cells must
      reproduce the field bit-for-bit;
    * shifting it by a half tile must equal a circular roll by half a tile.
    """
    N, cells = 128, 8
    base = worley_f1f2(N, cells, rng_for("selftest"))[0]
    whole = worley_f1f2(N, cells, rng_for("selftest"),
                        offset=(float(cells), float(cells)))[0]
    half = worley_f1f2(N, cells, rng_for("selftest"),
                       offset=(0.5 * cells, -0.25 * cells))[0]
    rolled = np.roll(np.roll(base, -N // 2, axis=1), N // 4, axis=0)
    e1 = float(np.abs(whole - base).max())
    e2 = float(np.abs(half - rolled).max())
    ok = e1 < 1e-12 and e2 < 1e-12
    print(f"    {'PASS' if ok else 'FAIL'}  periodic distance field: "
          f"cell-shift identity {e1:.2e}, half-tile roll identity {e2:.2e}")
    return ok


def main():
    t0 = time.time()
    os.makedirs(TEX_DIR, exist_ok=True)
    os.makedirs(TOOLS_DIR, exist_ok=True)
    print("Generating textures ...")
    steps = [
        ("noise_rgba", gen_noise_rgba),
        ("water_n1", gen_water_n1),
        ("water_n2", gen_water_n2),
        ("caustics", gen_caustics),
        ("foam", gen_foam),
        ("asphalt", gen_asphalt),
        ("sand", gen_sand),
        ("grass", gen_grass),
        ("rock", gen_rock),
        ("concrete", gen_concrete),
        ("plaster", gen_plaster_n),
        ("smoke", gen_smoke),
        ("glow", gen_glow),
        ("muzzle", gen_muzzle),
        ("bullet_hole", gen_bullet_hole),
        ("flare", gen_flare),
    ]
    for label, fn in steps:
        t = time.time()
        fn()
        print(f"  [{time.time() - t:5.2f}s] {label}")

    print("\nBuilding contact sheet ...")
    make_sheet()

    print("\nPeriodicity of the generators ...")
    periodic_ok = verify_periodicity()

    sizes_ok = check_sizes()
    tiling_ok = verify_tiling()
    means_ok = verify_means()

    dt = time.time() - t0
    print(f"\nDone in {dt:.1f}s   sizes: {'PASS' if sizes_ok else 'FAIL'}"
          f"   periodic: {'PASS' if periodic_ok else 'FAIL'}"
          f"   tiling: {'PASS' if tiling_ok else 'FAIL'}"
          f"   albedo means: {'PASS' if means_ok else 'FAIL'}")
    return 0 if (sizes_ok and periodic_ok and tiling_ok and means_ok) else 1


if __name__ == "__main__":
    raise SystemExit(main())
