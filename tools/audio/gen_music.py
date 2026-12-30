#!/usr/bin/env python3
"""Neon Tide - procedural radio music generator.

Synthesises all in-car radio beds for the game with numpy/scipy only:
no samples, no downloads, no external audio. Deterministic (fixed RNG seeds,
no arguments), so the checked-in .ogg files can always be rebuilt.

    python3 tools/audio/gen_music.py

Pipeline per track:
    compose (bar based note lists, per-bus mix)  ->
    fold the tail that runs past the loop point back onto the head  ->
    pick the loop seam that best matches level on both sides of the wrap  ->
    master (DC/rumble filter, gentle top-end roll-off, peak normalise)  ->
    16 bit WAV in a temp dir  ->  ffmpeg libvorbis q5  ->  measure + manifest.
"""

import json
import math
import os
import subprocess
import sys
import tempfile
import time
import wave

import numpy as np
from scipy.signal import lfilter

SR = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
MUSIC_DIR = os.path.join(ROOT, "assets", "audio", "music")
MANIFEST = os.path.join(HERE, "music_manifest.json")


# ----------------------------------------------------------------------------
# small helpers
# ----------------------------------------------------------------------------

def to_db(v):
    return 20.0 * math.log10(max(float(abs(v)), 1e-12))


def note_hz(midi):
    return 440.0 * (2.0 ** ((midi - 69) / 12.0))


def rms_of(x):
    if x.size == 0:
        return 0.0
    return float(np.sqrt(np.mean(np.square(x.astype(np.float64)))))


def norm(sig):
    p = float(np.max(np.abs(sig))) if sig.size else 0.0
    if p <= 1e-9:
        return sig
    return sig / p


# ----------------------------------------------------------------------------
# toolkit: band limited wavetable oscillators
# ----------------------------------------------------------------------------

_WT_SIZE = 2048
_wt_cache = {}


def _wavetable(kind, midi, nh_max):
    key = (kind, midi, nh_max)
    cached = _wt_cache.get(key)
    if cached is not None:
        return cached
    f = note_hz(midi)
    nh = int(max(1, min(nh_max, (SR * 0.45) / f)))
    x = np.arange(_WT_SIZE, dtype=np.float64) / _WT_SIZE
    if kind == "sine":
        w = np.sin(2.0 * np.pi * x)
    else:
        k = np.arange(1, nh + 1, dtype=np.float64)
        basis = np.sin(2.0 * np.pi * np.outer(k, x))
        if kind == "saw":
            amps = 1.0 / k
        elif kind == "square":
            amps = np.where((k % 2) == 1, 1.0 / k, 0.0)
        elif kind == "tri":
            amps = np.where((k % 2) == 1, 1.0 / (k * k), 0.0)
            sign = np.where((((k - 1) / 2).astype(int) % 2) == 0, 1.0, -1.0)
            amps = amps * sign
        elif kind == "pluck":
            amps = 1.0 / (k ** 1.35)
        else:
            raise ValueError("unknown waveform " + kind)
        w = (amps[:, None] * basis).sum(axis=0)
    w = w - w.mean()
    p = float(np.max(np.abs(w)))
    if p > 1e-9:
        w = w / p
    _wt_cache[key] = w
    return w


def osc(kind, midi, n, detune=0.0, phase=0.0, nh_max=44, vib=0.0, vib_hz=5.0):
    """Band limited single-cycle table read. detune in cents, vib = depth (frac)."""
    tab = _wavetable(kind, midi, nh_max)
    f = note_hz(midi) * (2.0 ** (detune / 1200.0))
    if vib > 0.0:
        t = np.arange(n, dtype=np.float64) / SR
        ramp = np.minimum(1.0, t / 0.3)
        inst = f * (1.0 + vib * ramp * np.sin(2.0 * np.pi * vib_hz * t))
        ph = phase + np.cumsum(inst) / SR
    else:
        ph = phase + np.arange(n, dtype=np.float64) * (f / SR)
    idx = (ph % 1.0) * _WT_SIZE
    i0 = idx.astype(np.int64)
    i1 = (i0 + 1) % _WT_SIZE
    fr = idx - i0
    i0 = i0 % _WT_SIZE
    a = tab[i0]
    b = tab[i1]
    return a + (b - a) * fr


def adsr(n, a, d, s, r, curve=2.0):
    a = max(1, int(a * SR))
    d = max(1, int(d * SR))
    r = max(1, int(r * SR))
    if a + d + r > n:
        k = float(n) / float(a + d + r)
        a = max(1, int(a * k))
        d = max(1, int(d * k))
        r = max(1, int(r * k))
        while a + d + r > n and (a > 1 or d > 1 or r > 1):
            if a >= d and a >= r and a > 1:
                a -= 1
            elif d >= r and d > 1:
                d -= 1
            elif r > 1:
                r -= 1
            else:
                break
    env = np.empty(n, dtype=np.float64)
    env[:a] = np.linspace(0.0, 1.0, a) ** (1.0 / curve)
    env[a:a + d] = 1.0 + (s - 1.0) * (np.linspace(0.0, 1.0, d) ** curve)
    hold = n - a - d - r
    if hold > 0:
        env[a + d:a + d + hold] = s
    r0 = a + d + max(0, hold)
    tail = n - r0
    if tail > 0:
        env[r0:] = s * (np.linspace(1.0, 0.0, tail) ** curve)
    return env


# ----------------------------------------------------------------------------
# toolkit: filters
# ----------------------------------------------------------------------------

def biquad_coeffs(kind, f0, q=0.707, gain_db=0.0):
    f0 = min(max(f0, 20.0), SR * 0.45)
    w0 = 2.0 * math.pi * f0 / SR
    cw = math.cos(w0)
    sw = math.sin(w0)
    alpha = sw / (2.0 * max(q, 0.05))
    big_a = 10.0 ** (gain_db / 40.0)
    if kind == "lp":
        b = np.array([(1.0 - cw) / 2.0, 1.0 - cw, (1.0 - cw) / 2.0])
        a = np.array([1.0 + alpha, -2.0 * cw, 1.0 - alpha])
    elif kind == "hp":
        b = np.array([(1.0 + cw) / 2.0, -(1.0 + cw), (1.0 + cw) / 2.0])
        a = np.array([1.0 + alpha, -2.0 * cw, 1.0 - alpha])
    elif kind == "bp":
        b = np.array([alpha, 0.0, -alpha])
        a = np.array([1.0 + alpha, -2.0 * cw, 1.0 - alpha])
    elif kind == "hs":
        sq = math.sqrt(big_a)
        b = np.array([big_a * ((big_a + 1) + (big_a - 1) * cw + 2 * sq * alpha),
                      -2 * big_a * ((big_a - 1) + (big_a + 1) * cw),
                      big_a * ((big_a + 1) + (big_a - 1) * cw - 2 * sq * alpha)])
        a = np.array([(big_a + 1) - (big_a - 1) * cw + 2 * sq * alpha,
                      2 * ((big_a - 1) - (big_a + 1) * cw),
                      (big_a + 1) - (big_a - 1) * cw - 2 * sq * alpha])
    elif kind == "peak":
        b = np.array([1.0 + alpha * big_a, -2.0 * cw, 1.0 - alpha * big_a])
        a = np.array([1.0 + alpha / big_a, -2.0 * cw, 1.0 - alpha / big_a])
    else:
        raise ValueError(kind)
    b = b / a[0]
    a = a / a[0]
    return b, a


def biquad(x, kind, f0, q=0.707, gain_db=0.0):
    b, a = biquad_coeffs(kind, f0, q, gain_db)
    return lfilter(b, a, x)


def onepole_lp(x, fc):
    a = math.exp(-2.0 * math.pi * min(max(fc, 5.0), SR * 0.45) / SR)
    return lfilter([1.0 - a], [1.0, -a], x)


def onepole_hp(x, fc):
    return x - onepole_lp(x, fc)


def biquad_sweep(x, f0, f1, n_blocks=48, kind="lp", q=0.85):
    """Time varying biquad: exponential cutoff sweep, coefficients per block."""
    n = len(x)
    y = np.empty(n, dtype=np.float64)
    zi = None
    step = max(64, n // n_blocks)
    for i in range(0, n, step):
        frac = float(i) / float(max(1, n - 1))
        f = f0 * ((f1 / f0) ** frac)
        b, a = biquad_coeffs(kind, f, q)
        seg = x[i:i + step]
        if zi is None:
            scale = seg[0] if len(seg) else 0.0
            zi = np.array([b[1] * scale - a[1] * scale, b[2] * scale - a[2] * scale])
        seg, zi = lfilter(b, a, seg, zi=zi)
        y[i:i + step] = seg
    return y


# ----------------------------------------------------------------------------
# toolkit: Schroeder reverb, delay, sidechain, stereo width
# ----------------------------------------------------------------------------

_COMBS = (1116, 1188, 1277, 1356, 1422, 1491)
_ALLPASS = (556, 441, 341)


def _comb(x, d, g):
    y = np.zeros_like(x)
    for o in range(d):
        y[o::d] = lfilter([1.0], [1.0, -g], x[o::d])
    return y


def _allpass(x, d, g):
    y = np.zeros_like(x)
    for o in range(d):
        y[o::d] = lfilter([-g, 1.0], [1.0, -g], x[o::d])
    return y


class Reverb:
    """Parallel damped-free combs into series allpasses, two decorrelated sides.

    Feedback gain per comb is derived from the requested RT60 so tails are
    predictable; a lowpass on the wet signal keeps it soft rather than bright.
    """

    def __init__(self, rt60=2.4, size=1.0, lp=5200.0, predelay_ms=14.0):
        self.rt60 = rt60
        self.size = size
        self.lp = lp
        self.pre = int(predelay_ms * SR / 1000.0)

    def process(self, x):
        src = np.asarray(x, dtype=np.float64)
        n0 = len(src)
        in_rms = rms_of(src)
        src = np.concatenate([np.zeros(self.pre), src])
        out = np.zeros((len(src), 2), dtype=np.float64)
        for ch in range(2):
            acc = np.zeros(len(src))
            for i, base in enumerate(_COMBS):
                d = int(base * self.size) + ch * 23 + i
                g = 10.0 ** (-3.0 * d / (self.rt60 * SR))
                acc += _comb(src, d, min(g, 0.98))
            acc /= len(_COMBS)
            for i, base in enumerate(_ALLPASS):
                d = int(base * self.size) + ch * 17
                acc = _allpass(acc, d, 0.62)
            acc = biquad(acc, "lp", self.lp)
            acc = biquad(acc, "hp", 160.0)
            out[:, ch] = acc
        wet_rms = rms_of(out)
        if wet_rms > 1e-9 and in_rms > 1e-9:
            out *= 0.95 * in_rms / wet_rms
        return out[:n0].astype(np.float32)


def pingpong(x, delay_s, fb=0.4, taps=4, lp=3200.0):
    x = np.asarray(x, dtype=np.float64)
    n = len(x)
    out = np.zeros((n, 2), dtype=np.float64)
    d = int(delay_s * SR)
    if d <= 0:
        return out.astype(np.float32)
    for k in range(1, taps + 1):
        sh = k * d
        if sh >= n:
            break
        g = (fb ** (k - 1)) * (0.55 ** (k - 1))
        sig = onepole_lp(x[:n - sh], lp)
        if k % 2 == 1:
            out[sh:, 0] += sig * g
            out[sh:, 1] += sig * g * 0.35
        else:
            out[sh:, 1] += sig * g
            out[sh:, 0] += sig * g * 0.35
    return out.astype(np.float32)


def sidechain(n, times, depth=0.3, release=0.14):
    imp = np.zeros(n, dtype=np.float64)
    for t in times:
        i = int(round(t * SR))
        if 0 <= i < n:
            imp[i] = 1.0
    r = math.exp(-1.0 / (release * SR))
    env = lfilter([1.0 - r], [1.0, -r], imp)
    env = np.clip(env, 0.0, 1.0)
    return (1.0 - depth * env).astype(np.float32)


def wide(sig, ms=11.0, gain=1.0):
    d = max(1, int(ms * SR / 1000.0))
    left = np.zeros(len(sig) + d)
    right = np.zeros(len(sig) + d)
    left[:len(sig)] = sig
    right[d:] = sig
    return (np.stack([left, right], axis=1) * gain).astype(np.float32)


# ----------------------------------------------------------------------------
# instruments
# ----------------------------------------------------------------------------

def kick(rng, decay=0.34, f_hi=125.0, f_lo=45.0, click=0.6):
    n = int(0.62 * SR)
    t = np.arange(n) / SR
    f = f_lo + (f_hi - f_lo) * np.exp(-t / 0.032)
    ph = 2.0 * np.pi * np.cumsum(f) / SR
    body = np.sin(ph) * np.exp(-t / decay)
    body += 0.22 * np.sin(2.0 * ph) * np.exp(-t / (decay * 0.35))
    clk = rng.standard_normal(n) * np.exp(-t / 0.005) * click * 0.35
    clk = biquad(clk, "hp", 1800.0)
    s = biquad(body + clk, "lp", 7000.0)
    s = np.tanh(s * 1.15)
    return norm(s).astype(np.float32)


def snare(rng, decay=0.15, body_amt=1.0):
    n = int(0.45 * SR)
    t = np.arange(n) / SR
    nz = rng.standard_normal(n)
    n1 = biquad(nz, "bp", 1800.0, 0.8) * np.exp(-t / decay)
    n2 = biquad(nz, "hp", 5200.0) * np.exp(-t / (decay * 0.45)) * 0.5
    body = (np.sin(2.0 * np.pi * 186.0 * t) + 0.55 * np.sin(2.0 * np.pi * 331.0 * t))
    body = body * np.exp(-t / (decay * 0.55)) * 0.55 * body_amt
    s = biquad(n1 * 0.85 + n2 + body, "lp", 9000.0)
    return norm(s).astype(np.float32)


def clap(rng, decay=0.11):
    n = int(0.4 * SR)
    t = np.arange(n) / SR
    s = np.zeros(n)
    for k, off in enumerate((0.0, 0.009, 0.019, 0.028)):
        i = int(off * SR)
        seg = biquad(rng.standard_normal(n - i), "bp", 1400.0, 0.9)
        seg = seg * np.exp(-np.arange(n - i) / SR / (0.006 + 0.004 * k))
        s[i:] += seg * (1.0 - 0.15 * k)
    s += biquad(rng.standard_normal(n), "bp", 1900.0, 0.6) * np.exp(-t / decay) * 0.5
    s = biquad(s, "lp", 7500.0)
    return norm(s).astype(np.float32)


def hat(rng, decay=0.05, bright=0.6):
    n = int(max(0.09, decay * 4.0) * SR)
    t = np.arange(n) / SR
    nz = rng.standard_normal(n)
    s = biquad(nz, "hp", 6800.0) * np.exp(-t / decay)
    s += biquad(nz, "bp", 9500.0, 1.2) * np.exp(-t / (decay * 0.6)) * bright
    s = biquad(s, "lp", 13500.0)
    return norm(s).astype(np.float32)


def shaker(rng, decay=0.055, bright=0.5):
    n = int(max(0.1, decay * 5.0) * SR)
    t = np.arange(n) / SR
    nz = rng.standard_normal(n)
    env = np.minimum(1.0, t / 0.012) * np.exp(-t / decay)
    s = biquad(nz, "bp", 5600.0, 1.1) * env
    s += 0.4 * biquad(nz, "bp", 8800.0, 1.4) * np.exp(-t / (decay * 0.5))
    s = biquad(s, "lp", 14000.0)
    return norm(s).astype(np.float32)


def conga(rng, midi=50, decay=0.13):
    n = int(0.35 * SR)
    t = np.arange(n) / SR
    f0 = note_hz(midi) * 1.9
    f = f0 * (1.0 + 0.35 * np.exp(-t / 0.02))
    ph = 2.0 * np.pi * np.cumsum(f) / SR
    s = np.sin(ph) * np.exp(-t / decay)
    s += 0.25 * np.sin(2.0 * ph) * np.exp(-t / (decay * 0.5))
    s += biquad(rng.standard_normal(n), "bp", 1500.0, 1.0) * np.exp(-t / 0.006) * 0.3
    s = biquad(s, "lp", 5000.0)
    return norm(s).astype(np.float32)


def rim(rng, decay=0.04):
    n = int(0.13 * SR)
    t = np.arange(n) / SR
    s = biquad(rng.standard_normal(n), "bp", 2100.0, 2.0) * np.exp(-t / decay)
    s += 0.6 * np.sin(2.0 * np.pi * 820.0 * t) * np.exp(-t / 0.012)
    return norm(biquad(s, "lp", 9000.0)).astype(np.float32)


def bass_note(rng, midi, dur, vel=1.0, lp=800.0, sub=0.5, kind="saw"):
    n = max(8, int(dur * SR))
    v = osc(kind, midi, n, phase=rng.random(), nh_max=36)
    v += sub * osc("sine", midi - 12, n, phase=rng.random())
    env = adsr(n, 0.006, 0.16, 0.72, 0.05)
    s = biquad(norm(v) * env, "lp", lp)
    return (norm(s) * vel).astype(np.float32)


def pad_chord(rng, midis, dur, vel=1.0, lp=2200.0, att=0.4, rel=0.9,
              detune=8.0, sub=0.22, shape=1.0):
    n = max(16, int(dur * SR))
    left = np.zeros(n)
    right = np.zeros(n)
    for m in midis:
        for k, d in enumerate((-detune, 0.0, detune)):
            v = osc("saw", m, n, detune=d, phase=rng.random(), nh_max=40)
            pan = -0.5 + 0.5 * k
            left += v * (0.5 - 0.32 * pan)
            right += v * (0.5 + 0.32 * pan)
    if sub > 0.0:
        s = osc("sine", midis[0] - 12, n, phase=0.0)
        left += s * sub
        right += s * sub
    env = adsr(n, att, 0.5, 0.9, rel)
    scale = 1.0 / (len(midis) * 2.3)
    left = biquad(left * env * scale, "lp", lp)
    right = biquad(right * env * scale, "lp", lp)
    st = np.stack([left, right], axis=1) * vel
    if shape != 1.0:
        t = np.arange(n) / SR
        st *= (1.0 + (shape - 1.0) * np.sin(2.0 * np.pi * t / max(dur, 0.1)) ** 2)[:, None]
    return st.astype(np.float32)


def pluck(rng, midi, dur, vel=1.0, lp=3600.0, kind="square"):
    n = max(8, int(dur * SR))
    v = osc(kind, midi, n, phase=rng.random(), nh_max=28)
    v += 0.35 * osc("sine", midi, n, phase=rng.random())
    env = adsr(n, 0.004, dur * 0.55, 0.18, dur * 0.35)
    s = biquad(norm(v) * env, "lp", lp)
    return (norm(s) * vel).astype(np.float32)


def lead_note(rng, midi, dur, vel=1.0, lp=2600.0, kind="saw", vib=0.0035):
    n = max(8, int(dur * SR))
    a = osc(kind, midi, n, detune=-5.0, phase=rng.random(), nh_max=32, vib=vib, vib_hz=5.1)
    b = osc(kind, midi, n, detune=6.0, phase=rng.random(), nh_max=32, vib=vib, vib_hz=4.7)
    env = adsr(n, 0.03, 0.22, 0.78, 0.22)
    left = biquad((a * 0.62 + b * 0.38) * env, "lp", lp)
    right = biquad((a * 0.38 + b * 0.62) * env, "lp", lp)
    st = np.stack([left, right], axis=1)
    return (norm(st) * 0.85 * vel).astype(np.float32)


def ep_note(rng, midi, dur, vel=1.0, lp=3600.0):
    n = max(16, int(dur * SR))
    t = np.arange(n) / SR
    f = note_hz(midi)
    idx = 1.25 * np.exp(-t / 0.28) + 0.16
    car = np.sin(2.0 * np.pi * f * t + idx * np.sin(2.0 * np.pi * 2.0 * f * t))
    car += 0.22 * np.sin(2.0 * np.pi * f * 2.002 * t) * np.exp(-t / 0.12)
    car += 0.10 * np.sin(2.0 * np.pi * f * 0.5 * t) * np.exp(-t / 0.6)
    env = adsr(n, 0.008, 1.2, 0.22, 0.45)
    s = biquad(car * env, "lp", lp)
    return (norm(s) * vel).astype(np.float32)


def mallet(rng, midi, dur, vel=1.0, lp=5000.0):
    n = max(16, int(dur * SR))
    t = np.arange(n) / SR
    f = note_hz(midi)
    s = np.sin(2.0 * np.pi * f * t) * np.exp(-t / 0.17)
    s += 0.35 * np.sin(2.0 * np.pi * f * 3.98 * t) * np.exp(-t / 0.05)
    s += 0.08 * np.sin(2.0 * np.pi * f * 9.9 * t) * np.exp(-t / 0.02)
    s = np.minimum(1.0, t / 0.004) * s
    return (norm(biquad(s, "lp", lp)) * vel).astype(np.float32)


def stab(rng, midis, dur, vel=1.0, lp=3000.0, width_ms=9.0):
    n = max(8, int(dur * SR))
    m = np.zeros(n)
    for j, mi in enumerate(midis):
        m += osc("saw", mi, n, detune=(-5.0 if j % 2 else 5.0), phase=rng.random(), nh_max=30)
    env = adsr(n, 0.003, dur * 0.7, 0.12, dur * 0.3)
    s = norm(biquad(norm(m) * env, "lp", lp))
    return (wide(s, width_ms, 0.8) * vel).astype(np.float32)


def bell(rng, midi, dur, vel=1.0, lp=5200.0):
    n = max(16, int(dur * SR))
    t = np.arange(n) / SR
    f = note_hz(midi)
    s = np.sin(2.0 * np.pi * f * t) * np.exp(-t / (dur * 0.45))
    s += 0.30 * np.sin(2.0 * np.pi * f * 2.01 * t) * np.exp(-t / (dur * 0.22))
    s += 0.10 * np.sin(2.0 * np.pi * f * 3.02 * t) * np.exp(-t / (dur * 0.12))
    s = np.minimum(1.0, t / 0.012) * s
    return (norm(biquad(s, "lp", lp)) * vel).astype(np.float32)


def crackle(rng, n, density=150.0, level=0.03):
    out = np.zeros(n)
    count = int(density * n / SR)
    if count > 0:
        pos = rng.integers(0, max(1, n - 4), size=count)
        amp = (rng.uniform(0.2, 1.0, count) ** 2.0) * level
        for p, a in zip(pos, amp):
            out[p] += a
            out[p + 1] -= a * 0.6
            out[p + 2] += a * 0.3
    out = biquad(out, "lp", 4200.0)
    hiss = biquad(rng.standard_normal(n), "bp", 3000.0, 0.5) * level * 0.28
    return (out + hiss).astype(np.float32)


# ----------------------------------------------------------------------------
# mix
# ----------------------------------------------------------------------------

class Mix:
    def __init__(self, n, buses):
        self.n = n
        self.buf = {b: np.zeros((n, 2), dtype=np.float32) for b in buses}
        self.send = np.zeros(n, dtype=np.float32)

    def add(self, bus, sig, t, gain=1.0, pan=0.0, send=0.0):
        i = int(round(t * SR))
        if i < 0:
            sig = sig[-i:]
            i = 0
        if i >= self.n or len(sig) == 0:
            return
        m = min(len(sig), self.n - i)
        s = sig[:m]
        dst = self.buf[bus]
        if s.ndim == 1:
            th = (pan + 1.0) * math.pi / 4.0
            lg = math.cos(th) * math.sqrt(2.0) * gain
            rg = math.sin(th) * math.sqrt(2.0) * gain
            dst[i:i + m, 0] += s * lg
            dst[i:i + m, 1] += s * rg
        else:
            dst[i:i + m, 0] += s[:, 0] * gain
            dst[i:i + m, 1] += s[:, 1] * gain
        if send > 0.0:
            mono = s if s.ndim == 1 else 0.5 * (s[:, 0] + s[:, 1])
            self.send[i:i + m] += mono * (gain * send)

    def shape(self, bus, curve):
        self.buf[bus] *= np.asarray(curve, dtype=np.float32)[:, None]

    def curve(self, points, bar_s):
        xs = [p[0] * bar_s for p in points]
        ys = [p[1] for p in points]
        return np.interp(np.arange(self.n) / SR, xs, ys).astype(np.float32)

    def mixdown(self, gains):
        out = np.zeros((self.n, 2), dtype=np.float32)
        for b, g in gains.items():
            out += self.buf[b] * g
        return out


# ----------------------------------------------------------------------------
# track: radio_neon_drive  (synthwave, A minor, 100 BPM, 32 bars)
# ----------------------------------------------------------------------------

def track_neon_drive():
    bpm, bars, bpb = 100.0, 32, 4
    spb = 60.0 / bpm
    bar_s = bpb * spb
    L = int(round(bars * bar_s * SR))
    n = L + int(3.5 * SR)
    rng = np.random.default_rng(1001)
    mx = Mix(n, ("drums", "snr", "bass", "pad", "arp", "lead"))

    def T(bar, beat=0.0):
        return (bar * bpb + beat) * spb

    snr_times = []
    prog = [
        (45, [57, 60, 64, 69]),   # Am
        (41, [53, 57, 60, 65]),   # F
        (48, [55, 60, 64, 67]),   # C
        (43, [55, 59, 62, 67]),   # G
    ]

    for bar in range(bars):
        root, midis = prog[bar % 4]
        p = pad_chord(rng, midis, bar_s * 1.05, vel=0.9, lp=2050.0, att=0.22, rel=1.0)
        mx.add("pad", p, T(bar), gain=0.70, send=0.45)
        if bar >= 16:
            p2 = pad_chord(rng, [m + 12 for m in midis[:3]], bar_s * 1.0,
                           vel=0.45, lp=2600.0, att=0.5, rel=1.2, sub=0.0)
            mx.add("pad", p2, T(bar), gain=0.32, send=0.5)

        offs = [0, 0, 12, 0, 7, 12, 0, 7]
        for i, off in enumerate(offs):
            v = 1.0 if i % 2 == 0 else 0.82
            s = bass_note(rng, root + off, 0.5 * spb * 0.9, vel=v, lp=760.0)
            mx.add("bass", s, T(bar, i * 0.5), gain=0.44, send=0.04)

        ksteps = [0.0, 2.0]
        if bar % 2 == 1:
            ksteps.append(3.5)
        if bar % 4 == 2:
            ksteps.append(1.75)
        for b in ksteps:
            v = 0.95 if b == 0.0 else rng.uniform(0.74, 0.9)
            mx.add("drums", kick(rng), T(bar, b), gain=0.66 * v)
        for b in (1.0, 3.0):
            v = rng.uniform(0.86, 1.0)
            mx.add("snr", snare(rng), T(bar, b), gain=0.55 * v)
            snr_times.append(T(bar, b))
        for i in range(8):
            acc = 1.0 if i % 2 == 0 else 0.6
            v = acc * rng.uniform(0.82, 1.05)
            mx.add("drums", hat(rng, 0.042), T(bar, i * 0.5), gain=0.19 * v, pan=0.24)
        if bar % 2 == 0:
            mx.add("drums", hat(rng, 0.26, 0.9), T(bar, 3.5), gain=0.17, pan=-0.2)

        if bar >= 2:
            tones = [midis[0] + 12, midis[1] + 12, midis[2] + 12,
                     midis[0] + 24, midis[1] + 24]
            pat = [0, 1, 2, 3, 4, 3, 2, 1]
            for i in range(16):
                m = tones[pat[i % 8]]
                v = 0.85 if i % 4 == 0 else 0.55
                s = pluck(rng, m, 0.26, lp=3200.0, kind="square")
                mx.add("arp", s, T(bar, i * 0.25), gain=0.15 * v,
                       pan=(-0.3 if i % 2 else 0.3), send=0.28)

    motif = [
        [(0.0, 1.4, 76), (1.5, 0.45, 74), (2.0, 0.9, 72), (3.0, 0.9, 69)],
        [(0.0, 0.9, 69), (1.0, 0.45, 72), (1.5, 0.45, 74), (2.0, 1.4, 76)],
        [(0.0, 0.9, 79), (1.0, 0.45, 76), (1.5, 0.45, 74), (2.0, 0.9, 72), (3.0, 0.9, 74)],
        [(0.0, 2.8, 76)],
        [(0.0, 0.9, 81), (1.0, 0.9, 79), (2.0, 0.9, 76), (3.0, 0.9, 74)],
        [(0.0, 0.9, 72), (1.0, 0.9, 74), (2.0, 1.8, 76)],
        [(0.0, 0.45, 74), (0.5, 0.45, 72), (1.0, 0.9, 69), (2.0, 1.8, 72)],
        [(0.0, 3.4, 69)],
    ]
    for rep in range(3):
        for bi, phrase in enumerate(motif):
            bar = 8 + rep * 8 + bi
            if bar >= bars:
                continue
            for (bt, dur, m) in phrase:
                v = 0.92 if bi == 0 else 0.85
                s = lead_note(rng, m, dur * spb, vel=v, lp=2400.0)
                mx.add("lead", s, T(bar, bt), gain=0.30, send=0.26)
                if rep == 2 and bar >= 24:
                    s2 = lead_note(rng, m - 12, dur * spb, vel=0.4, lp=1800.0)
                    mx.add("lead", s2, T(bar, bt), gain=0.14, send=0.2)

    mx.shape("drums", mx.curve([(0, 0.7), (7.9, 0.75), (8.0, 0.9), (15.9, 0.92),
                                (16.0, 1.0), (32, 1.0)], bar_s))
    mx.shape("snr", mx.curve([(0, 0.0), (3.9, 0.0), (4.0, 0.55), (7.9, 0.7),
                              (8.0, 0.9), (32, 1.0)], bar_s))
    mx.shape("pad", mx.curve([(0, 0.78), (8, 0.95), (16, 1.0), (32, 1.0)], bar_s))
    mx.shape("arp", mx.curve([(1.6, 0.0), (3.0, 0.75), (8.0, 1.0), (32, 1.0)], bar_s))
    mx.shape("lead", mx.curve([(7.4, 0.0), (8.2, 1.0), (32, 1.0)], bar_s))

    out = mx.mixdown({"drums": 1.0, "snr": 1.0, "bass": 1.0, "pad": 1.0,
                      "arp": 1.0, "lead": 1.0})
    wet = Reverb(rt60=2.5, size=1.0, lp=5000.0).process(mx.send) * 0.5
    out += wet

    snr_mono = 0.5 * (mx.buf["snr"][:, 0] + mx.buf["snr"][:, 1])
    gate = np.zeros(n, dtype=np.float32)
    for t in snr_times:
        i = int(round(t * SR))
        hold = int(0.20 * SR)
        fall = int(0.06 * SR)
        seg = np.concatenate([np.ones(hold), np.linspace(1.0, 0.0, fall) ** 1.6])
        j = min(n, i + len(seg))
        gate[i:j] = np.maximum(gate[i:j], seg[:j - i].astype(np.float32))
    gated = Reverb(rt60=0.85, size=0.85, lp=6500.0, predelay_ms=6.0).process(snr_mono * 1.6)
    out += gated * gate[:, None] * 0.55

    dly_src = 0.7 * (0.5 * (mx.buf["arp"][:, 0] + mx.buf["arp"][:, 1]))
    dly_src = dly_src + 0.5 * (0.5 * (mx.buf["lead"][:, 0] + mx.buf["lead"][:, 1]))
    out += pingpong(dly_src, 0.75 * spb, fb=0.42, taps=4) * 0.5
    return out, bpm, bars, L, None


# ----------------------------------------------------------------------------
# track: radio_sunset_boulevard  (chillwave / lo-fi, F major, 84 BPM, 24 bars)
# ----------------------------------------------------------------------------

def track_sunset_boulevard():
    bpm, bars, bpb = 84.0, 24, 4
    spb = 60.0 / bpm
    bar_s = bpb * spb
    L = int(round(bars * bar_s * SR))
    n = L + int(3.5 * SR)
    rng = np.random.default_rng(2002)
    mx = Mix(n, ("drums", "bass", "keys", "mel", "fx"))

    def T(bar, beat=0.0):
        return (bar * bpb + beat) * spb

    def sw(i, amt=0.055):
        return i * 0.25 + (amt if i % 2 else 0.0)

    prog = [
        (41, [53, 57, 60, 64]),   # Fmaj7
        (45, [57, 60, 64, 67]),   # Am7
        (38, [50, 53, 57, 60]),   # Dm7
        (34, [46, 50, 53, 57]),   # Bbmaj7
    ]

    kick_times = []
    for bar in range(bars):
        root, midis = prog[bar % 4]
        for k, m in enumerate(midis):
            v = 1.0 if k == 0 else 0.82
            e = ep_note(rng, m, 1.9, vel=v, lp=4300.0)
            pan = -0.42 + 0.28 * k
            mx.add("keys", e, T(bar, 0.0) + 0.013 * k, gain=0.14, pan=pan, send=0.45)
        for step, dur, g in ((5, 1.1, 0.55), (8, 1.5, 0.75), (12, 0.9, 0.45), (14, 0.8, 0.35)):
            for k, m in enumerate(midis[1:]):
                e = ep_note(rng, m, dur, vel=0.7, lp=3500.0)
                mx.add("keys", e, T(bar) + sw(step) * spb + 0.011 * k,
                       gain=0.105 * g, pan=(-0.4 + 0.3 * k), send=0.5)

        for step, dur, v in ((0, 1.9, 1.0), (10, 1.4, 0.8)):
            s = bass_note(rng, root, dur * spb, vel=v, lp=420.0, sub=0.85, kind="sine")
            mx.add("bass", s, T(bar) + sw(step) * spb, gain=0.44, send=0.0)

        for step in (0, 7, 10):
            v = 1.0 if step == 0 else rng.uniform(0.6, 0.8)
            t = T(bar) + sw(step) * spb
            mx.add("drums", kick(rng, decay=0.30, f_hi=110.0, f_lo=42.0, click=0.35),
                   t, gain=0.60 * v)
            kick_times.append(t)
        for step in (4, 12):
            v = rng.uniform(0.75, 0.9)
            t = T(bar) + sw(step) * spb
            mx.add("drums", snare(rng, 0.12, body_amt=0.7), t, gain=0.24 * v, send=0.45)
            mx.add("drums", rim(rng), t, gain=0.10 * v, pan=0.25)
        if bar % 2 == 1:
            t = T(bar) + sw(14) * spb
            mx.add("drums", snare(rng, 0.10, body_amt=0.5), t, gain=0.09, send=0.3)
        for i in range(8):
            acc = 0.95 if i % 2 == 0 else 0.55
            v = acc * rng.uniform(0.8, 1.05)
            mx.add("drums", hat(rng, 0.038, 0.45), T(bar) + sw(i * 2) * spb,
                   gain=0.14 * v, pan=0.3)
        for i in (3, 11):
            mx.add("drums", hat(rng, 0.030, 0.35), T(bar) + sw(i) * spb,
                   gain=0.05, pan=-0.3)

    mel = [
        [(0.0, 1.7, 72), (2.2, 1.0, 69)],
        [(0.0, 1.4, 65), (1.6, 1.2, 67)],
        [(0.0, 2.6, 72)],
        [(0.0, 1.2, 69), (1.5, 2.0, 65)],
    ]
    for rep in range(2):
        for bi, phrase in enumerate(mel):
            bar = 8 + rep * 4 + bi
            for (bt, dur, m) in phrase:
                e = ep_note(rng, m, dur * spb, vel=0.8, lp=3200.0)
                mx.add("mel", e, T(bar, bt), gain=0.22, pan=-0.1, send=0.55)
                b = bell(rng, m + 12, dur * spb * 0.9, vel=0.35)
                mx.add("mel", b, T(bar, bt), gain=0.08, pan=0.25, send=0.6)

    mx.add("fx", crackle(rng, n, density=170.0, level=0.022), 0.0, gain=1.6, send=0.0)

    duck = sidechain(n, kick_times, depth=0.26, release=0.13)
    mx.shape("keys", duck)
    mx.shape("bass", duck)
    mx.shape("drums", mx.curve([(0, 0.0), (1.6, 0.0), (3.0, 0.95), (20.0, 1.0),
                                (24, 1.0)], bar_s))
    mx.shape("mel", mx.curve([(7.4, 0.0), (8.4, 1.0), (16, 1.0), (17, 0.0), (24, 0.0)], bar_s))

    out = mx.mixdown({"drums": 1.0, "bass": 1.0, "keys": 1.0, "mel": 1.0, "fx": 1.0})
    wet = Reverb(rt60=2.8, size=1.0, lp=4200.0).process(mx.send) * 0.55
    out += wet
    out += pingpong(0.6 * (0.5 * (mx.buf["mel"][:, 0] + mx.buf["mel"][:, 1])),
                    0.75 * spb, fb=0.35, taps=3) * 0.4
    return out, bpm, bars, L, None


# ----------------------------------------------------------------------------
# track: radio_marea  (latin electro / dembow, D minor, 96 BPM, 24 bars)
# ----------------------------------------------------------------------------

def track_marea():
    bpm, bars, bpb = 96.0, 24, 4
    spb = 60.0 / bpm
    bar_s = bpb * spb
    L = int(round(bars * bar_s * SR))
    n = L + int(3.5 * SR)
    rng = np.random.default_rng(3003)
    mx = Mix(n, ("drums", "perc", "bass", "chords", "lead"))

    def T(bar, beat=0.0):
        return (bar * bpb + beat) * spb

    prog = [
        (38, [50, 53, 57]),        # Dm
        (34, [46, 50, 53]),        # Bb
        (43, [43, 46, 50]),        # Gm
        (33, [45, 49, 52]),        # A7  (A C# E, dominant colour)
    ]

    for bar in range(bars):
        root, midis = prog[bar % 4]
        # dembow: kick on 1 and 3, snare on the off-beat 16ths
        for step in (0, 8):
            v = 1.0 if step == 0 else 0.9
            mx.add("drums", kick(rng, decay=0.30, f_hi=115.0, f_lo=44.0),
                   T(bar) + step * 0.25 * spb, gain=0.58 * v)
        if bar % 2 == 1:
            mx.add("drums", kick(rng, decay=0.22), T(bar) + 11 * 0.25 * spb,
                   gain=0.24)
        for step in (3, 6, 11, 14):
            v = 1.0 if step in (3, 11) else 0.72
            v *= rng.uniform(0.9, 1.0)
            mx.add("drums", snare(rng, 0.12, body_amt=0.55),
                   T(bar) + step * 0.25 * spb, gain=0.30 * v, send=0.3)
        for step in (3, 11):
            mx.add("perc", clap(rng), T(bar) + step * 0.25 * spb, gain=0.24, send=0.35)
        for i in range(16):
            acc = 1.0 if i % 4 == 0 else (0.7 if i % 2 == 0 else 0.45)
            v = acc * rng.uniform(0.82, 1.05)
            mx.add("perc", shaker(rng, 0.05), T(bar) + i * 0.25 * spb,
                   gain=0.17 * v, pan=0.32)
        for step, m in ((2, 50), (7, 53), (10, 47), (13, 50)):
            v = rng.uniform(0.7, 0.95)
            mx.add("perc", conga(rng, m), T(bar) + step * 0.25 * spb,
                   gain=0.20 * v, pan=-0.28, send=0.25)
        for step in (4, 12):
            mx.add("perc", rim(rng), T(bar) + step * 0.25 * spb, gain=0.11, pan=0.2)

        # bass: off-beat plucks with a held sub on the downbeat
        mx.add("bass", bass_note(rng, root, 1.1 * spb, vel=0.9, lp=320.0,
                                 sub=0.0, kind="sine"), T(bar), gain=0.42)
        for step, off in ((3, 0), (6, 12), (8, 0), (11, 7), (14, 12)):
            s = bass_note(rng, root + off, 0.22 * spb, vel=0.9, lp=900.0, sub=0.4)
            mx.add("bass", s, T(bar) + step * 0.25 * spb, gain=0.30)

        for step in (2, 5, 10, 13):
            s = stab(rng, [m + 12 for m in midis], 0.16, vel=0.8, lp=3400.0, width_ms=7.0)
            mx.add("chords", s, T(bar) + step * 0.25 * spb, gain=0.30, send=0.3)

    phrase = [
        [(0.75, 0.25, 69), (1.0, 0.5, 74), (1.5, 0.5, 77), (2.5, 0.75, 81), (3.5, 0.5, 79)],
        [(0.0, 0.75, 77), (1.0, 0.5, 74), (1.5, 0.5, 72), (2.5, 1.0, 74), (3.75, 0.25, 77)],
        [(0.0, 0.5, 79), (1.0, 0.5, 74), (1.5, 0.5, 70), (2.5, 0.75, 74), (3.5, 0.5, 79)],
        [(0.0, 0.75, 81), (1.0, 0.5, 76), (1.5, 0.5, 73), (2.5, 1.2, 76)],
    ]
    for rep in range(2):
        base = 4 + rep * 8
        for bi, ph in enumerate(phrase):
            bar = base + bi
            if bar >= bars:
                continue
            for (bt, dur, m) in ph:
                v = 0.95 if bt == 0.0 else 0.8
                s = mallet(rng, m, max(0.3, dur * spb * 1.6), vel=v, lp=5200.0)
                mx.add("lead", s, T(bar, bt), gain=0.30, pan=0.08, send=0.3)
    for rep in range(2):
        base = 16 + rep * 4
        for bi, ph in enumerate(phrase[:2]):
            bar = base + bi
            if bar >= bars:
                continue
            for (bt, dur, m) in ph:
                s = mallet(rng, m, max(0.3, dur * spb * 1.5), vel=0.75, lp=4600.0)
                mx.add("lead", s, T(bar, bt), gain=0.21, pan=-0.1, send=0.35)

    mx.shape("drums", mx.curve([(0, 0.55), (3.9, 0.6), (4.0, 0.95), (15.9, 1.0),
                                (16.0, 0.9), (24, 1.0)], bar_s))
    mx.shape("perc", mx.curve([(0, 0.4), (1.9, 0.5), (2.0, 0.9), (24, 1.0)], bar_s))
    mx.shape("chords", mx.curve([(0, 0.4), (4, 1.0), (24, 1.0)], bar_s))
    mx.shape("lead", mx.curve([(3.5, 0.0), (4.2, 1.0), (11.5, 1.0), (12.3, 0.0),
                               (15.5, 0.0), (16.5, 1.0), (24, 1.0)], bar_s))

    out = mx.mixdown({"drums": 1.0, "perc": 1.0, "bass": 1.0, "chords": 1.0, "lead": 1.0})
    wet = Reverb(rt60=1.9, size=1.0, lp=5200.0).process(mx.send) * 0.45
    out += wet
    out += pingpong(0.55 * (0.5 * (mx.buf["lead"][:, 0] + mx.buf["lead"][:, 1])),
                    0.75 * spb, fb=0.33, taps=3) * 0.45
    return out, bpm, bars, L, None


# ----------------------------------------------------------------------------
# track: radio_night_race  (driving electro, E minor, 128 BPM, 32 bars)
# ----------------------------------------------------------------------------

def track_night_race():
    bpm, bars, bpb = 128.0, 32, 4
    spb = 60.0 / bpm
    bar_s = bpb * spb
    L = int(round(bars * bar_s * SR))
    n = L + int(3.5 * SR)
    rng = np.random.default_rng(4004)
    mx = Mix(n, ("drums", "bass", "pad", "stabs", "lead", "fx"))

    def T(bar, beat=0.0):
        return (bar * bpb + beat) * spb

    prog = [
        (40, [52, 55, 59]),   # Em
        (36, [48, 52, 55]),   # C
        (43, [55, 59, 62]),   # G
        (38, [50, 54, 57]),   # D
    ]

    kick_times = []
    for bar in range(bars):
        root, midis = prog[bar % 4]
        for beat in range(4):
            v = 1.0 if beat == 0 else 0.92
            mx.add("drums", kick(rng, decay=0.26, f_hi=140.0, f_lo=48.0),
                   T(bar, beat), gain=0.6 * v)
            kick_times.append(T(bar, beat))
        for beat in (1.0, 3.0):
            mx.add("drums", snare(rng, 0.13, body_amt=0.8), T(bar, beat),
                   gain=0.26 * rng.uniform(0.9, 1.0), send=0.35)
            mx.add("drums", clap(rng), T(bar, beat), gain=0.16, send=0.3)
        for i in range(16):
            acc = 1.0 if i % 4 == 2 else (0.55 if i % 2 else 0.35)
            v = acc * rng.uniform(0.85, 1.05)
            mx.add("drums", hat(rng, 0.032, 0.5), T(bar) + i * 0.25 * spb,
                   gain=0.14 * v, pan=(0.3 if i % 2 else -0.3))
        for beat in (0.5, 1.5, 2.5, 3.5):
            mx.add("drums", hat(rng, 0.15, 0.8), T(bar, beat), gain=0.095, pan=0.1)

        for step, off, v in ((2, 0, 1.0), (6, 0, 0.85), (10, 7, 0.9), (14, 12, 0.85)):
            s = bass_note(rng, root + off, 0.2 * spb, vel=v, lp=620.0, sub=0.55)
            mx.add("bass", s, T(bar) + step * 0.25 * spb, gain=0.42)
        mx.add("bass", bass_note(rng, root - 12, 3.8 * spb, vel=0.55, lp=200.0,
                                 sub=0.0, kind="sine"), T(bar), gain=0.2)

        p = pad_chord(rng, midis, bar_s * 1.02, vel=0.8, lp=1700.0, att=0.12, rel=0.35)
        mx.add("pad", p, T(bar), gain=0.50, send=0.3)
        for step in (2, 6, 10, 14):
            s = stab(rng, [m + 12 for m in midis], 0.13, vel=0.9, lp=3600.0)
            mx.add("stabs", s, T(bar) + step * 0.25 * spb, gain=0.34, send=0.28)

    riff = [
        [(0.0, 0.4, 76), (0.5, 0.4, 79), (1.0, 0.9, 83), (2.0, 0.4, 81), (2.5, 0.4, 79), (3.0, 0.9, 76)],
        [(0.0, 0.4, 74), (0.5, 0.4, 76), (1.0, 1.4, 79), (2.5, 0.4, 76), (3.0, 0.9, 74)],
    ]
    for rep in range(3):
        base = 8 + rep * 8
        for i in range(8):
            bar = base + i
            if bar >= bars:
                break
            for (bt, dur, m) in riff[i % 2]:
                s = lead_note(rng, m, dur * spb, vel=0.8, lp=2500.0)
                mx.add("lead", s, T(bar, bt), gain=0.42, send=0.3)

    # filtered build + drop every 8 bars: sweep a copy of the pad bus
    for base in (6, 14, 22, 30):
        t0 = T(base)
        dur = 2 * bar_s
        m = int(dur * SR)
        nz = rng.standard_normal(m)
        sweep = biquad_sweep(nz, 350.0, 7000.0, n_blocks=64, kind="bp", q=1.4)
        ramp = (np.arange(m) / float(m - 1)) ** 2.4
        mx.add("fx", (sweep * ramp * 0.12).astype(np.float32), t0, gain=0.32, send=0.4)
        for i in range(16):
            tt = t0 + i * dur / 16.0
            v = 0.12 + 0.55 * (i / 15.0) ** 1.7
            mx.add("drums", snare(rng, 0.085, body_amt=0.6), tt, gain=0.16 * v, send=0.3)
        i0 = int(t0 * SR)
        i1 = min(n, int((t0 + dur) * SR))
        if i1 - i0 > 512:
            seg = mx.buf["pad"][i0:i1].copy()
            for ch in range(2):
                mx.buf["pad"][i0:i1, ch] = biquad_sweep(
                    seg[:, ch], 320.0, 5200.0, n_blocks=64, kind="lp", q=0.9).astype(np.float32)
        # crash on the drop
        mx.add("drums", hat(rng, 0.5, 1.0), T(base + 2), gain=0.11, pan=-0.15, send=0.5)

    duck = sidechain(n, kick_times, depth=0.4, release=0.10)
    mx.shape("pad", duck)
    mx.shape("bass", duck)
    mx.shape("stabs", duck)
    mx.shape("drums", mx.curve([(0, 0.78), (5.9, 0.85), (6, 0.9), (8, 1.0),
                                (32, 1.0)], bar_s))
    mx.shape("lead", mx.curve([(7.5, 0.0), (8.2, 1.0), (15.5, 1.0), (16.0, 0.9),
                               (24, 1.0), (32, 1.0)], bar_s))

    out = mx.mixdown({"drums": 1.0, "bass": 1.0, "pad": 1.0, "stabs": 1.0,
                      "lead": 1.0, "fx": 1.0})
    wet = Reverb(rt60=2.0, size=1.0, lp=5000.0).process(mx.send) * 0.42
    out += wet
    dly = 0.6 * (0.5 * (mx.buf["lead"][:, 0] + mx.buf["lead"][:, 1]))
    dly = dly + 0.35 * (0.5 * (mx.buf["stabs"][:, 0] + mx.buf["stabs"][:, 1]))
    out += pingpong(dly, 0.75 * spb, fb=0.35, taps=3) * 0.45
    return out, bpm, bars, L, None


# ----------------------------------------------------------------------------
# track: ambient_menu  (C major add9, 60 BPM feel, 16 bars, no drums)
# ----------------------------------------------------------------------------

def track_ambient_menu():
    bpm, bars, bpb = 60.0, 16, 4
    spb = 60.0 / bpm
    bar_s = bpb * spb
    L = int(round(bars * bar_s * SR))
    n = L + int(4.5 * SR)
    rng = np.random.default_rng(5005)
    mx = Mix(n, ("pad", "shimmer", "bell"))

    def T(bar, beat=0.0):
        return (bar * bpb + beat) * spb

    prog = [
        (36, [48, 52, 55, 62]),   # Cadd9
        (33, [45, 48, 52, 55]),   # Am7
        (29, [41, 45, 48, 52]),   # Fmaj7
        (31, [43, 47, 50, 52]),   # G6
    ]
    for ci, (root, midis) in enumerate(prog):
        t0 = T(ci * 4)
        dur = 4 * bar_s + 2.0
        p = pad_chord(rng, midis, dur, vel=0.85, lp=1250.0, att=2.2, rel=3.0,
                      detune=6.0, sub=0.30, shape=1.18)
        mx.add("pad", p, t0, gain=0.30, send=0.6)
        sh = osc("sine", midis[-1] + 12, int(dur * SR), phase=0.0)
        t = np.arange(len(sh)) / SR
        trem = 0.55 + 0.45 * np.sin(2.0 * np.pi * t / 9.0 - 1.2)
        env = adsr(len(sh), 2.5, 1.0, 0.8, 2.5)
        sx = (sh * trem * env * 0.35).astype(np.float32)
        mx.add("shimmer", wide(sx, 16.0, 0.5), t0, gain=0.20, send=0.7)

    for (bar, beat, m) in ((4, 2.0, 77), (9, 1.0, 79), (13, 2.0, 84), (2, 3.0, 72)):
        b = bell(rng, m, 5.0, vel=0.55)
        mx.add("bell", b, T(bar, beat), gain=0.07, pan=(-0.2 if bar % 2 else 0.25), send=0.7)

    mx.shape("pad", mx.curve([(0, 0.6), (3.5, 1.0), (12, 0.95), (16, 0.9)], bar_s))

    out = mx.mixdown({"pad": 1.0, "shimmer": 1.0, "bell": 1.0})
    wet = Reverb(rt60=6.0, size=1.25, lp=4200.0, predelay_ms=26.0).process(mx.send)
    out += wet * 0.7
    out += pingpong(0.35 * (0.5 * (mx.buf["bell"][:, 0] + mx.buf["bell"][:, 1])),
                    0.9 * spb, fb=0.45, taps=3, lp=3000.0) * 0.5
    # Menu bed is mastered deliberately quieter than the radio stations: the
    # peak target alone would make a wall of pads as loud as a full mix.
    return out, bpm, bars, L, -20.0


# ----------------------------------------------------------------------------
# loop assembly + mastering
# ----------------------------------------------------------------------------

def fold_and_seam(x, L, bpm, bpb=4):
    """Wrap the tail past the loop point onto the head, then rotate the loop so
    the seam has matching level on both sides (a loop is circular, so rotating
    it is free).  Returns (loop, offset, mix, end_db, start_db)."""
    x = np.asarray(x, dtype=np.float64)
    out = x[:L].copy()
    m = min(len(x) - L, L)
    if m > 0:
        out[:m] += x[L:L + m]

    win = int(0.05 * SR)
    p = np.sum(out * out, axis=1)
    p2 = np.concatenate([p, p])
    cs = np.concatenate([[0.0], np.cumsum(p2)])
    idx = np.arange(L)
    s_sum = cs[idx + win] - cs[idx]
    e_sum = cs[idx + L] - cs[idx + L - win]
    cost = np.abs(10.0 * np.log10(np.maximum(s_sum, 1e-16) / np.maximum(e_sum, 1e-16)))
    cost = np.nan_to_num(cost, nan=0.0, posinf=99.0)

    grid = max(1, int(round((60.0 / bpm / 4.0) * SR)))
    cand = np.arange(0, L, grid)
    if cand.size == 0:
        cand = np.array([0])
    best = float(cost[cand].min())
    pick = cand[cost[cand] <= best + 0.35]
    if best > 0.6 or pick.size == 0:
        pick = np.where(cost <= float(cost.min()) + 0.05)[0]
    jump = (np.abs(out[(pick - 1) % L, 0] - out[pick, 0])
            + np.abs(out[(pick - 1) % L, 1] - out[pick, 1]))
    off = int(pick[int(np.argmin(jump))])
    loop = np.roll(out, -off, axis=0)

    end_db = 10.0 * math.log10(max(rms_of(loop[-win:]), 1e-16))
    start_db = 10.0 * math.log10(max(rms_of(loop[:win]), 1e-16))
    return loop, off, out, end_db, start_db


def master(x, rms_target_db=None, peak_target_db=-1.0):
    # A loop is circular, so the master filters are run on a copy that is
    # wrapped by half a second of itself; that puts the filter state at
    # sample 0 where it would be after the wrap, instead of at zero.
    y = np.array(x, dtype=np.float64)
    pad = int(0.5 * SR)
    y = np.concatenate([y[-pad:], y], axis=0)
    for ch in range(2):
        y[:, ch] = biquad(y[:, ch], "hp", 26.0)
        y[:, ch] = biquad(y[:, ch], "peak", 55.0, 0.7, -1.0)
        y[:, ch] = biquad(y[:, ch], "hs", 3500.0, 0.707, 1.0)
        y[:, ch] = biquad(y[:, ch], "lp", 15600.0)
    y = y[pad:]
    pk = float(np.max(np.abs(y)))
    g = (10.0 ** (peak_target_db / 20.0)) / max(pk, 1e-9)
    if rms_target_db is not None:
        r = rms_of(y)
        g = min(g, (10.0 ** (rms_target_db / 20.0)) / max(r, 1e-9))
    return (y * g).astype(np.float32)


def write_wav(path, data):
    ints = np.clip(np.round(np.asarray(data, dtype=np.float64) * 32767.0),
                   -32768, 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(ints.tobytes())


def encode(wav_path, ogg_path):
    # +bitexact and a fixed serial keep rebuilds byte identical, so regenerating
    # the music never produces a spurious diff in version control.
    subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
                    "-i", wav_path, "-c:a", "libvorbis", "-q:a", "5",
                    "-fflags", "+bitexact", "-serial_offset", "1", ogg_path],
                   check=True)


def decode(path):
    p = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "f32le",
                        "-acodec", "pcm_f32le", "-ac", "2", "-ar", str(SR), "-"],
                       capture_output=True, check=True)
    return np.frombuffer(p.stdout, dtype="<f4").reshape(-1, 2)


def measure(data, L, win_circ=False):
    peak = float(np.max(np.abs(data)))
    rms = rms_of(data)
    w = int(0.05 * SR)
    end_rms = rms_of(data[-w:])
    start_rms = rms_of(data[:w])
    blk = SR
    nb = len(data) // blk
    if nb > 0:
        blocks = data[:nb * blk].reshape(nb, blk, 2)
        block_rms = np.sqrt(np.mean(np.square(blocks.astype(np.float64)), axis=(1, 2)))
        min_block = float(block_rms.min())
    else:
        min_block = 0.0
    spec = np.abs(np.fft.rfft(data[:, 0].astype(np.float64)[:1 << 20])) ** 2
    freqs = np.fft.rfftfreq(min(len(data), 1 << 20), 1.0 / SR)
    hf = float(spec[freqs > 8000.0].sum() / max(spec.sum(), 1e-12))
    return {
        "peak_db": to_db(peak),
        "rms_db": to_db(rms),
        "seam_db": 10.0 * math.log10(max(end_rms, 1e-16) / max(start_rms, 1e-16)),
        "min_second_db": to_db(min_block),
        "hf_ratio_db": 10.0 * math.log10(max(hf, 1e-12)),
        "finite": bool(np.all(np.isfinite(data))),
    }


# ----------------------------------------------------------------------------
# main
# ----------------------------------------------------------------------------

TRACKS = [
    ("radio_neon_drive", track_neon_drive, "synthwave / outrun, A minor, 32 bars"),
    ("radio_sunset_boulevard", track_sunset_boulevard, "chillwave / lo-fi, F major, 24 bars"),
    ("radio_marea", track_marea, "latin electro / dembow, D minor, 24 bars"),
    ("radio_night_race", track_night_race, "driving electro, E minor, 32 bars"),
    ("ambient_menu", track_ambient_menu, "ambient menu pad, C major add9, 16 bars"),
]


def main():
    t_start = time.time()
    os.makedirs(MUSIC_DIR, exist_ok=True)
    os.makedirs(HERE, exist_ok=True)
    rows = []
    manifest = {
        "generator": "tools/audio/gen_music.py",
        "sample_rate": SR,
        "channels": 2,
        "format": "ogg (libvorbis -q:a 5)",
        "tracks": {},
    }
    tmpdir = tempfile.mkdtemp(prefix="neon_tide_music_")
    ok = True
    try:
        for i, (name, fn, desc) in enumerate(TRACKS):
            t0 = time.time()
            buf, bpm, bars, L, rms_target = fn()
            loop, off, mixed, end_db, start_db = fold_and_seam(buf, L, bpm)
            data = master(loop, rms_target_db=rms_target, peak_target_db=-1.0)
            wav_path = os.path.join(tmpdir, name + ".wav")
            ogg_path = os.path.join(MUSIC_DIR, name + ".ogg")
            write_wav(wav_path, data)
            encode(wav_path, ogg_path)

            dec = decode(ogg_path)
            m = measure(dec, L)
            if m["peak_db"] > -0.65:
                trim = 10.0 ** ((-0.95 - m["peak_db"]) / 20.0)
                write_wav(wav_path, data * trim)
                encode(wav_path, ogg_path)
                dec = decode(ogg_path)
                m = measure(dec, L)

            expected = bars * 4 * 60.0 / bpm
            dur = len(dec) / float(SR)
            dev = (dur - expected) / expected * 100.0
            checks = {
                "dur": abs(dev) <= 2.0,
                "peak": m["peak_db"] <= -0.5,
                "finite": m["finite"],
                "gap": m["min_second_db"] > -45.0,
                "seam": abs(m["seam_db"]) <= 3.0,
            }
            if not all(checks.values()):
                ok = False
            rows.append({
                "name": name,
                "desc": desc,
                "duration_s": round(dur, 3),
                "expected_s": round(expected, 3),
                "dev_pct": round(dev, 3),
                "bpm": bpm,
                "bars": bars,
                "peak_dbfs": round(m["peak_db"], 2),
                "rms_dbfs": round(m["rms_db"], 2),
                "seam_db": round(m["seam_db"], 2),
                "min_second_db": round(m["min_second_db"], 1),
                "hf_db": round(m["hf_ratio_db"], 1),
                "seam_off_ms": round(off / SR * 1000.0, 1),
                "checks": checks,
                "secs": round(time.time() - t0, 1),
            })
            manifest["tracks"][name + ".ogg"] = {
                "file": "assets/audio/music/" + name + ".ogg",
                "duration_s": round(dur, 3),
                "bpm": bpm,
                "bars": bars,
                "peak_dbfs": round(m["peak_db"], 2),
                "rms_dbfs": round(m["rms_db"], 2),
            }
            print("[%d/%d] %-24s %6.2fs  %5.1f s  peak %6.2f dBFS  rms %6.2f dBFS  "
                  "seam %5.2f dB  (%s)" % (i + 1, len(TRACKS), name, dur, dur,
                                           m["peak_db"], m["rms_db"], m["seam_db"],
                                           " ".join(k for k, v in checks.items() if not v) or "ok"),
                  flush=True)
    finally:
        for f in os.listdir(tmpdir):
            try:
                os.remove(os.path.join(tmpdir, f))
            except OSError:
                pass
        try:
            os.rmdir(tmpdir)
        except OSError:
            pass

    with open(MANIFEST, "w") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
        fh.write("""

""")

    print()
    hdr = "%-24s %8s %8s %6s %5s %8s %8s %8s %7s" % (
        "track", "dur_s", "expect", "dev%", "bars", "peak", "rms", "seam", "min1s")
    print(hdr)
    print("-" * len(hdr))
    for r in rows:
        print("%-24s %8.3f %8.3f %6.2f %5d %8.2f %8.2f %8.2f %7.1f" % (
            r["name"], r["duration_s"], r["expected_s"], r["dev_pct"], r["bars"],
            r["peak_dbfs"], r["rms_dbfs"], r["seam_db"], r["min_second_db"]))
    print()
    print("manifest: " + MANIFEST)
    print("total %.1f s" % (time.time() - t_start))
    if not ok:
        bad = [r["name"] + ":" + ",".join(k for k, v in r["checks"].items() if not v)
               for r in rows if not all(r["checks"].values())]
        print("FAILED checks: " + " | ".join(bad))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
