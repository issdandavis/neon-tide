"""Generates the tileable cloud noise used by the sky shader.

R = smooth billowy base (gaussian histogram), G = wispy anisotropic cirrus, B = fine detail.
Run:  python3 tools/gen_cloud_tex.py
"""
import os
import numpy as np
from PIL import Image
from scipy.special import erf

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "assets", "textures", "cloud_noise.png")
N = 512


def spectral(beta, seed, lo_cut=1.2, aniso=(1.0, 1.0)):
    rng = np.random.default_rng(seed)
    fx = np.fft.fftfreq(N)[:, None] * N
    fy = np.fft.fftfreq(N)[None, :] * N
    f = np.sqrt((fx * aniso[0]) ** 2 + (fy * aniso[1]) ** 2)
    f[0, 0] = 1.0
    amp = f ** (-beta / 2.0)
    amp *= 1.0 - np.exp(-(f / lo_cut) ** 2)
    amp[0, 0] = 0.0
    phase = rng.uniform(0, 2 * np.pi, (N, N))
    x = np.fft.ifft2(amp * np.exp(1j * phase)).real
    return (x - x.mean()) / x.std()


def to_u8(x, spread):
    v = 0.5 + 0.5 * erf(x / spread)
    return (np.clip(v, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)


base = spectral(3.7, 11) * 0.85 + spectral(2.7, 12, lo_cut=5.0) * 0.4
base = (base - base.mean()) / base.std()
cirrus = spectral(3.0, 21, lo_cut=2.0, aniso=(1.0, 7.0)) * 0.8 + spectral(2.4, 22, lo_cut=8.0, aniso=(1.0, 5.0)) * 0.5
cirrus = (cirrus - cirrus.mean()) / cirrus.std()
detail = spectral(2.2, 31, lo_cut=10.0)
detail = (detail - detail.mean()) / detail.std()
rgb = np.stack([to_u8(base, 2.3), to_u8(cirrus, 2.3), to_u8(detail, 2.3)], axis=-1)
Image.fromarray(rgb, "RGB").save(OUT)
print("wrote", OUT, rgb.shape, "mean", rgb.reshape(-1, 3).mean(0).round(1), "std", rgb.reshape(-1, 3).std(0).round(1))
