#!/usr/bin/env python3
"""Neon Tide - street busker guitar loop.

One seamless 16.0 s solo acoustic-guitar loop for the promenade busker NPC:
8 bars of 4/4 at 120 BPM (one bar = 2.0 s, 705600 samples at 44.1 kHz).

Voice: Karplus-Strong plucked string, rendered block-wise so a whole loop
period is computed per iteration with numpy (the delay line is exactly one
block, the fractional part of the period is a linear interpolation between
the two previous blocks).  Per note this gives
  * a pick-position comb (excitation minus itself delayed by pick*period,
    which puts spectral zeros at the pluck-point harmonics, sin(pi*beta*k)),
  * string-dependent damping / decay time,
  * a gentle one-pole style loop filter plus a mild low-pass whose corner
    falls with pitch (the high strings are darker),
  * a body-resonance mask of a few damped modes at 98-245 Hz applied to the
    finished mix.

Tune: Am - F - C - G - Am - F - C - E7 (bossa-nova turn-around), thumb bass on
beats 1 and 3, strummed chords with 15-25 ms string stagger on the off-beats,
and a fingerpicked melody on top.

Loop strategy (same idea as gen_sfx.py): the whole piece is synthesised on a
circular 705600-sample buffer.  Note tails are added with wrap-around, the
room reverb is circularly convolved, and tone shaping is done with zero-phase
magnitude masks, so x[n] is periodic in n with period 705600 by construction.
No fades touch the loop point; the file is only DC-blocked and peak normalised.

Usage (no arguments):
    python3 tools/audio/gen_busker.py

Writes   assets/audio/sfx/busker_guitar.wav   (44.1 kHz, 16-bit, mono)
"""
from __future__ import annotations

import math
import sys
import time
import wave
from pathlib import Path

import numpy as np

SR = 44100
N = 705600                      # 16.0 s exactly
PEAK_DBFS = -3.0
BPM = 120.0
BEAT = 60.0 / BPM               # 0.5 s
BAR = 4.0 * BEAT                # 2.0 s
SEED = 20240517

SRC = Path(__file__).resolve()
ROOT = SRC.parents[2]
OUT_PATH = ROOT / "assets" / "audio" / "sfx" / "busker_guitar.wav"


# ----------------------------------------------------------------- helpers
def db2lin(x):
    return 10.0 ** (x / 20.0)


def lin2db(x):
    return 20.0 * math.log10(max(float(x), 1e-12))


def midi_hz(m):
    return 440.0 * 2.0 ** ((float(m) - 69.0) / 12.0)


def rms(x):
    return math.sqrt(float(np.mean(np.square(x)))) if len(x) else 0.0


def rms_norm(x, level=1.0):
    r = rms(x)
    return x * (level / r) if r > 1e-12 else x


def add_wrapped(dst, start_sample, snip):
    """Circularly add a snippet: tails past the end continue at the start."""
    n = len(dst)
    s = int(start_sample) % n
    k = min(len(snip), n)
    seg = np.asarray(snip, dtype=np.float64)[:k]
    end = s + k
    if end <= n:
        dst[s:end] += seg
    else:
        cut = n - s
        dst[s:] += seg[:cut]
        dst[:k - cut] += seg[cut:]


def circ_mask(x, mask):
    """Zero-phase circular filter: multiply the spectrum by a real mask."""
    n = len(x)
    spec = np.fft.rfft(x)
    f = np.fft.rfftfreq(n, 1.0 / SR)
    return np.fft.irfft(spec * mask(f), n)


def lp_mask(f, fc, order=2):
    return 1.0 / np.sqrt(1.0 + (f / fc) ** (2 * order))


def hp_mask(f, fc, order=2):
    return 1.0 / np.sqrt(1.0 + (fc / np.maximum(f, 1e-6)) ** (2 * order))


def bump(f, f0, width, gain):
    """Damped resonance: log-normal magnitude bump of relative width width."""
    lf = np.log(np.maximum(f, 1e-6) / f0)
    return gain * np.exp(-0.5 * (lf / width) ** 2)


# ------------------------------------------------------- Karplus-Strong voice
def pluck(rng, freq, dur, tau, *, amp=1.0, pick=0.18, bright=None):
    """One plucked string. Returns a mono buffer of dur seconds at peak |amp|.

    freq  string fundamental (Hz)
    tau   exponential decay time constant (s)
    pick  pluck position as a fraction of the string length (0..1)
    bright low-pass corner applied to the excitation (Hz); defaults to a
           pitch-dependent value so the high strings stay soft
    """
    n_note = max(int(round(dur * SR)), 64)
    period = SR / freq                          # loop period in samples
    delay = period - 0.5                        # loop filter adds ~0.5 sample
    nb = max(4, int(math.floor(delay)))
    frac = float(min(max(delay - nb, 0.0), 0.999))

    if bright is None:
        bright = float(np.clip(11000.0 * (196.0 / freq) ** 0.30, 4000.0, 13000.0))

    # excitation: one period of noise, rolled off, comb filtered at the pluck point
    e = rng.standard_normal(nb)
    spec = np.fft.rfft(e)
    fr = np.fft.rfftfreq(nb, 1.0 / SR)
    spec *= 1.0 / np.sqrt(1.0 + (fr / bright) ** 4.0)
    e = np.fft.irfft(spec, nb)
    d = max(1, int(round(pick * nb)))
    e = e - 0.60 * np.roll(e, d)
    pk = float(np.max(np.abs(e)))
    if pk > 1e-12:
        e /= pk

    # block-wise delay line: block k reads blocks k-1 / k-2 with interpolation
    nblocks = int(math.ceil(n_note / nb)) + 1
    y = np.zeros(nblocks * nb)
    y[:nb] = e
    prev1 = e.copy()
    prev2 = np.zeros(nb)
    g = math.exp(-(period / SR) / tau)
    s = 0.5                                     # two-tap averaging loop filter
    dlast = 0.0
    for k in range(1, nblocks):
        sh = np.empty(nb)
        sh[0] = prev2[-1]
        sh[1:] = prev1[:-1]
        dd = frac * sh + (1.0 - frac) * prev1
        d1 = np.empty(nb)
        d1[0] = dlast
        d1[1:] = dd[:-1]
        val = g * ((1.0 - s) * dd + s * d1)
        y[k * nb:(k + 1) * nb] = val
        prev2, prev1 = prev1, val
        dlast = dd[-1]

    out = y[:n_note]
    pk = float(np.max(np.abs(out)))
    if pk > 1e-12:
        out = out * (amp / pk)
    # smooth tail so a note that has wrapped still meets the buffer quietly
    fl = int(n_note * 0.62)
    if fl < n_note:
        m = n_note - fl
        out[fl:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(m) / m)
    return out


# ------------------------------------------------------------------- reverb
def room_ir(rng, dur=0.42):
    """Small-room impulse response: 4 damped combs, 3 all-passes, early taps."""
    n = int(dur * SR)
    wet = np.zeros(n)
    src = rng.standard_normal(n) * np.exp(-np.arange(n) / (0.003 * SR))
    for ds, fb in ((0.0291, 0.74), (0.0343, 0.72), (0.0417, 0.70), (0.0481, 0.66)):
        d = int(ds * SR)
        y = np.zeros(n)
        lp = 0.0
        for i in range(n):
            tap = y[i - d] if i >= d else 0.0
            lp = 0.62 * lp + 0.38 * tap
            y[i] = src[i] + fb * lp
        wet += y
    wet /= max(float(np.max(np.abs(wet))), 1e-12)
    for ds, g in ((0.0071, 0.70), (0.0043, 0.68), (0.0021, 0.60)):
        d = int(ds * SR)
        x = wet
        y = np.zeros(n)
        for i in range(n):
            xd = x[i - d] if i >= d else 0.0
            yd = y[i - d] if i >= d else 0.0
            y[i] = -g * x[i] + xd + g * yd
        wet = y / max(float(np.max(np.abs(y))), 1e-12)
    for ds, g in ((0.0061, 0.55), (0.0109, 0.42), (0.0163, 0.30), (0.0227, 0.22)):
        i = int(ds * SR)
        if i < n:
            wet[i] += g
    wet = circ_mask_ir(wet, lambda f: lp_mask(f, 6200.0, 2) * hp_mask(f, 180.0, 2))
    wet -= float(np.mean(wet))
    wet /= max(float(np.max(np.abs(wet))), 1e-12)
    return wet


def circ_mask_ir(ir, mask):
    n = len(ir)
    spec = np.fft.rfft(ir)
    f = np.fft.rfftfreq(n, 1.0 / SR)
    return np.fft.irfft(spec * mask(f), n)


def circular_convolve(x, ir):
    """Convolution on a circle of len(x): the tail lands at the start."""
    n = len(x)
    padded = np.zeros(n)
    k = min(len(ir), n)
    padded[:k] = ir[:k]
    return np.fft.irfft(np.fft.rfft(x) * np.fft.rfft(padded), n)


# --------------------------------------------------------------- the tune
CHORDS = {
    #          low -> high (standard tuning),       thumb bass (beat 1, beat 3)
    "Am": {"voicing": [45, 52, 57, 60, 64], "bass": (45, 40)},          # A2 E3 A3 C4 E4
    "F": {"voicing": [41, 48, 53, 57, 60, 65], "bass": (41, 48)},       # F2 C3 F3 A3 C4 F4
    "C": {"voicing": [48, 52, 55, 60, 64], "bass": (48, 43)},           # C3 E3 G3 C4 E4
    "G": {"voicing": [43, 47, 50, 55, 59, 67], "bass": (43, 50)},       # G2 B2 D3 G3 B3 G4
    "E7": {"voicing": [40, 47, 50, 56, 59, 64], "bass": (40, 47)},      # E2 B2 D3 G#3 B3 E4
}

BARS = ["Am", "F", "C", "G", "Am", "F", "C", "E7"]

# fingerpicked melody, one list of (beat within bar, midi) per bar
MELODY = [
    [(0.5, 76), (1.0, 72), (1.5, 69), (2.5, 72), (3.0, 71), (3.5, 69)],
    [(0.5, 72), (1.0, 69), (1.5, 65), (2.5, 69), (3.0, 72), (3.5, 74)],
    [(0.5, 76), (1.0, 74), (1.5, 72), (2.5, 67), (3.0, 69), (3.5, 72)],
    [(0.5, 74), (1.0, 71), (1.5, 67), (2.5, 71), (3.0, 74), (3.5, 76)],
    [(0.5, 76), (1.0, 72), (1.5, 69), (2.5, 72), (3.0, 74), (3.5, 76)],
    [(0.5, 77), (1.0, 72), (1.5, 69), (2.5, 72), (3.0, 77), (3.5, 79)],
    [(0.5, 76), (1.0, 72), (1.5, 67), (2.5, 72), (3.0, 76), (3.5, 79)],
    [(0.5, 74), (1.0, 71), (1.5, 68), (2.5, 71), (3.0, 74), (3.5, 71)],
]

# chord hits inside a bar: (beat, direction, strings, gain)
STRUMS = [(1.0, "down", 6, 0.52), (1.5, "up", 3, 0.24),
          (3.0, "down", 5, 0.46), (3.5, "up", 4, 0.26)]


def build_events(rng):
    """-> list of (time_s, midi, gain, tau_s, dur_s, pick)."""
    ev = []
    for b, name in enumerate(BARS):
        ch = CHORDS[name]
        t_bar = b * BAR
        voicing = ch["voicing"]

        # thumb bass on beats 1 and 3
        for k, beat in enumerate((0.0, 2.0)):
            ev.append((t_bar + beat * BEAT + rng.normal(0.0, 0.003),
                       ch["bass"][k],
                       0.95 if k == 0 else 0.78,
                       1.55, 4.2, 0.26))

        # strummed chords, staggered per string
        for beat, direction, count, gain in STRUMS:
            order = list(range(len(voicing)))[:count]
            if direction == "up":
                order = order[::-1]
                step = rng.uniform(0.012, 0.018)
            else:
                step = rng.uniform(0.015, 0.025)
            t0 = t_bar + beat * BEAT + rng.normal(0.0, 0.004)
            for j, idx in enumerate(order):
                weight = 1.0 - 0.085 * idx
                ev.append((t0 + j * step,
                           voicing[idx],
                           gain * weight * (1.0 + 0.06 * rng.standard_normal()),
                           0.95 * (1.0 + 0.12 * rng.standard_normal()),
                           2.6, 0.20))

        # fingerpicked melody
        for beat, midi in MELODY[b]:
            ev.append((t_bar + beat * BEAT + rng.normal(0.0, 0.004),
                       midi,
                       0.50 * (1.0 + 0.06 * rng.standard_normal()),
                       1.05 * (1.0 + 0.10 * rng.standard_normal()),
                       3.0, 0.12))

    return [e for e in ev if -0.02 <= e[0] < N / SR]


def render(ev, rng):
    buf = np.zeros(N)
    for (t, midi, gain, tau, dur, pick) in ev:
        amp = abs(gain)
        note = pluck(rng, midi_hz(midi), dur, max(tau, 0.2), amp=amp, pick=pick)
        add_wrapped(buf, int(round(t * SR)), note)
    return buf


# --------------------------------------------------------------------- main
def body_mask(f):
    """Guitar body: a few damped low modes around 100-250 Hz."""
    m = np.ones_like(f)
    for f0, q, g in ((98.0, 12.0, 0.85), (146.0, 13.0, 0.55),
                     (196.0, 15.0, 0.40), (245.0, 16.0, 0.24)):
        m = m + bump(f, f0, 1.0 / (2.0 * q), g)
    return m


def main():
    t_start = time.time()
    rng = np.random.default_rng(SEED)
    print(f"busker guitar loop -> {OUT_PATH}")

    # --- voice sanity check: a pluck must land on its own fundamental --------
    f_test = 110.0
    probe = pluck(np.random.default_rng(7), f_test, 1.2, 1.0)
    x = probe - float(np.mean(probe))
    m = len(x)
    ac = np.fft.irfft(np.abs(np.fft.rfft(x, 2 * m)) ** 2)[:m]
    lo = int(SR / 500.0)
    hi = int(SR / 60.0)
    lag = lo + int(np.argmax(ac[lo:hi]))
    f_est = SR / float(lag)
    print(f"  KS tuning check: asked {f_test:.2f} Hz, period gives {f_est:.2f} Hz")
    if abs(f_est - f_test) > 0.03 * f_test:
        print("  FAIL: pluck is out of tune", file=sys.stderr)
        return 1

    ev = build_events(rng)
    print(f"  {len(ev)} note events")
    mix = render(ev, rng)
    print(f"  raw mix rms {lin2db(rms(mix)):.2f} dBFS")

    # body + tone shaping (zero phase, circular -> keeps the loop periodic)
    mix = circ_mask(mix, body_mask)
    mix = circ_mask(mix, lambda f: lp_mask(f, 11000.0, 2) * hp_mask(f, 55.0, 2))

    # small room, subtle, wrapped around the loop point
    ir = room_ir(np.random.default_rng(SEED + 11))
    wet = circular_convolve(mix, ir)
    wet = rms_norm(wet, 0.20 * rms(mix))
    out = mix + wet
    out -= float(np.mean(out))

    # Loop point: rotate the periodic buffer so the file starts within 20 ms of
    # the bar-1 downbeat, at the quietest adjacent-sample transition in that
    # window.  Rotation keeps the buffer exactly periodic (same trick as
    # gen_sfx.finish_loop), so this only moves where the seam sits.
    step = np.abs(out - np.roll(out, 1))
    hi_k = int(0.020 * SR)
    cand = (N - np.arange(hi_k + 1)) % N
    k = int(np.argmin(step[cand]))
    out = np.roll(out, k)
    print(f"  loop seam placed {k / SR * 1000.0:.1f} ms before the downbeat")

    out = out * (db2lin(PEAK_DBFS) / max(float(np.max(np.abs(out))), 1e-12))
    pcm = np.clip(np.round(out * 32767.0), -32768, 32767).astype("<i2")

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(OUT_PATH), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())

    # ------------------------------------------------------------- checks
    q = pcm.astype(np.float64) / 32768.0
    peak = float(np.max(np.abs(q)))
    rms_q = rms(q)
    seam = abs(float(q[0]) - float(q[-1]))
    inner = float(np.max(np.abs(np.diff(q))))
    print(f"  samples   {len(q)}  ({len(q)/SR:.3f} s)")
    print(f"  peak      {peak:.4f} ({lin2db(peak):.2f} dBFS)")
    print(f"  rms       {rms_q:.4f} ({lin2db(rms_q):.2f} dBFS), crest {lin2db(peak/max(rms_q,1e-12)):.1f} dB")
    print(f"  dc        {float(np.mean(q)):+.6f}")
    print(f"  seam jump {seam:.5f}   max inner jump {inner:.5f}")

    ok = True
    if len(q) != N:
        print("  FAIL: length", file=sys.stderr); ok = False
    if not (0.60 <= peak <= 0.75):
        print("  FAIL: peak outside 0.60-0.75", file=sys.stderr); ok = False
    if not (0.05 <= rms_q <= 0.25):
        print("  FAIL: rms outside 0.05-0.25", file=sys.stderr); ok = False
    if seam > inner:
        print("  FAIL: loop seam larger than the largest inner step", file=sys.stderr); ok = False
    print(f"  wrote {OUT_PATH.stat().st_size} bytes in {time.time()-t_start:.1f}s")
    print("  checks passed" if ok else "  checks FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
