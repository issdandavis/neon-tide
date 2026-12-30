#!/usr/bin/env python3
"""Neon Tide - procedural sound effect synthesis.

Everything is generated from math + noise through numpy/scipy. No samples,
no downloads, no external audio. Deterministic: each file seeds its RNG from
the CRC32 of its own name, so the same output is produced on every run.

Usage (no arguments):
    python3 gen_sfx.py

Writes   assets/audio/sfx/*.wav   (44.1 kHz, 16-bit, mono)
and      tools/audio/sfx_manifest.json

Loop strategy: every loop is built so that x[n] is a periodic function of
period N samples. Tonal parts are cosines at exact FFT bins (integer multiples
of 1/T), noise is synthesised in the frequency domain (irfft of a shaped
spectrum), transients are added with circular wrap-around, and post filtering
is zero-phase circular multiplication of the spectrum. After synthesis the
period is only *rotated* (integer samples) so the loop point lands on the
quietest adjacent-sample transition, which keeps the file bit-for-bit periodic
and gives a tiny |x[0]-x[-1]| measurement as well. No fades are applied to
loops.
"""
from __future__ import annotations

import json
import math
import time
import wave
import zlib
from pathlib import Path

import numpy as np
from scipy import signal

SR = 44100
PEAK_DBFS = -1.0
SRC = Path(__file__).resolve()
ROOT = SRC.parents[2]
SFX_DIR = ROOT / "assets" / "audio" / "sfx"
MANIFEST_PATH = SRC.parent / "sfx_manifest.json"

REG = {}


def sound(name, loop, dur):
    """Register a generator: name -> (loop flag, spec duration, callable(rng))."""
    def deco(fn):
        REG[name] = (bool(loop), float(dur), fn)
        return fn
    return deco


# --------------------------------------------------------------------- basics
def ns(dur):
    return int(round(dur * SR))


def tv(dur):
    return np.arange(ns(dur), dtype=np.float64) / SR


def rng_for(name):
    return np.random.default_rng(zlib.crc32(name.encode("utf-8")) & 0xFFFFFFFF)


def db2lin(x):
    return 10.0 ** (x / 20.0)


def lin2db(x):
    return 20.0 * math.log10(max(float(x), 1e-12))


def dc_block(x):
    return np.asarray(x, dtype=np.float64) - float(np.mean(x))


def normalize(x, peak_db=PEAK_DBFS):
    x = dc_block(x)
    p = float(np.max(np.abs(x))) if len(x) else 0.0
    if p <= 1e-12:
        return x
    return x * (db2lin(peak_db) / p)


def fade_edges(x, ms_in=2.5, ms_out=4.0):
    """Raised-cosine micro fades (one-shots only)."""
    x = np.array(x, dtype=np.float64, copy=True)
    n = len(x)
    a = min(int(ms_in * SR / 1000.0), n // 2)
    b = min(int(ms_out * SR / 1000.0), n // 2)
    if a > 1:
        x[:a] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(a) / (a - 1.0))
    if b > 1:
        x[n - b:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(b) / (b - 1.0))
    return x


# ------------------------------------------------------------ causal filters
def lp(x, fc, order=2):
    return signal.sosfilt(signal.butter(order, fc, btype="lowpass", fs=SR, output="sos"), x)


def hp(x, fc, order=2):
    return signal.sosfilt(signal.butter(order, fc, btype="highpass", fs=SR, output="sos"), x)


def bp(x, lo, hi, order=2):
    lo = max(lo, 12.0)
    hi = min(hi, SR * 0.45)
    return signal.sosfilt(signal.butter(order, [lo, hi], btype="bandpass", fs=SR, output="sos"), x)


def reso(x, f0, q):
    """Single resonant peak (formants, ringing modes)."""
    b, a = signal.iirpeak(min(f0, SR * 0.45), max(q, 0.5), fs=SR)
    return signal.lfilter(b, a, x)


def soft_clip(x, drive=1.6):
    d = max(float(drive), 1e-6)
    return np.tanh(d * x) / math.tanh(d)


# --------------------------------------------------------------- envelopes
def env_decay(n, tau, attack=0.0015):
    t = np.arange(n) / SR
    e = np.exp(-t / max(tau, 1e-5))
    a = max(1, int(attack * SR))
    if a > 1:
        e[:a] *= np.linspace(0.0, 1.0, a)
    return e


def sweep(n, f0, f1, curve="exp", phase0=0.0):
    t = np.arange(n) / SR
    d = t[-1] if n > 1 else 1.0
    if curve == "exp" and f0 > 0 and f1 > 0:
        f = f0 * (f1 / f0) ** (t / d)
    else:
        f = f0 + (f1 - f0) * (t / d)
    return np.sin(2 * np.pi * np.cumsum(f) / SR + phase0)


def burst(rng, n, tau, lo=None, hi=None, attack=0.0004):
    """Noise burst with exponential decay, optionally band limited."""
    x = rng.standard_normal(n) * env_decay(n, tau, attack)
    if lo is not None and hi is not None:
        x = bp(x, lo, hi)
    elif hi is not None:
        x = lp(x, hi)
    elif lo is not None:
        x = hp(x, lo)
    return x


def mix(*parts):
    n = max(len(p) for p in parts)
    out = np.zeros(n)
    for p in parts:
        out[:len(p)] += p
    return out


def place(dst, pos_s, snip, gain=1.0):
    i = int(round(pos_s * SR))
    if i < 0 or i >= len(dst):
        return
    k = min(len(snip), len(dst) - i)
    dst[i:i + k] += gain * snip[:k]


def add_wrapped(dst, start_sample, snip):
    """Circularly add a snippet -> keeps a loop exactly periodic."""
    n = len(dst)
    s = int(start_sample) % n
    k = min(len(snip), n)
    seg = snip[:k]
    end = s + k
    if end <= n:
        dst[s:end] += seg
    else:
        cut = n - s
        dst[s:] += seg[:cut]
        dst[:k - cut] += seg[cut:]


def room(x, rng, decay=0.25, pre=0.008, lo=250, hi=7000, wet=0.5):
    """Cheap convolution reverb tail (one-shots)."""
    n = max(2, ns(decay * 1.6))
    ir = rng.standard_normal(n) * np.exp(-np.arange(n) / SR / decay)
    ir = bp(ir, lo, hi)
    ir /= max(float(np.max(np.abs(ir))), 1e-9)
    ir = np.concatenate([np.zeros(max(1, int(pre * SR))), ir])
    dry = np.concatenate([x, np.zeros(max(0, n))])
    w = signal.fftconvolve(dry, ir)[:len(dry)]
    pw = float(np.max(np.abs(w)))
    if pw > 1e-9:
        w = w / pw * float(np.max(np.abs(dry)))
    return dry + wet * w


# ------------------------------------------------- periodic (loop) synthesis
def band_mask(f, lo=None, hi=None, edge=0.45):
    """Smooth band limit evaluated on an rfft frequency grid."""
    m = np.ones_like(f)
    ff = np.maximum(f, 1e-6)
    lf = np.log(ff)
    if lo:
        a, b = math.log(lo), math.log(lo * (1.0 + edge))
        m = m * np.clip((lf - a) / (b - a), 0.0, 1.0)
    if hi:
        a, b = math.log(hi * (1.0 - edge)), math.log(hi)
        m = m * np.clip((b - lf) / (b - a), 0.0, 1.0)
    return m * m * (3.0 - 2.0 * m)


def peak_mask(f, f0, q):
    """Log-normal resonance bump, q = f0/bandwidth."""
    lf = np.log(np.maximum(f, 1e-6) / f0)
    w = 1.0 / max(2.0 * q, 1e-3)
    return np.exp(-0.5 * (lf / w) ** 2)


def fft_noise(rng, n, mask):
    """Band-shaped noise built in the frequency domain: exactly periodic."""
    f = np.fft.rfftfreq(n, 1.0 / SR)
    m = mask(f)
    spec = (rng.standard_normal(len(f)) + 1j * rng.standard_normal(len(f))) * m
    spec[0] = 0.0
    if n % 2 == 0:
        spec[-1] = spec[-1].real
    x = np.fft.irfft(spec, n)
    r = math.sqrt(float(np.mean(x * x)))
    return x / r if r > 1e-12 else x


def pnoise(rng, n, lo=None, hi=None, tilt=0.0, edge=0.45):
    def mask(f):
        m = band_mask(f, lo, hi, edge)
        if tilt:
            m = m * (np.maximum(f, 20.0) / 1000.0) ** (-tilt)
        return m
    return fft_noise(rng, n, mask)


def pnoise_multi(rng, n, peaks):
    """Noise shaped by several (center, q, gain) resonances plus a broad base."""
    def mask(f):
        m = 0.05 * band_mask(f, 40.0, 12000.0)
        for (f0, q, g) in peaks:
            m = m + g * peak_mask(f, f0, q)
        return m
    return fft_noise(rng, n, mask)


def pmod(rng, n, lo, hi, depth=1.0, offset=1.0, drive=1.3):
    """Slow, periodic modulation envelope around 'offset'."""
    binw = SR / n
    lo = max(lo, binw)
    e = pnoise(rng, n, lo=lo, hi=hi, edge=0.6)
    return offset + depth * np.tanh(e * drive)


def fft_mag(x, mask):
    n = len(x)
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(n, 1.0 / SR)
    return np.fft.irfft(X * mask(f), n)


def fft_lp(x, fc, order=2):
    return fft_mag(x, lambda f: 1.0 / np.sqrt(1.0 + (f / fc) ** (2 * order)))


def fft_hp(x, fc, order=2):
    return fft_mag(x, lambda f: 1.0 / np.sqrt(1.0 + (fc / np.maximum(f, 1e-6)) ** (2 * order)))


def harmonic_sum(n, fs, f0, amps, phases=None):
    """Harmonics of f0 snapped to a whole number of cycles over n samples."""
    k0 = max(1, int(round(f0 * n / fs)))
    f = k0 * fs / n
    t = np.arange(n) / fs
    out = np.zeros(n)
    for k, a in enumerate(amps, 1):
        if abs(a) < 1e-9:
            continue
        ph = 0.0 if phases is None else phases[(k - 1) % len(phases)]
        out += a * np.cos(2 * np.pi * f * k * t + ph)
    return out


def finish_loop(x, align=True):
    """DC-free, peak normalised, rotated onto its quietest sample transition."""
    x = dc_block(x)
    if align and len(x) > 3:
        d = np.abs(x - np.roll(x, 1))
        x = np.roll(x, -int(np.argmin(d)))
    return normalize(x)


def ring(n, freqs, decays, amps=None, phases=None):
    """Inharmonic/exponential decaying partial bank (one-shots)."""
    t = np.arange(n) / SR
    out = np.zeros(n)
    amps = amps or [1.0 / (i + 1) for i in range(len(freqs))]
    phases = phases or [0.0] * len(freqs)
    for i, (f, d) in enumerate(zip(freqs, decays)):
        if f >= SR * 0.46:
            continue
        out += amps[i] * np.exp(-t / max(d, 1e-4)) * np.sin(2 * np.pi * f * t + phases[i])
    return out


# =============================================================== LOOP SOUNDS
@sound("engine_car_loop", True, 1.0)
def _engine_car(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    f0 = 80.0
    harm = harmonic_sum(n, SR, f0, [1.0, 0.55, 0.34, 0.20, 0.11],
                        [0.0, 0.7, 1.9, 0.4, 2.6])
    lump = 1.0 + 0.22 * np.cos(2 * np.pi * 40.0 * t) + 0.08 * np.cos(2 * np.pi * 120.0 * t + 1.1)
    intake = pnoise(rng, n, lo=70, hi=1600, tilt=0.55)
    intake = intake * (0.55 + 0.35 * np.cos(2 * np.pi * 40.0 * t + 0.5))
    rumble = pnoise(rng, n, lo=25, hi=150, tilt=0.3)
    mech = pnoise(rng, n, lo=900, hi=4200, tilt=0.3) * 0.10
    x = harm * lump * 1.0 + intake * 0.42 + rumble * 0.45 + mech
    x = soft_clip(x, 1.5)
    return fft_lp(finish_loop(x), 9000.0)


@sound("engine_sport_loop", True, 1.0)
def _engine_sport(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    harm = harmonic_sum(n, SR, 110.0, [1.0, 0.85, 0.62, 0.38, 0.22, 0.13],
                        [0.0, 0.5, 1.3, 2.1, 0.9, 2.8])
    sub = harmonic_sum(n, SR, 55.0, [0.55, 0.18, 0.09], [0.0, 1.0, 2.0])
    pulse = 1.0 + 0.30 * np.cos(2 * np.pi * 110.0 * t + 0.8)
    growl = pnoise(rng, n, lo=80, hi=2600, tilt=0.35) * (0.6 + 0.3 * np.cos(2 * np.pi * 55.0 * t))
    edge = pnoise(rng, n, lo=1800, hi=7000, tilt=0.2) * 0.13
    x = harm * pulse + sub + growl * 0.5 + edge
    x = soft_clip(x, 2.4)
    x = fft_lp(x, 5600.0, 2)
    x = x + 0.12 * np.tanh(x * 1.2)
    return finish_loop(x)


@sound("engine_truck_loop", True, 1.0)
def _engine_truck(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    harm = harmonic_sum(n, SR, 55.0, [1.0, 0.52, 0.33, 0.22, 0.14],
                        [0.0, 1.1, 2.4, 0.3, 1.7])
    rumble = pnoise(rng, n, lo=22, hi=180, tilt=0.35) * 0.5
    # diesel clatter: one sharp burst per firing event, wrapped -> periodic
    clat = np.zeros(n)
    for i in range(55):
        m = ns(0.020)
        c = rng.standard_normal(m) * env_decay(m, 0.0035, 0.0002)
        c = bp(c, 1400, 6500)
        add_wrapped(clat, int(i * n / 55 + rng.integers(-20, 21)), c * (0.8 + 0.4 * rng.random()))
    clat = fft_lp(clat / max(np.max(np.abs(clat)), 1e-9), 8000.0)
    rattle = pnoise(rng, n, lo=900, hi=5000, tilt=0.4) * 0.09
    x = harm + rumble + clat * 0.55 + rattle
    x = soft_clip(x, 1.9)
    return fft_lp(finish_loop(x), 10000.0)


@sound("engine_plane_loop", True, 1.0)
def _engine_plane(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    drone = harmonic_sum(n, SR, 95.0, [1.0, 0.45, 0.30, 0.18, 0.10],
                         [0.0, 0.9, 2.0, 0.2, 2.6])
    bladef = harmonic_sum(n, SR, 285.0, [0.30, 0.18, 0.10, 0.06], [0.0, 1.4, 2.2, 0.6])
    rev = pnoise(rng, n, lo=60, hi=9000, tilt=0.55)
    wash = rev * (0.55 + 0.45 * np.cos(2 * np.pi * 95.0 * t + 0.4))
    prop = pnoise(rng, n, lo=70, hi=1100, tilt=0.5) * (1.0 + 0.25 * np.cos(2 * np.pi * 285.0 * t))
    x = drone * 1.0 + bladef + wash * 0.55 + prop * 0.5
    x = soft_clip(x, 1.35)
    return fft_lp(finish_loop(x), 11000.0)


@sound("engine_jet_loop", True, 1.0)
def _engine_jet(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    roar = pnoise(rng, n, lo=200, hi=3000, tilt=0.55)
    roar2 = pnoise_multi(rng, n, [(420.0, 1.2, 0.7), (900.0, 1.5, 0.45), (1700.0, 2.0, 0.3)])
    rumble = pnoise(rng, n, lo=22, hi=140, tilt=0.2) * 0.7
    hiss = pnoise(rng, n, lo=3000, hi=11000, tilt=0.5) * 0.18
    whine_env = 0.75 + 0.25 * np.cos(2 * np.pi * 2.0 * t)
    whine = (harmonic_sum(n, SR, 3200.0, [1.0, 0.5, 0.3], [0.0, 1.0, 2.0])
             * whine_env * 0.10)
    roar = roar * (1.0 + 0.18 * np.cos(2 * np.pi * 7.0 * t))
    x = roar * 0.9 + roar2 * 0.55 + rumble + hiss + whine
    x = soft_clip(x, 1.25)
    return fft_lp(finish_loop(x), 13000.0)


@sound("engine_heli_loop", True, 0.5)
def _engine_heli(rng):
    n = ns(0.5)
    t = np.arange(n) / SR
    rotor = harmonic_sum(n, SR, 22.0, [1.0, 0.62, 0.40, 0.26, 0.16, 0.10, 0.06],
                         [0.0, 0.4, 1.1, 1.9, 0.7, 2.3, 1.4])
    # sharp chop modulation: harmonics of 22 Hz summed toward a pulse train
    mod = np.zeros(n)
    for k in range(1, 16):
        mod += np.cos(2 * np.pi * 22.0 * k * t + 0.3 * k) / (k ** 0.75)
    mod = (mod - mod.min()) / max(mod.max() - mod.min(), 1e-9)
    mod = mod ** 2.2
    chop = pnoise(rng, n, lo=110, hi=5200, tilt=0.5) * (0.18 + 0.82 * mod)
    thump = rotor * (0.35 + 0.65 * mod) * 0.9
    wash = pnoise(rng, n, lo=40, hi=700, tilt=0.3) * 0.4
    x = thump + chop * 1.0 + wash
    x = soft_clip(x, 1.7)
    return fft_lp(finish_loop(x), 9000.0)


@sound("engine_boat_loop", True, 1.0)
def _engine_boat(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    harm = harmonic_sum(n, SR, 70.0, [1.0, 0.62, 0.36, 0.20, 0.10],
                        [0.0, 0.8, 1.6, 0.3, 2.2])
    bub = pnoise(rng, n, lo=180, hi=1400, tilt=0.4)
    bub = bub * pmod(rng, n, 3.0, 14.0, depth=0.55, offset=0.75)
    water = pnoise(rng, n, lo=40, hi=600, tilt=0.4) * 0.4
    putter = 1.0 + 0.35 * np.cos(2 * np.pi * 70.0 * t) + 0.12 * np.cos(2 * np.pi * 35.0 * t + 1.2)
    x = harm * putter * 1.0 + bub * 0.45 + water
    x = soft_clip(x, 1.6)
    return fft_lp(finish_loop(x), 7000.0)


@sound("skid_loop", True, 1.0)
def _skid(rng):
    n = ns(1.0)
    t = np.arange(n) / SR
    def mask(f):
        m = 0.10 * band_mask(f, 200.0, 9000.0)
        for f0, q, g in [(1100.0, 26.0, 1.0), (1700.0, 30.0, 0.55),
                         (1097.0, 40.0, 0.30), (1104.0, 40.0, 0.28),
                         (1694.0, 40.0, 0.20), (2220.0, 30.0, 0.18)]:
            m = m + g * peak_mask(f, f0, q)
        return m
    screech = fft_noise(rng, n, mask)
    wob = 1.0 + 0.20 * np.cos(2 * np.pi * 6.0 * t + 0.4) + 0.10 * np.cos(2 * np.pi * 11.0 * t)
    grit = pnoise(rng, n, lo=2200, hi=9000, tilt=0.3) * 0.16
    grit = grit * (1.0 + 0.5 * np.cos(2 * np.pi * 7.0 * t + 1.0))
    road = pnoise(rng, n, lo=35, hi=320, tilt=0.4) * 0.20
    x = screech * wob + grit + road
    x = soft_clip(x, 1.4)
    return fft_lp(finish_loop(x), 10000.0)


@sound("siren_loop", True, 2.0)
def _siren(rng):
    n = ns(2.0)
    t = np.arange(n) / SR
    T = n / SR
    # f(t) = 600 + 400*(1 - cos(2*pi*t/T)): rises 600 -> 1400 -> 600 exactly once.
    # The phase integral over the loop is 2000 whole cycles, so it is periodic.
    # The loop point is aligned by rotating the carrier phase (not the time base)
    # so the file still *starts* at 600 Hz.
    base = 2 * np.pi * (1000.0 * t - (400.0 * T / (2 * np.pi)) * np.sin(2 * np.pi * t / T))
    grit = pnoise(rng, n, lo=400, hi=5000, tilt=0.4) * 0.05
    body = pnoise(rng, n, lo=90, hi=400, tilt=0.3) * 0.10
    am = 0.7 + 0.3 * np.cos(2 * np.pi * 4.0 * t)
    best = None
    for phi0 in np.linspace(0.0, 2 * np.pi, 36, endpoint=False):
        ph = base + phi0
        x = (np.sin(ph) + 0.22 * np.sin(2 * ph + 0.6) + 0.10 * np.sin(3 * ph + 1.9)
             + grit * am + body)
        x = x + 0.20 * np.roll(x, int(0.09 * SR))
        x = fft_lp(soft_clip(x, 1.5), 9000.0)
        d = abs(x[0] - x[-1])
        if best is None or d < best[0]:
            best = (d, x)
    return finish_loop(best[1], align=False)


@sound("ocean_loop", True, 6.0)
def _ocean(rng):
    n = ns(6.0)
    low = pnoise(rng, n, lo=25, hi=200, tilt=0.25)
    wash = pnoise(rng, n, lo=250, hi=6500, tilt=0.45)
    foam = pnoise(rng, n, lo=2600, hi=13000, tilt=0.1)
    e1 = np.clip(0.5 + 0.62 * pnoise(rng, n, lo=0.17, hi=0.55), 0.02, 1.0)
    e2 = np.clip(0.5 + 0.62 * pnoise(rng, n, lo=0.20, hi=0.75), 0.02, 1.0)
    e3 = np.clip(0.5 + 0.55 * pnoise(rng, n, lo=0.33, hi=1.1), 0.02, 1.0)
    swell = 0.30 + 0.70 * (e1 ** 1.6)
    x = low * 0.55 * swell
    x = x + wash * (0.30 + 0.85 * e1 ** 1.4) * 0.85
    x = x + foam * 0.10 * (e2 ** 3.0)
    x = x + low * 0.25 * e3
    x = soft_clip(x, 1.2)
    return fft_lp(finish_loop(x), 15000.0)


@sound("city_loop", True, 8.0)
def _city(rng):
    n = ns(8.0)
    t = np.arange(n) / SR
    brown = pnoise(rng, n, lo=20, hi=700, tilt=0.95)
    brown = brown * (0.85 + 0.15 * pnoise(rng, n, lo=0.25, hi=1.2))
    traffic = pnoise(rng, n, lo=200, hi=2200, tilt=0.7) * 0.20
    air = pnoise(rng, n, lo=900, hi=9000, tilt=0.8) * 0.09
    x = brown * 1.0 + traffic + air
    # faint far-off tones with slow tremolo
    for f0, g, tr in [(220.0, 0.020, 0.13), (277.0, 0.014, 0.17), (330.0, 0.016, 0.21),
                      (392.0, 0.011, 0.11), (466.0, 0.008, 0.19)]:
        x = x + g * np.sin(2 * np.pi * f0 * t + f0) * (0.6 + 0.4 * np.cos(2 * np.pi * tr * t))
    # distant passing car swells
    sw = np.clip(0.5 + 0.6 * pnoise(rng, n, lo=0.25, hi=1.4), 0.0, 1.0)
    x = x + pnoise(rng, n, lo=150, hi=1600, tilt=0.6) * 0.25 * sw ** 2
    return fft_lp(finish_loop(x), 12000.0)


@sound("wind_loop", True, 6.0)
def _wind(rng):
    n = ns(6.0)
    base = pnoise(rng, n, lo=70, hi=3800, tilt=0.35)
    low = pnoise(rng, n, lo=30, hi=300, tilt=0.3)
    e1 = np.clip(0.5 + 0.65 * pnoise(rng, n, lo=0.17, hi=0.5), 0.0, 1.0)
    e2 = np.clip(0.5 + 0.65 * pnoise(rng, n, lo=0.33, hi=1.3), 0.0, 1.0)
    whistle = fft_noise(rng, n, lambda f: peak_mask(f, 950.0, 9.0) + 0.35 * peak_mask(f, 1500.0, 12.0))
    x = base * (0.35 + 0.75 * e1 ** 1.5)
    x = x + low * 0.5 * (0.4 + 0.6 * e2)
    x = x + whistle * 0.08 * e1 ** 2
    x = soft_clip(x, 1.15)
    return fft_lp(finish_loop(x), 14000.0)


@sound("rain_loop", True, 4.0)
def _rain(rng):
    n = ns(4.0)
    hiss = pnoise(rng, n, lo=1400, hi=15000, tilt=0.25)
    body = pnoise(rng, n, lo=180, hi=1400, tilt=0.4) * 0.30
    x = hiss * (0.85 + 0.15 * pnoise(rng, n, lo=0.75, hi=4.0)) + body
    drops = np.zeros(n)
    for _ in range(320):
        m = ns(0.03)
        d = rng.standard_normal(m) * env_decay(m, 10 ** rng.uniform(-2.4, -1.6), 0.0002)
        d = bp(d, rng.uniform(1200, 3500), rng.uniform(5000, 12000))
        add_wrapped(drops, int(rng.integers(0, n)), d * rng.uniform(0.25, 0.9))
    x = x + drops * 0.5
    return fft_lp(finish_loop(x), 16000.0)


@sound("crickets_loop", True, 4.0)
def _crickets(rng):
    n = ns(4.0)
    x = pnoise(rng, n, lo=250, hi=2500, tilt=0.8) * 0.06
    x = x + pnoise(rng, n, lo=30, hi=200, tilt=0.3) * 0.03
    insects = [(4500.0, 0.0, 0.52, 4), (4320.0, 0.31, 0.47, 5), (4680.0, 0.64, 0.33, 3)]
    for f0, off, period, npulse in insects:
        t0 = off
        while t0 < 4.0:
            chirp = np.zeros(ns(0.13))
            for p in range(npulse):
                m = ns(0.014)
                tt = np.arange(m) / SR
                pulse = np.sin(2 * np.pi * f0 * tt + p * 1.1) * np.sin(np.pi * tt / tt[-1]) ** 2
                place(chirp, p * 0.022, pulse)
            chirp *= env_decay(len(chirp), 0.09, 0.004)
            add_wrapped(x, int(t0 * SR), chirp * (0.55 + 0.45 * rng.random()))
            t0 += period * (1.0 + 0.06 * rng.standard_normal())
    x = soft_clip(x, 1.2)
    return fft_lp(finish_loop(x), 16000.0)


@sound("crowd_loop", True, 6.0)
def _crowd(rng):
    n = ns(6.0)
    vowels = [
        [(720.0, 110.0, 1.0), (1180.0, 150.0, 0.55), (2550.0, 260.0, 0.22)],
        [(520.0, 100.0, 1.0), (1850.0, 200.0, 0.45), (2500.0, 260.0, 0.18)],
        [(300.0, 90.0, 1.0), (2250.0, 220.0, 0.40), (2900.0, 300.0, 0.14)],
        [(580.0, 100.0, 1.0), (880.0, 130.0, 0.60), (2400.0, 280.0, 0.20)],
        [(660.0, 120.0, 1.0), (1720.0, 190.0, 0.35), (2410.0, 300.0, 0.16)],
    ]
    x = np.zeros(n)
    for v in range(9):
        fs = vowels[v % len(vowels)]
        def mask(f, fs=fs):
            m = 0.03 * band_mask(f, 120.0, 5000.0)
            for f0, bw, g in fs:
                m = m + g * peak_mask(f, f0 * (1.0 + 0.03 * v), f0 / bw)
            return m
        src = fft_noise(rng, n, mask)
        syl = pnoise(rng, n, lo=2.2 + 0.4 * v, hi=5.5 + 0.5 * v)
        env = np.clip(0.10 + 1.25 * syl, 0.0, 1.0) ** 0.8
        x = x + src * env * (0.9 - 0.06 * v)
    x = x + np.roll(x, int(0.021 * SR)) * 0.25 + np.roll(x, int(0.037 * SR)) * 0.15
    air = pnoise(rng, n, lo=1500, hi=8000, tilt=0.6) * 0.05
    x = soft_clip((x + air) * 0.6, 1.3)
    return fft_lp(finish_loop(x), 12000.0)


# ============================================================ WEAPONS / HITS
def shifted(x, sec):
    d = int(sec * SR)
    if d <= 0:
        return x
    return np.concatenate([np.zeros(d), x])[:len(x)]


def gunshot(rng, dur, crack_lo=1200, crack_hi=11000, crack_tau=0.0018,
            body_lo=180, body_hi=7000, body_tau=0.022, body_gain=0.9,
            thump_f0=150, thump_f1=70, thump_tau=0.055, thump_gain=0.9,
            tail_lp=5000, tail_tau=0.09, tail_gain=0.30, drive=1.7,
            echo=0.0, echo_gain=0.0, lead=0.0035):
    n = ns(dur)
    out = np.zeros(n)
    m = ns(0.04)
    crack = rng.standard_normal(m) * env_decay(m, crack_tau, 0.00004)
    place(out, lead, bp(crack, crack_lo, crack_hi), 1.25)
    body = rng.standard_normal(n) * env_decay(n, body_tau, 0.0006)
    body = lp(bp(body, body_lo, body_hi), 9000)
    place(out, lead + 0.0012, body, body_gain)
    th = sweep(n, thump_f0, thump_f1, "exp") * env_decay(n, thump_tau, 0.0015)
    place(out, lead + 0.002, th, thump_gain)
    tail = rng.standard_normal(n) * env_decay(n, tail_tau, 0.004)
    place(out, lead + 0.004, lp(tail, tail_lp), tail_gain)
    out = soft_clip(out, drive)
    if echo > 0:
        out = out + echo_gain * shifted(out, echo)
    return out


@sound("shot_pistol", False, 0.35)
def _shot_pistol(rng):
    x = gunshot(rng, 0.35, crack_lo=1200, crack_hi=11000, crack_tau=0.0018,
                body_lo=180, body_hi=7000, body_tau=0.022, body_gain=1.05,
                thump_f0=155, thump_f1=72, thump_tau=0.055, thump_gain=0.60,
                tail_lp=5200, tail_tau=0.085, tail_gain=0.28, drive=1.8,
                echo=0.105, echo_gain=0.10)
    mech = burst(rng, ns(0.02), 0.004, 1800, 7000)
    place(x, 0.085, mech, 0.10)
    return x


@sound("shot_smg", False, 0.22)
def _shot_smg(rng):
    x = gunshot(rng, 0.22, crack_lo=2600, crack_hi=13500, crack_tau=0.0012,
                body_lo=420, body_hi=9500, body_tau=0.011, body_gain=0.85,
                thump_f0=200, thump_f1=105, thump_tau=0.026, thump_gain=0.55,
                tail_lp=7500, tail_tau=0.04, tail_gain=0.20, drive=2.1,
                echo=0.07, echo_gain=0.07)
    return x


@sound("shot_shotgun", False, 0.70)
def _shot_shotgun(rng):
    x = gunshot(rng, 0.70, crack_lo=650, crack_hi=9000, crack_tau=0.0030,
                body_lo=90, body_hi=4500, body_tau=0.070, body_gain=1.20,
                thump_f0=120, thump_f1=42, thump_tau=0.190, thump_gain=0.85,
                tail_lp=2800, tail_tau=0.30, tail_gain=0.40, drive=2.6,
                echo=0.16, echo_gain=0.16)
    place(x, 0.006, sweep(ns(0.20), 62, 40, "exp") * env_decay(ns(0.20), 0.09), 0.35)
    # pump action
    clack = burst(rng, ns(0.05), 0.006, 1400, 6500)
    clack = clack + 0.6 * ring(ns(0.05), [1250.0, 2100.0], [0.02, 0.012], [2.0, 1.0])
    place(x, 0.40, clack, 0.30)
    place(x, 0.46, burst(rng, ns(0.03), 0.005, 900, 4000), 0.16)
    return x


@sound("shot_rifle", False, 0.40)
def _shot_rifle(rng):
    x = gunshot(rng, 0.40, crack_lo=3200, crack_hi=16000, crack_tau=0.0014,
                body_lo=150, body_hi=8000, body_tau=0.030, body_gain=0.95,
                thump_f0=115, thump_f1=58, thump_tau=0.085, thump_gain=0.95,
                tail_lp=4200, tail_tau=0.185, tail_gain=0.42, drive=2.2,
                echo=0.145, echo_gain=0.26)
    # supersonic snap
    snap = rng.standard_normal(ns(0.012)) * env_decay(ns(0.012), 0.0007, 0.00002)
    place(x, 0.0045, bp(snap, 5000, 17000), 1.1)
    return room(x, rng, decay=0.16, pre=0.02, lo=400, hi=6000, wet=0.22)


@sound("rocket_launch", False, 1.20)
def _rocket(rng):
    n = ns(1.2)
    t = np.arange(n) / SR
    src = rng.standard_normal(n)
    bands = [(180.0, 500.0), (500.0, 1200.0), (1200.0, 2600.0), (2600.0, 6000.0)]
    w = [0.26, 0.42, 0.56, 0.44]
    out = np.zeros(n)
    for (lo, hi), tc in zip(bands, w):
        b = bp(rng.standard_normal(n), lo, hi)
        env = np.exp(-((t - tc) / 0.22) ** 2)
        out += b * env
    out *= np.clip(t / 0.02, 0.0, 1.0)
    low = lp(rng.standard_normal(n), 140.0) * np.exp(-t / 0.9) * 1.6
    sub = sweep(n, 90, 34, "exp") * env_decay(n, 0.75, 0.02) * 0.55
    hiss = hp(rng.standard_normal(n), 3000.0) * np.exp(-((t - 0.32) / 0.30) ** 2) * 0.25
    out = out * 1.0 + low + sub + hiss
    out = soft_clip(out * 1.1, 1.9)
    return room(out, rng, decay=0.30, pre=0.015, lo=200, hi=5000, wet=0.20)


@sound("explosion_big", False, 2.50)
def _explosion_big(rng):
    n = ns(2.5)
    t = np.arange(n) / SR
    boom = sweep(n, 95, 26, "exp") * env_decay(n, 0.85, 0.004) * 1.25
    sub = np.sin(2 * np.pi * np.cumsum(np.linspace(52.0, 34.0, n)) / SR) * env_decay(n, 1.1, 0.02)
    blast = lp(bp(rng.standard_normal(n), 40, 9000), 4000.0) * env_decay(n, 0.22, 0.001)
    crack = bp(rng.standard_normal(ns(0.02)), 1500, 15000) * env_decay(ns(0.02), 0.0025, 0.00001)
    out = boom + 0.55 * sub + soft_clip(blast * 2.0, 2.2) * 0.9
    place(out, 0.012, crack, 1.0)
    # crackle / debris
    crk = np.zeros(n)
    for i in range(70):
        pos = 0.10 + (i / 70.0) ** 1.7 * 1.5 + rng.uniform(0, 0.02)
        m = ns(0.05)
        c = bp(rng.standard_normal(m), rng.uniform(900, 2500), rng.uniform(4000, 9000))
        c = c * env_decay(m, rng.uniform(0.004, 0.02), 0.0002)
        place(crk, pos, c, rng.uniform(0.06, 0.30) * (1.0 - pos / 2.2))
    debris = lp(rng.standard_normal(n), 900.0) * env_decay(n, 1.5, 0.05)
    debris *= 0.5 + 0.5 * np.abs(lp(rng.standard_normal(n), 6.0)) * 4.0
    out = out + crk + debris * 0.45
    out = soft_clip(out * 0.9, 1.6)
    return room(out, rng, decay=0.45, pre=0.02, lo=150, hi=4500, wet=0.35)


@sound("explosion_small", False, 1.50)
def _explosion_small(rng):
    n = ns(1.5)
    t = np.arange(n) / SR
    boom = sweep(n, 150, 48, "exp") * env_decay(n, 0.32, 0.003) * 1.1
    blast = lp(bp(rng.standard_normal(n), 60, 11000), 5500.0) * env_decay(n, 0.10, 0.0008)
    crack = bp(rng.standard_normal(ns(0.015)), 2000, 16000) * env_decay(ns(0.015), 0.0018, 0.00001)
    out = boom + soft_clip(blast * 2.4, 2.3) * 0.85
    place(out, 0.008, crack, 0.9)
    crk = np.zeros(n)
    for i in range(34):
        pos = 0.05 + (i / 34.0) ** 1.5 * 0.8 + rng.uniform(0, 0.02)
        m = ns(0.04)
        c = bp(rng.standard_normal(m), rng.uniform(1200, 3000), rng.uniform(5000, 11000))
        c = c * env_decay(m, rng.uniform(0.003, 0.014), 0.0002)
        place(crk, pos, c, rng.uniform(0.08, 0.30))
    debris = lp(rng.standard_normal(n), 1500.0) * env_decay(n, 0.75, 0.03)
    out = out + crk + debris * 0.30
    out = soft_clip(out * 0.95, 1.7)
    return room(out, rng, decay=0.22, pre=0.012, lo=250, hi=6000, wet=0.28)


@sound("impact_concrete", False, 0.25)
def _impact_concrete(rng):
    n = ns(0.25)
    thud = sweep(n, 115, 62, "exp") * env_decay(n, 0.045, 0.0015) * 1.0
    grit = bp(rng.standard_normal(n), 350, 5200) * env_decay(n, 0.018, 0.0004)
    out = thud + grit * 0.8
    for i in range(6):
        m = ns(0.02)
        g = bp(rng.standard_normal(m), 1800, 8000) * env_decay(m, 0.003, 0.0001)
        place(out, 0.006 + rng.uniform(0, 0.06), g, rng.uniform(0.05, 0.18))
    return soft_clip(out, 1.5)


@sound("impact_metal", False, 0.30)
def _impact_metal(rng):
    n = ns(0.30)
    clang = ring(n, [781.0, 1247.0, 1974.0, 2871.0, 4113.0, 5602.0],
                 [0.14, 0.11, 0.085, 0.06, 0.045, 0.03],
                 [1.0, 0.75, 0.55, 0.4, 0.25, 0.15], [0.3, 1.1, 2.4, 0.7, 1.9, 2.9])
    strike = bp(rng.standard_normal(n), 1500, 13000) * env_decay(n, 0.0022, 0.00002)
    thump = sweep(n, 190, 90, "exp") * env_decay(n, 0.03, 0.001)
    out = clang * 0.8 + strike * 0.9 + thump * 0.45
    out = soft_clip(out, 1.4)
    return room(out, rng, decay=0.12, pre=0.006, lo=600, hi=8000, wet=0.18)


@sound("impact_flesh", False, 0.20)
def _impact_flesh(rng):
    n = ns(0.20)
    thud = lp(bp(rng.standard_normal(n), 35, 700), 900.0) * env_decay(n, 0.038, 0.002)
    body = sweep(n, 105, 58, "exp") * env_decay(n, 0.055, 0.002) * 0.55
    slap = lp(bp(rng.standard_normal(n), 400, 2600), 3000.0) * env_decay(n, 0.010, 0.0008)
    out = thud * 0.9 + body + slap * 0.35
    return soft_clip(out, 1.6)


@sound("ricochet", False, 0.50)
def _ricochet(rng):
    n = ns(0.5)
    t = np.arange(n) / SR
    f = 3900.0 * (900.0 / 3900.0) ** (t / t[-1])
    f *= 1.0 + 0.05 * np.sin(2 * np.pi * 27.0 * t) + 0.02 * np.sin(2 * np.pi * 61.0 * t + 1.0)
    ph = 2 * np.pi * np.cumsum(f) / SR
    whine = (np.sin(ph) + 0.30 * np.sin(2 * ph + 0.5) + 0.12 * np.sin(3 * ph + 1.3))
    whine *= env_decay(n, 0.22, 0.002)
    zipn = bp(rng.standard_normal(n), 1200, 9000) * env_decay(n, 0.06, 0.001)
    zipn *= 1.0 + 0.6 * np.sin(2 * np.pi * 180.0 * t)
    crack = bp(rng.standard_normal(ns(0.01)), 2500, 15000) * env_decay(ns(0.01), 0.0015, 0.00001)
    out = whine * 0.75 + zipn * 0.25
    place(out, 0.0, crack, 0.7)
    out = soft_clip(out, 1.3)
    return room(out, rng, decay=0.14, pre=0.01, lo=500, hi=7000, wet=0.20)


@sound("whiz", False, 0.25)
def _whiz(rng):
    n = ns(0.25)
    t = np.arange(n) / SR
    src = rng.standard_normal(n)
    bands = [(500.0, 1100.0), (1100.0, 2300.0), (2300.0, 4200.0), (4200.0, 8000.0)]
    out = np.zeros(n)
    for i, (lo, hi) in enumerate(bands):
        b = bp(src, lo, hi)
        tc = 0.035 + 0.032 * (3 - i)
        out += b * np.exp(-((t - tc) / 0.030) ** 2)
    out *= np.exp(-((t - 0.06) / 0.075) ** 2)
    dopp = sweep(n, 2900.0, 750.0, "exp") * env_decay(n, 0.045, 0.002)
    pop = sweep(n, 240.0, 90.0, "exp") * env_decay(n, 0.028, 0.001)
    out = out * 0.9 + dopp * 0.30 + pop * 0.35
    return soft_clip(out, 1.6)


@sound("step_1", False, 0.12)
def _step1(rng):
    return footstep(rng, 1)


@sound("step_2", False, 0.12)
def _step2(rng):
    return footstep(rng, 2)


@sound("step_3", False, 0.12)
def _step3(rng):
    return footstep(rng, 3)


@sound("step_4", False, 0.12)
def _step4(rng):
    return footstep(rng, 4)


def footstep(rng, i):
    n = ns(0.12)
    j = 0.86 + 0.07 * i
    heel = bp(rng.standard_normal(n), 850 * j, 6200 * j) * env_decay(n, 0.0045, 0.0003)
    scuff = bp(rng.standard_normal(n), 1100 * j, 4800) * env_decay(n, 0.026, 0.0022)
    thud = sweep(n, 135 * j, 68, "exp") * env_decay(n, 0.035, 0.0015)
    out = heel * 0.95 + scuff * 0.55 + thud * 0.55
    for k in range(3):
        m = ns(0.012)
        g = bp(rng.standard_normal(m), 2500, 9000) * env_decay(m, 0.0022, 0.0001)
        place(out, rng.uniform(0.002, 0.05), g, rng.uniform(0.05, 0.16))
    out = lp(out, 11000.0)
    return soft_clip(out, 1.4)


@sound("step_sand_1", False, 0.14)
def _sand1(rng):
    return sandstep(rng, 1)


@sound("step_sand_2", False, 0.14)
def _sand2(rng):
    return sandstep(rng, 2)


@sound("step_sand_3", False, 0.14)
def _sand3(rng):
    return sandstep(rng, 3)


@sound("step_sand_4", False, 0.14)
def _sand4(rng):
    return sandstep(rng, 4)


def sandstep(rng, i):
    n = ns(0.14)
    j = 0.9 + 0.06 * i
    crunch = bp(rng.standard_normal(n), 260 * j, 4600) * env_decay(n, 0.050, 0.013)
    bed = bp(rng.standard_normal(n), 150, 1300) * env_decay(n, 0.080, 0.016)
    sink = lp(bp(rng.standard_normal(n), 55, 320), 420.0) * env_decay(n, 0.055, 0.006)
    out = crunch * 0.70 + bed * 0.70 + sink * 0.45
    for k in range(12):
        m = ns(0.009)
        g = bp(rng.standard_normal(m), 900 * j, 4800) * env_decay(m, 0.0022, 0.0002)
        place(out, abs(rng.normal(0.026, 0.017)), g, rng.uniform(0.03, 0.12))
    out = lp(out, 7000.0)
    return soft_clip(out, 1.35)


# ------------------------------------------------------------------ vehicles
@sound("car_door", False, 0.35)
def _car_door(rng):
    n = ns(0.35)
    latch = bp(rng.standard_normal(n), 1800, 9000) * env_decay(n, 0.0035, 0.0001)
    ringx = ring(n, [418.0, 634.0, 986.0, 1512.0], [0.10, 0.075, 0.05, 0.03],
                 [1.0, 0.7, 0.45, 0.22], [0.2, 1.4, 2.2, 0.8])
    thunk = sweep(n, 120, 58, "exp") * env_decay(n, 0.055, 0.0015)
    body = lp(bp(rng.standard_normal(n), 100, 3000), 3500.0) * env_decay(n, 0.032, 0.002)
    seal = bp(rng.standard_normal(n), 200, 1400) * env_decay(n, 0.045, 0.012)
    out = latch * 0.85 + ringx * 0.45 + thunk * 0.9 + body * 0.5 + seal * 0.25
    place(out, 0.055, burst(rng, ns(0.03), 0.004, 900, 5000), 0.16)
    out = soft_clip(out, 1.5)
    return room(out, rng, decay=0.09, pre=0.008, lo=300, hi=6000, wet=0.15)


@sound("car_start", False, 0.90)
def _car_start(rng):
    n = ns(0.9)
    t = np.arange(n) / SR
    # starter motor: buzzy gear whine + grind, 0 .. 0.52 s
    f_st = 240.0 * (1.0 + 0.06 * np.sin(2 * np.pi * 9.0 * t))
    ph_st = 2 * np.pi * np.cumsum(f_st) / SR
    saw = signal.sawtooth(ph_st)
    grind = bp(rng.standard_normal(n), 250, 3200) * 0.5
    crank_am = 0.55 + 0.45 * np.sign(np.sin(2 * np.pi * 31.0 * t - 0.4))
    starter_env = np.clip((t - 0.01) / 0.03, 0, 1) * np.clip((0.53 - t) / 0.05, 0, 1)
    starter = (saw * 0.55 + grind) * crank_am * starter_env
    starter = lp(starter, 4500.0)
    # engine catch: firing rate ramps 55 -> 135 Hz with wobble
    f_eng = np.interp(t, [0.0, 0.52, 0.62, 0.75, 0.90], [55.0, 58.0, 110.0, 132.0, 126.0])
    ph = 2 * np.pi * np.cumsum(f_eng) / SR
    eng = np.zeros(n)
    for k, a in enumerate([1.0, 0.55, 0.34, 0.20, 0.11], 1):
        eng += a * np.sin(k * ph + 0.4 * k)
    eng *= 0.85 + 0.15 * np.sin(2 * np.pi * 1.6 * t)
    eng_env = np.clip((t - 0.515) / 0.02, 0, 1) * np.clip((0.895 - t) / 0.05, 0, 1)
    intake = bp(rng.standard_normal(n), 120, 2200) * 0.45
    eng = soft_clip((eng + intake) * eng_env, 2.0)
    out = starter * 1.7 + eng * 1.0
    place(out, 0.50, burst(rng, ns(0.06), 0.012, 200, 2500), 0.35)
    return room(out, rng, decay=0.10, pre=0.01, lo=200, hi=5000, wet=0.12)


@sound("horn", False, 0.60)
def _horn(rng):
    n = ns(0.6)
    t = np.arange(n) / SR
    out = np.zeros(n)
    for f0, g in [(415.0, 1.0), (523.0, 0.85)]:
        vib = 1.0 + 0.004 * np.sin(2 * np.pi * 6.5 * t)
        ph = 2 * np.pi * np.cumsum(np.full(n, f0) * vib) / SR
        tone = np.zeros(n)
        for k in range(1, 14, 2):
            tone += np.sin(k * ph) / k
        out += tone * g
    out = lp(out, 3800.0)
    env = np.clip(t / 0.012, 0, 1) * np.clip((0.6 - t) / 0.06, 0, 1)
    out = soft_clip(out * env * 0.7, 2.2)
    out = out + 0.05 * burst(rng, n, 0.01, 1000, 6000)
    return room(out, rng, decay=0.14, pre=0.01, lo=400, hi=5000, wet=0.15)


@sound("crash_1", False, 0.80)
def _crash1(rng):
    return crash(rng, 0.80, 1)


@sound("crash_2", False, 1.00)
def _crash2(rng):
    return crash(rng, 1.00, 2)


@sound("crash_3", False, 1.20)
def _crash3(rng):
    return crash(rng, 1.20, 3)


def crash(rng, dur, seed_i):
    n = ns(dur)
    hit = soft_clip(bp(rng.standard_normal(n), 40, 9000) * env_decay(n, 0.05, 0.0008) * 2.2, 2.4)
    boom = sweep(n, 130, 40, "exp") * env_decay(n, 0.22, 0.002) * 0.9
    out = hit * 0.9 + boom
    # metal crunch: a burst of resonant impacts
    cnt = 14 + 5 * seed_i
    for i in range(cnt):
        pos = rng.uniform(0.0, 0.30) ** 1.2 * 0.6
        m = ns(rng.uniform(0.05, 0.20))
        modes = sorted(rng.uniform(260, 3800, 4))
        c = ring(m, list(modes), [rng.uniform(0.02, 0.11) for _ in modes],
                 list(rng.uniform(0.4, 1.0, 4)))
        c = c + 0.5 * bp(rng.standard_normal(m), 800, 7000) * env_decay(m, 0.012, 0.0004)
        place(out, 0.01 + pos, c, rng.uniform(0.12, 0.40))
    # glass tinkle
    for i in range(55):
        pos = 0.03 + rng.uniform(0.0, 1.0) ** 1.4 * (dur * 0.75)
        m = ns(0.12)
        fq = rng.uniform(2800, 10500)
        shard = ring(m, [fq, fq * 1.51], [rng.uniform(0.02, 0.09), rng.uniform(0.01, 0.05)],
                     [1.0, 0.5])
        place(out, pos, shard, rng.uniform(0.03, 0.16) * max(0.15, 1.0 - pos / dur))
    out = soft_clip(out * 0.8, 1.8)
    return room(out, rng, decay=0.30, pre=0.012, lo=250, hi=7000, wet=0.30)


@sound("glass_break", False, 0.70)
def _glass(rng):
    n = ns(0.7)
    crack = soft_clip(bp(rng.standard_normal(n), 1200, 16000) * env_decay(n, 0.02, 0.0004) * 2.0, 2.2)
    out = crack * 0.9
    for i in range(80):
        pos = rng.uniform(0.0, 1.0) ** 2.0 * 0.55
        m = ns(0.14)
        fq = rng.uniform(3200, 12500)
        shard = ring(m, [fq, fq * 1.48, fq * 2.1],
                     [rng.uniform(0.02, 0.10), rng.uniform(0.012, 0.05), rng.uniform(0.008, 0.03)],
                     [1.0, 0.45, 0.25])
        place(out, 0.004 + pos, shard, rng.uniform(0.04, 0.20))
    bed = hp(rng.standard_normal(n), 6000.0) * env_decay(n, 0.16, 0.002) * 0.10
    out = out + bed
    out = soft_clip(out * 0.85, 1.5)
    return room(out, rng, decay=0.18, pre=0.008, lo=800, hi=9000, wet=0.22)


@sound("tyre_bump", False, 0.20)
def _tyre_bump(rng):
    n = ns(0.2)
    thump = sweep(n, 88, 58, "exp") * env_decay(n, 0.050, 0.0015)
    squish = lp(bp(rng.standard_normal(n), 150, 1100), 1600.0) * env_decay(n, 0.030, 0.004)
    sus = ring(n, [182.0, 331.0], [0.070, 0.045], [1.0, 0.4], [0.4, 1.6])
    out = thump * 1.0 + squish * 0.55 + sus * 0.25
    return soft_clip(out, 1.5)
# ===================================================== BODY / UI / CREATURES
@sound("punch_1", False, 0.15)
def _punch1(rng):
    return punch(rng, 1)


@sound("punch_2", False, 0.15)
def _punch2(rng):
    return punch(rng, 2)


@sound("punch_3", False, 0.15)
def _punch3(rng):
    return punch(rng, 3)


def punch(rng, i):
    n = ns(0.15)
    j = [1.0, 0.88, 1.12][i - 1]
    thud = lp(bp(rng.standard_normal(n), 35, 700), 950.0) * env_decay(n, 0.040, 0.0018)
    body = sweep(n, 112 * j, 62 * j, "exp") * env_decay(n, 0.052, 0.002) * 0.6
    smack = bp(rng.standard_normal(n), 700, 3400) * env_decay(n, 0.011, 0.0007)
    air = bp(rng.standard_normal(n), 300, 1800) * env_decay(n, 0.030, 0.004)
    out = thud * 0.95 + body + smack * 0.45 + air * 0.18
    return soft_clip(out, 1.7)


@sound("body_fall", False, 0.40)
def _body_fall(rng):
    n = ns(0.4)
    thud = sweep(n, 78, 42, "exp") * env_decay(n, 0.095, 0.002) * 1.1
    thump_noise = lp(bp(rng.standard_normal(n), 30, 500), 700.0) * env_decay(n, 0.070, 0.002)
    cloth = bp(rng.standard_normal(n), 400, 3200) * env_decay(n, 0.075, 0.020) * 0.35
    out = thud + thump_noise * 0.7 + cloth
    bounce = np.zeros(ns(0.16))
    place(bounce, 0.0, sweep(ns(0.16), 95, 55, "exp") * env_decay(ns(0.16), 0.05, 0.002), 0.30)
    place(out, 0.115, bounce, 1.0)
    place(out, 0.135, burst(rng, ns(0.04), 0.008, 500, 3500), 0.12)
    return soft_clip(out, 1.5)


@sound("splash", False, 0.80)
def _splash(rng):
    n = ns(0.8)
    t = np.arange(n) / SR
    entry = bp(rng.standard_normal(n), 250, 11000) * env_decay(n, 0.10, 0.0035)
    body = lp(bp(rng.standard_normal(n), 80, 700), 900.0) * env_decay(n, 0.12, 0.006)
    spray = hp(rng.standard_normal(n), 3500.0) * env_decay(n, 0.20, 0.012) * 0.30
    out = soft_clip(entry * 1.6, 1.8) * 0.9 + body * 0.8 + spray
    for i in range(26):
        pos = 0.05 + rng.uniform(0, 1) ** 1.3 * 0.62
        m = ns(rng.uniform(0.03, 0.07))
        tt = np.arange(m) / SR
        f0 = rng.uniform(320, 1400)
        bub = np.sin(2 * np.pi * np.cumsum(f0 * (1 + 2.2 * tt / tt[-1])) / SR)
        bub *= np.sin(np.pi * tt / tt[-1]) ** 2 * rng.uniform(0.05, 0.18)
        place(out, pos, bub, 1.0)
    out = lp(out, 12000.0)
    return soft_clip(out, 1.4)


# ------------------------------------------------------------------------ UI
@sound("ui_click", False, 0.08)
def _ui_click(rng):
    n = ns(0.08)
    click = bp(rng.standard_normal(n), 2200, 12000) * env_decay(n, 0.0018, 0.0002)
    tone = np.sin(2 * np.pi * 2350.0 * np.arange(n) / SR) * env_decay(n, 0.010, 0.002)
    out = click * 0.8 + tone * 0.45
    return soft_clip(out, 1.3)


@sound("ui_hover", False, 0.05)
def _ui_hover(rng):
    n = ns(0.05)
    t = np.arange(n) / SR
    tone = (np.sin(2 * np.pi * 1680.0 * t) + 0.3 * np.sin(2 * np.pi * 3360.0 * t))
    tone *= np.sin(np.pi * t / t[-1]) ** 2
    nz = bp(rng.standard_normal(n), 3000, 9000) * env_decay(n, 0.004, 0.001) * 0.25
    return lp(tone * 0.8 + nz, 9000.0)


@sound("pickup", False, 0.30)
def _pickup(rng):
    n = ns(0.3)
    out = np.zeros(n)
    for i, (f0, pos, dcy, g) in enumerate([(880.0, 0.0, 0.10, 0.9), (1318.5, 0.085, 0.20, 1.0)]):
        m = ns(0.3 - pos)
        tt = np.arange(m) / SR
        note = (np.sin(2 * np.pi * f0 * tt) + 0.35 * np.sin(4 * np.pi * f0 * tt)
                + 0.12 * np.sin(6 * np.pi * f0 * tt))
        note *= np.clip(tt / 0.004, 0, 1) * np.exp(-tt / dcy)
        place(out, pos, note, g)
    out = out + 0.10 * bp(rng.standard_normal(n), 4000, 12000) * env_decay(n, 0.01, 0.0005)
    return soft_clip(out * 0.9, 1.2)


@sound("cash", False, 0.40)
def _cash(rng):
    n = ns(0.4)
    out = np.zeros(n)
    ching = ring(n, [2380.0, 3180.0, 4120.0, 5260.0, 6810.0],
                 [0.16, 0.12, 0.09, 0.07, 0.05],
                 [1.0, 0.7, 0.5, 0.35, 0.2], [0.4, 1.2, 2.1, 0.9, 2.7])
    out = ching * 0.8
    place(out, 0.0, bp(rng.standard_normal(ns(0.03)), 2500, 12000) * env_decay(ns(0.03), 0.003, 0.0002), 0.6)
    place(out, 0.075, ring(ns(0.25), [2860.0, 3940.0], [0.10, 0.06], [1.0, 0.5]), 0.55)
    place(out, 0.070, bp(rng.standard_normal(ns(0.05)), 3000, 14000) * env_decay(ns(0.05), 0.008, 0.0005), 0.35)
    for i in range(4):
        m = ns(0.10)
        fq = rng.uniform(4200, 9000)
        place(out, 0.12 + i * 0.045, ring(m, [fq, fq * 1.47], [0.05, 0.03], [1.0, 0.4]),
              rng.uniform(0.05, 0.14))
    return soft_clip(out, 1.3)


@sound("wanted", False, 0.70)
def _wanted(rng):
    n = ns(0.7)
    out = np.zeros(n)
    for f0, pos, dcy, g in [(622.25, 0.0, 0.16, 1.0), (830.6, 0.24, 0.30, 0.95)]:
        m = ns(0.7 - pos)
        tt = np.arange(m) / SR
        ph = 2 * np.pi * f0 * tt
        tone = np.zeros(m)
        for k, a in enumerate([1.0, 0.62, 0.42, 0.26, 0.16, 0.10], 1):
            tone += a * np.sin(k * ph + 0.3 * k)
        tone *= np.clip(tt / 0.018, 0, 1) * np.exp(-tt / dcy)
        place(out, pos, tone, g)
    swell = lp(bp(rng.standard_normal(n), 200, 4000), 5000.0) * env_decay(n, 0.10, 0.02) * 0.12
    out = soft_clip((out * 0.55 + swell) * 1.0, 2.2)
    return room(out, rng, decay=0.16, pre=0.01, lo=300, hi=5000, wet=0.12)


@sound("cleared", False, 0.60)
def _cleared(rng):
    n = ns(0.6)
    t = np.arange(n) / SR
    out = np.zeros(n)
    for f0, g, dcy in [(783.99, 0.7, 0.30), (1046.5, 1.0, 0.32), (1568.0, 0.55, 0.24),
                       (2093.0, 0.30, 0.18), (3136.0, 0.12, 0.10)]:
        ph = 2 * np.pi * f0 * t
        out += g * np.sin(ph + 0.4 * g) * np.exp(-t / dcy) * np.clip(t / 0.012, 0, 1)
    out = out + 0.05 * bp(rng.standard_normal(n), 5000, 14000) * env_decay(n, 0.01, 0.001)
    out = lp(out, 9000.0)
    return soft_clip(out * 0.7, 1.1)


@sound("radio_tune", False, 0.60)
def _radio_tune(rng):
    n = ns(0.6)
    t = np.arange(n) / SR
    src = rng.standard_normal(n)
    out = np.zeros(n)
    # sweeping band of static
    for lo, hi, tc in [(180.0, 700.0, 0.10), (700.0, 2000.0, 0.25), (2000.0, 5000.0, 0.38),
                       (5000.0, 11000.0, 0.46)]:
        b = bp(src, lo, hi)
        out += b * np.exp(-((t - tc) / 0.13) ** 2)
    out = out * (0.55 + 0.45 * (0.5 + 0.5 * np.sin(2 * np.pi * 37.0 * t)))
    out = out * np.clip((0.56 - t) / 0.06, 0, 1)
    for i in range(9):
        m = ns(0.01)
        place(out, rng.uniform(0.02, 0.5), bp(rng.standard_normal(m), 1500, 9000) * env_decay(m, 0.0015, 0.0001),
              rng.uniform(0.15, 0.5))
    blip = np.sin(2 * np.pi * 940.0 * t) * np.clip((t - 0.47) / 0.02, 0, 1) * np.clip((0.6 - t) / 0.08, 0, 1)
    blip *= 0.35 + 0.25 * np.sin(2 * np.pi * 24.0 * t)
    out = out * 0.7 + blip * 0.35
    out = lp(out, 12000.0)
    return soft_clip(out, 1.4)


# ------------------------------------------------------- formant voice tools
VOWELS = {
    "a": [(730.0, 90.0, 1.0), (1090.0, 110.0, 0.70), (2440.0, 220.0, 0.30), (3400.0, 320.0, 0.10)],
    "e": [(530.0, 80.0, 1.0), (1840.0, 140.0, 0.55), (2480.0, 240.0, 0.22)],
    "i": [(300.0, 70.0, 1.0), (2290.0, 160.0, 0.45), (3010.0, 260.0, 0.18)],
    "o": [(570.0, 80.0, 1.0), (840.0, 100.0, 0.75), (2410.0, 240.0, 0.18)],
    "u": [(330.0, 70.0, 1.0), (900.0, 110.0, 0.55), (2200.0, 240.0, 0.12)],
    "ae": [(660.0, 90.0, 1.0), (1720.0, 140.0, 0.50), (2410.0, 250.0, 0.20)],
    "uh": [(500.0, 85.0, 1.0), (1200.0, 120.0, 0.60), (2400.0, 250.0, 0.15)],
    "oh": [(450.0, 80.0, 1.0), (800.0, 100.0, 0.65), (2600.0, 250.0, 0.15)],
}


def formant_bank(src, specs, scale=1.0):
    out = np.zeros(len(src))
    for f0, bw, g in specs:
        out += g * reso(src, f0 * scale, max(f0 / bw, 1.2))
    return out


def voice_syllable(rng, dur, f0a, f0b, vowel, vib_rate=5.5, vib_depth=0.015,
                   breath=0.12, attack=0.022, release=0.07, rough=0.0,
                   scale=1.0, tilt_lp=6500.0, curve=1.0):
    n = ns(dur)
    t = np.arange(n) / SR
    f = (f0a + (f0b - f0a) * (t / max(t[-1], 1e-6)) ** curve)
    f = f * (1.0 + vib_depth * np.sin(2 * np.pi * vib_rate * t + rng.uniform(0, 6.28)))
    if rough > 0:
        f = f * (1.0 + rough * np.tanh(lp(rng.standard_normal(n), 40.0) * 3.0))
    ph = 2 * np.pi * np.cumsum(f) / SR
    src = signal.sawtooth(ph)
    src = src - 0.75 * lp(src, 480.0)
    voiced = formant_bank(src, VOWELS[vowel], scale)
    air = formant_bank(rng.standard_normal(n), VOWELS[vowel], scale) * breath
    out = voiced + 0.6 * air
    env = (0.5 - 0.5 * np.cos(np.pi * np.clip(t / attack, 0, 1)))
    env *= 0.5 + 0.5 * np.cos(np.pi * np.clip((t - (dur - release)) / release, 0, 1))
    out = lp(out * env, tilt_lp)
    return out


def speak(rng, dur, syllables, f0=150.0, scale=1.0, breath=0.12, rough=0.0,
          consonant=0.10):
    n = ns(dur)
    out = np.zeros(n)
    pos = 0.0
    total = sum(s[0] for s in syllables) + 0.02 * (len(syllables) - 1)
    stretch = (dur - 0.04) / max(total, 1e-6)
    for i, (sd, vowel, pitch_mul) in enumerate(syllables):
        d = sd * stretch
        f0a = f0 * pitch_mul * (1.0 - 0.05 * i / max(len(syllables) - 1, 1))
        f0b = f0a * rng.uniform(0.90, 1.02)
        syl = voice_syllable(rng, d, f0a, f0b, vowel,
                             vib_rate=rng.uniform(4.5, 6.8), vib_depth=0.014,
                             breath=breath, attack=0.020, release=min(0.07, d * 0.45),
                             rough=rough, scale=scale, curve=0.8)
        place(out, pos, syl, 1.0)
        if consonant > 0:
            m = ns(min(0.045, d * 0.4))
            con = bp(rng.standard_normal(m), rng.uniform(900, 2200), rng.uniform(3500, 7000))
            con *= env_decay(m, 0.014, 0.004)
            place(out, pos, con, consonant)
        pos += d + 0.02 * stretch
    return out


@sound("seagull_1", False, 0.60)
def _gull1(rng):
    return seagull(rng, 0.60, 1)


@sound("seagull_2", False, 0.85)
def _gull2(rng):
    return seagull(rng, 0.85, 2)


@sound("seagull_3", False, 1.00)
def _gull3(rng):
    return seagull(rng, 1.00, 3)


def seagull(rng, dur, i):
    n = ns(dur)
    out = np.zeros(n)
    calls = 2 if dur < 0.8 else 3
    span = dur / calls
    for c in range(calls):
        d = span * 0.92
        m = ns(d)
        t = np.arange(m) / SR
        base = (960.0 + 55.0 * i) * rng.uniform(0.95, 1.06)
        f = base * (0.60 ** (t / max(t[-1], 1e-6)))
        f *= 1.0 + 0.035 * np.sin(2 * np.pi * 23.0 * t + c)
        ph = 2 * np.pi * np.cumsum(f) / SR
        src = signal.sawtooth(ph)
        src = src - 0.6 * lp(src, 700.0)
        spec = [(1450.0 * (1 + 0.07 * i), 260.0, 1.0), (2850.0, 520.0, 0.55),
                (4200.0, 800.0, 0.22)]
        v = formant_bank(src, spec) + 0.4 * formant_bank(rng.standard_normal(m), spec)
        env = np.clip(t / 0.018, 0, 1) * np.clip((d - t) / 0.09, 0, 1)
        place(out, c * span, v * env, 0.85 - 0.15 * c)
    out = lp(out, 8000.0)
    return soft_clip(out, 1.5)


@sound("thunder", False, 4.00)
def _thunder(rng):
    n = ns(4.0)
    t = np.arange(n) / SR
    crack = bp(rng.standard_normal(ns(0.30)), 250, 15000) * env_decay(ns(0.30), 0.055, 0.0006)
    crack = lp(soft_clip(crack * 2.0, 2.3), 5200.0)
    out = np.zeros(n)
    place(out, 0.0, crack, 0.50)
    place(out, 0.105, crack, 0.20)
    rumble = np.zeros(n)
    for pos, amp, fc, width in [(0.30, 1.0, 95.0, 0.45), (1.05, 0.85, 70.0, 0.65),
                                (1.95, 0.60, 58.0, 0.85), (2.85, 0.35, 52.0, 0.70)]:
        b = lp(rng.standard_normal(n), fc)
        rumble += amp * b * np.exp(-((t - pos) / width) ** 2)
    rumble = soft_clip(rumble * 1.4, 1.8)
    hit = lp(bp(rng.standard_normal(n), 60, 900), 1100.0) * env_decay(n, 0.55, 0.006)
    sub = np.sin(2 * np.pi * np.cumsum(np.linspace(46.0, 30.0, n)) / SR) * env_decay(n, 1.4, 0.05) * 0.55
    mid = lp(bp(rng.standard_normal(n), 120, 1200), 1400.0) * env_decay(n, 1.2, 0.04) * 0.35
    out = out + rumble * 1.35 + hit * 0.6 + sub + mid
    for i in range(16):
        m = ns(0.06)
        c = bp(rng.standard_normal(m), rng.uniform(300, 1200), rng.uniform(2000, 6000))
        place(out, rng.uniform(0.4, 2.6), c * env_decay(m, 0.006, 0.0005), rng.uniform(0.02, 0.10))
    out = soft_clip(out * 0.9, 1.5)
    return room(out, rng, decay=0.9, pre=0.03, lo=80, hi=3500, wet=0.45)


# ------------------------------------------------------------------ fireworks
@sound("firework_launch", False, 1.80)
def _firework_launch(rng):
    n = ns(1.80)
    out = np.zeros(n)
    # the mortar thump
    m = ns(0.30)
    place(out, 0.0, sweep(m, 150.0, 52.0) * env_decay(m, 0.070, 0.002), 0.9)
    place(out, 0.0, burst(rng, ns(0.20), 0.030, 250.0, 2600.0), 0.55)
    # the shell whining away: a thin whistle that climbs and fades, with airy hiss around it
    w = ns(1.55)
    tw = np.arange(w) / SR
    f = 950.0 * (2500.0 / 950.0) ** (tw / tw[-1])
    ph = 2 * np.pi * np.cumsum(f) / SR
    env = np.clip(tw / 0.05, 0, 1) * np.exp(-tw / 0.55)
    whistle = np.sin(ph) * (0.75 + 0.25 * np.sin(2 * np.pi * 31.0 * tw))
    hiss = lp(rng.standard_normal(w), 220.0) * np.sin(ph + 1.3)
    whoosh = bp(rng.standard_normal(w), 500.0, 4000.0)
    place(out, 0.03, (0.30 * whistle + 2.2 * hiss + 0.10 * whoosh) * env, 1.0)
    out = soft_clip(out * 1.1, 1.4)
    return room(out, rng, decay=0.35, pre=0.02, lo=300, hi=5000, wet=0.25)


@sound("firework_burst", False, 3.20)
def _firework_burst(rng):
    n = ns(3.20)
    t = np.arange(n) / SR
    out = np.zeros(n)
    # the crack of the break, then the body of the report
    place(out, 0.0, burst(rng, ns(0.25), 0.020, 500.0, 9000.0), 0.9)
    place(out, 0.004, burst(rng, ns(0.60), 0.110, 120.0, 1800.0), 0.7)
    # the boom
    m = ns(1.4)
    place(out, 0.0, sweep(m, 105.0, 34.0) * env_decay(m, 0.36, 0.004), 1.0)
    place(out, 0.01, sweep(m, 58.0, 30.0) * env_decay(m, 0.55, 0.01), 0.5)
    # the roll: low noise that comes back as echoes off the buildings and the hills
    roll = np.zeros(n)
    for pos, amp, fc, width in [(0.18, 1.0, 420.0, 0.20), (0.62, 0.6, 300.0, 0.30),
                                (1.25, 0.42, 220.0, 0.42), (2.05, 0.25, 170.0, 0.50)]:
        b = lp(rng.standard_normal(n), fc)
        roll += amp * b * np.exp(-((t - pos) / width) ** 2)
    out = out + soft_clip(roll * 1.2, 1.6) * 0.75
    # a few late crackles of burning stars
    for i in range(14):
        c = burst(rng, ns(0.05), 0.005, rng.uniform(1200, 3000), rng.uniform(4500, 9000))
        place(out, rng.uniform(0.15, 1.6), c, rng.uniform(0.02, 0.08))
    out = soft_clip(out * 0.95, 1.5)
    return room(out, rng, decay=1.1, pre=0.045, lo=70, hi=3200, wet=0.5)


@sound("firework_crackle", False, 2.00)
def _firework_crackle(rng):
    n = ns(2.00)
    t = np.arange(n) / SR
    out = np.zeros(n)
    # hundreds of tiny pops, dense at first and thinning out
    for i in range(420):
        u = rng.random()
        pos = 0.02 + 1.75 * u ** 1.7
        amp = (1.0 - 0.75 * u) * rng.uniform(0.25, 1.0)
        m = ns(rng.uniform(0.004, 0.014))
        lo = rng.uniform(1400, 3800)
        c = burst(rng, m, rng.uniform(0.0008, 0.0030), lo, lo * rng.uniform(1.8, 3.0), 0.0002)
        place(out, pos, c, amp * 0.5)
    # the soft sizzle underneath
    siz = bp(rng.standard_normal(n), 2500.0, 11000.0) * np.exp(-t / 0.7) * np.clip(t / 0.03, 0, 1)
    out = out + siz * 0.06
    out = soft_clip(out * 1.2, 1.4)
    return room(out, rng, decay=0.5, pre=0.02, lo=500, hi=8000, wet=0.3)


# ----------------------------------------------------------- wordless voices
@sound("npc_scream_1", False, 0.70)
def _scream1(rng):
    return scream(rng, 0.70, 470.0, "a", 1.12)


@sound("npc_scream_2", False, 0.55)
def _scream2(rng):
    return scream(rng, 0.55, 395.0, "ae", 1.05)


@sound("npc_scream_3", False, 0.90)
def _scream3(rng):
    return scream(rng, 0.90, 330.0, "a", 1.18)


def scream(rng, dur, f0, vowel, scale):
    n = ns(dur)
    x = voice_syllable(rng, dur, f0 * 1.06, f0 * 0.78, vowel, vib_rate=6.6,
                       vib_depth=0.030, breath=0.30, attack=0.035,
                       release=min(0.22, dur * 0.35), rough=0.045, scale=scale,
                       tilt_lp=6000.0, curve=0.75)
    rasp = bp(rng.standard_normal(n), 900, 3800) * env_decay(n, dur * 0.6, 0.05) * 0.10
    x = soft_clip((x * 1.4 + rasp) * 1.2, 1.6)
    return x


@sound("npc_pain_1", False, 0.30)
def _pain1(rng):
    return speak(rng, 0.30, [(0.16, "uh", 1.0)], f0=210.0, breath=0.16, rough=0.02, consonant=0.08)


@sound("npc_pain_2", False, 0.30)
def _pain2(rng):
    return speak(rng, 0.30, [(0.18, "u", 0.86)], f0=180.0, breath=0.14, rough=0.02, consonant=0.06)


@sound("npc_pain_3", False, 0.30)
def _pain3(rng):
    return speak(rng, 0.30, [(0.15, "o", 1.12)], f0=245.0, breath=0.18, rough=0.03, consonant=0.10)


TALK = {
    1: (0.40, [("a", 1.0), ("e", 0.95)], 148.0, 1.0),
    2: (0.50, [("o", 1.0), ("uh", 0.9), ("i", 1.05)], 132.0, 1.0),
    3: (0.60, [("e", 1.0), ("a", 0.92), ("uh", 1.02)], 165.0, 1.00),
    4: (0.70, [("a", 1.0), ("i", 1.1), ("o", 0.94), ("e", 1.0)], 122.0, 0.98),
    5: (0.45, [("uh", 1.0), ("ae", 1.04)], 196.0, 1.06),
    6: (0.55, [("i", 1.0), ("o", 0.96), ("a", 1.02)], 208.0, 1.10),
    7: (0.65, [("oh", 1.0), ("e", 1.05), ("uh", 0.9), ("a", 0.96)], 138.0, 1.02),
    8: (0.80, [("e", 1.0), ("a", 0.94), ("i", 1.08), ("o", 0.9), ("uh", 1.0)], 176.0, 1.04),
}

for _k, (_dur, _vowels, _f0, _sc) in TALK.items():
    def _mk(k=_k, dur=_dur, vowels=_vowels, f0=_f0, sc=_sc):
        def _gen(rng):
            nsyl = len(vowels)
            sd = (dur - 0.06 - 0.02 * (nsyl - 1)) / nsyl
            syls = [(sd * rng.uniform(0.85, 1.15), v, p) for v, p in vowels]
            x = speak(rng, dur, syls, f0=f0, scale=sc, breath=rng.uniform(0.10, 0.17),
                      rough=0.012, consonant=rng.uniform(0.06, 0.13))
            return soft_clip(x * 1.15, 1.3)
        return _gen
    sound(f"npc_talk_{_k}", False, _dur)(_mk())

def main():
    t0 = time.time()
    SFX_DIR.mkdir(parents=True, exist_ok=True)
    manifest = {}
    rows = []
    for name, (loop, dur, fn) in REG.items():
        t1 = time.time()
        rng = rng_for(name)
        x = np.asarray(fn(rng), dtype=np.float64)
        n_expect = ns(dur)
        if len(x) != n_expect:
            if loop:
                raise RuntimeError(f"{name}: loop length {len(x)} != {n_expect}")
            x = np.pad(x, (0, max(0, n_expect - len(x))))[:n_expect]
        if loop:
            # final circular re-align + peak trim (post-filtering may have moved both);
            # the siren keeps its time origin so the sweep starts at 600 Hz
            x = finish_loop(x, align=(name != "siren_loop"))
        else:
            x = normalize(fade_edges(dc_block(x)), PEAK_DBFS)
        pcm = np.clip(np.round(x * 32767.0), -32768, 32767).astype("<i2")
        with wave.open(str(SFX_DIR / f"{name}.wav"), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(SR)
            w.writeframes(pcm.tobytes())
        xq = pcm.astype(np.float64) / 32768.0
        rms = math.sqrt(float(np.mean(xq * xq)))
        peak = lin2db(float(np.max(np.abs(xq))))
        seam = abs(xq[0] - xq[-1]) / max(rms, 1e-12)
        manifest[name] = {
            "duration_s": round(len(xq) / SR, 4),
            "peak_dbfs": round(peak, 2),
            "rms_dbfs": round(lin2db(rms), 2),
            "loop": bool(loop),
        }
        rows.append((name, len(xq) / SR, loop, peak, lin2db(rms), seam, time.time() - t1))
        print(f"  {name:22s} {len(xq)/SR:5.3f}s  {'loop' if loop else 'once'}  "
              f"peak {peak:6.2f}  rms {lin2db(rms):6.2f}  seam {seam:8.5f}")
    MANIFEST_PATH.write_text(json.dumps(manifest, indent=2, sort_keys=True) + chr(10), encoding="utf-8")
    bad = [r for r in rows if r[3] > -0.95 or r[5] > 0.05]
    print(f"\n{len(rows)} files in {time.time()-t0:.1f}s -> {SFX_DIR}")
    print(f"manifest -> {MANIFEST_PATH}")
    if bad:
        for r in bad:
            print("CHECK FAILED:", r)
        raise SystemExit(1)
    print("all checks passed (peak <= -1 dBFS, loop seams tiny, mono/44.1k/16-bit)")


if __name__ == "__main__":
    main()
