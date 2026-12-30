"""Advertising art for the billboards and street furniture of NEON TIDE, plus the foliage textures
used by the prop models.  Every brand is fictional.

    python3 tools/gen_ad_textures.py [ids...] [--no-foliage]

Writes assets/textures/ads/<id>.png (14 landscape sheets 1536x640, 8 portrait sheets 512x768)
and assets/textures/props/{frond,leaves,bark_palm,bark_tree,shrub}.png.
"""
import math
import os
import random
import sys

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
OUT_ADS = os.path.join(ROOT, "assets", "textures", "ads")
OUT_PROPS = os.path.join(ROOT, "assets", "textures", "props")
SS = 2
LAND = (1536, 640)
PORT = (512, 768)


# ------------------------------------------------------------------ basics

def font(weight, size):
    return ImageFont.truetype(os.path.join(ROOT, "assets", "fonts", "FiraSans-%s.ttf" % weight), max(4, int(size)))


def C(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def new(w, h, color=(0, 0, 0, 0)):
    return Image.new("RGBA", (int(w), int(h)), color)


def vgrad(w, h, stops):
    ys = np.linspace(0.0, 1.0, h)
    pos = [s[0] for s in stops]
    cols = np.array([s[1] for s in stops], dtype=np.float64)
    col = np.stack([np.interp(ys, pos, cols[:, k]) for k in range(3)], axis=1)
    arr = np.repeat(col[:, None, :], w, axis=1).astype(np.uint8)
    return Image.fromarray(arr, "RGB").convert("RGBA")


def lgrad(w, h, stops):
    xs = np.linspace(0.0, 1.0, w)
    pos = [s[0] for s in stops]
    cols = np.array([s[1] for s in stops], dtype=np.float64)
    col = np.stack([np.interp(xs, pos, cols[:, k]) for k in range(3)], axis=1)
    arr = np.repeat(col[None, :, :], h, axis=0).astype(np.uint8)
    return Image.fromarray(arr, "RGB").convert("RGBA")


def rgrad(w, h, inner, outer, center=(0.5, 0.5), radius=0.8):
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    d = np.sqrt((xx - center[0] * w) ** 2 + (yy - center[1] * h) ** 2) / (radius * max(w, h))
    d = np.clip(d, 0.0, 1.0)[..., None]
    arr = (np.array(inner, dtype=np.float64)[None, None, :] * (1.0 - d)
           + np.array(outer, dtype=np.float64)[None, None, :] * d)
    return Image.fromarray(arr.astype(np.uint8), "RGB").convert("RGBA")


def spline(pts, closed=True, n=14):
    """Catmull-Rom curve through the points."""
    P = list(pts)
    m = len(P)
    out = []
    for i in (range(m) if closed else range(m - 1)):
        if closed:
            p0, p1, p2, p3 = P[(i - 1) % m], P[i], P[(i + 1) % m], P[(i + 2) % m]
        else:
            p0, p1, p2, p3 = P[max(i - 1, 0)], P[i], P[i + 1], P[min(i + 2, m - 1)]
        for k in range(n):
            t = k / float(n)
            t2, t3 = t * t, t * t * t
            out.append(tuple(
                0.5 * ((2.0 * p1[c]) + (-p0[c] + p2[c]) * t
                       + (2.0 * p0[c] - 5.0 * p1[c] + 4.0 * p2[c] - p3[c]) * t2
                       + (-p0[c] + 3.0 * p1[c] - 3.0 * p2[c] + p3[c]) * t3) for c in (0, 1)))
    if not closed:
        out.append(P[-1])
    return out


def text_w(d, s, f, tracking=0.0):
    return sum(d.textlength(ch, font=f) for ch in s) + tracking * (len(s) - 1)


def draw_text(d, xy, s, f, fill, tracking=0.0, anchor="m", stroke=0, stroke_fill=None):
    tw = text_w(d, s, f, tracking)
    asc, desc = f.getmetrics()
    x = xy[0] - (tw * 0.5 if anchor == "m" else (tw if anchor == "r" else 0.0))
    y = xy[1] - (asc + desc) * 0.5
    for ch in s:
        d.text((x, y), ch, font=f, fill=fill, stroke_width=int(stroke), stroke_fill=stroke_fill)
        x += d.textlength(ch, font=f) + tracking
    return tw


def wave_pts(w, h, y, amp, wl, phase, bottom):
    pts = [(0, bottom)]
    n = 180
    for k in range(n + 1):
        x = w * k / float(n)
        pts.append((x, y + amp * math.sin(2.0 * math.pi * x / wl + phase)
                    + amp * 0.3 * math.sin(2.0 * math.pi * x / (wl * 0.43) + phase * 1.9)))
    pts.append((w, bottom))
    return pts


def star4(cx, cy, r, inner=0.16, rot=0.0):
    pts = []
    for k in range(8):
        a = rot + k * math.pi / 4.0
        rr = r if k % 2 == 0 else r * inner
        pts.append((cx + rr * math.sin(a), cy - rr * math.cos(a)))
    return pts


def band(d, path, width, col, outline=None):
    pts = spline(path, False, 14)
    if outline is not None:
        d.line(pts, fill=outline, width=int(width + width * 0.3), joint="curve")
    d.line(pts, fill=col, width=int(width), joint="curve")
    d.line([(x, y - width * 0.22) for x, y in pts], fill=(255, 255, 255, 120), width=max(1, int(width * 0.16)),
           joint="curve")


class Art:
    def __init__(self, w, h, bg):
        self.w, self.h = int(w), int(h)
        self.img = bg.convert("RGBA") if isinstance(bg, Image.Image) else new(w, h, bg)

    def over(self, lay, blur=0.0, alpha=1.0, pos=(0, 0)):
        if blur > 0:
            lay = lay.filter(ImageFilter.GaussianBlur(blur))
        if alpha != 1.0:
            lay.putalpha(lay.getchannel("A").point(lambda v: int(v * alpha)))
        if pos != (0, 0):
            tmp = new(self.w, self.h)
            tmp.paste(lay, (int(pos[0]), int(pos[1])))
            lay = tmp
        self.img = Image.alpha_composite(self.img, lay)
        return self

    def text(self, xy, s, weight, size, fill, tracking=0.0, anchor="m", stroke=0, stroke_fill=None,
             glow=0.0, glow_fill=None, shadow=None):
        lay = new(self.w, self.h)
        draw_text(ImageDraw.Draw(lay), xy, s, font(weight, size), fill, tracking, anchor, stroke, stroke_fill)
        if shadow is not None:
            sh = new(self.w, self.h, shadow[2])
            sh.putalpha(lay.getchannel("A"))
            self.over(sh, pos=(shadow[0], shadow[1]))
        if glow > 0:
            g = new(self.w, self.h, glow_fill or fill)
            g.putalpha(lay.getchannel("A"))
            self.over(g, blur=glow * 2.6, alpha=0.55)
            self.over(g, blur=glow, alpha=0.9)
        self.over(lay)
        return self

    def text_grad(self, xy, s, weight, size, stops, tracking=0.0, anchor="m", glow=0.0, glow_fill=None):
        f = font(weight, size)
        mask = Image.new("L", (self.w, self.h), 0)
        tw = draw_text(ImageDraw.Draw(mask), xy, s, f, 255, tracking, anchor)
        asc, desc = f.getmetrics()
        g = lgrad(max(2, int(tw * 1.2)), max(2, asc + desc), stops)
        grad = new(self.w, self.h)
        gx = xy[0] - (tw * 0.5 if anchor == "m" else (tw if anchor == "r" else 0.0)) - tw * 0.1
        grad.paste(g, (int(gx), int(xy[1] - (asc + desc) * 0.5)))
        if glow > 0:
            gl = new(self.w, self.h, glow_fill or (255, 255, 255))
            gl.putalpha(mask)
            self.over(gl, blur=glow * 2.6, alpha=0.5)
            self.over(gl, blur=glow, alpha=0.8)
        self.img = Image.composite(grad, self.img, mask)
        return self


def paste_rot(art, img, cx, cy, angle=0.0, alpha=1.0):
    if angle:
        img = img.rotate(angle, expand=True, resample=Image.BICUBIC)
    art.over(img, alpha=alpha, pos=(cx - img.width / 2.0, cy - img.height / 2.0))


def vignette(art, strength=0.4):
    yy, xx = np.mgrid[0:art.h, 0:art.w].astype(np.float64)
    d = np.sqrt(((xx - art.w / 2.0) / (art.w / 2.0)) ** 2 + ((yy - art.h / 2.0) / (art.h / 2.0)) ** 2) / 1.414
    a = np.clip((d - 0.45) / 0.55, 0.0, 1.0) ** 1.5 * strength
    arr = np.zeros((art.h, art.w, 4), dtype=np.uint8)
    arr[..., 3] = (a * 255).astype(np.uint8)
    art.over(Image.fromarray(arr, "RGBA"))


def rays(art, cx, cy, col, n=24, alpha=40, rot=0.0):
    lay = new(art.w, art.h)
    d = ImageDraw.Draw(lay)
    R = math.hypot(art.w, art.h)
    for k in range(n):
        a0 = rot + 2.0 * math.pi * k / n
        a1 = a0 + math.pi / n
        d.polygon([(cx, cy), (cx + R * math.cos(a0), cy + R * math.sin(a0)),
                   (cx + R * math.cos(a1), cy + R * math.sin(a1))], fill=col + (alpha,))
    art.over(lay)


def halftone(art, box, col, step, rmax, direction=(1, 1), alpha=255):
    lay = new(art.w, art.h)
    d = ImageDraw.Draw(lay)
    x0, y0, x1, y1 = box
    bw, bh = x1 - x0, y1 - y0
    j = 0
    y = y0
    while y <= y1:
        x = x0 + (step * 0.5 if j % 2 else 0.0)
        while x <= x1:
            t = ((x - x0) / bw * direction[0] + (y - y0) / bh * direction[1]) * 0.5
            r = rmax * max(0.0, min(1.0, t))
            if r > 0.6:
                d.ellipse([x - r, y - r, x + r, y + r], fill=col + (alpha,))
            x += step
        y += step * 0.866
        j += 1
    art.over(lay)


def bubbles(art, rnd, n, box, rmin, rmax):
    lay = new(art.w, art.h)
    d = ImageDraw.Draw(lay)
    x0, y0, x1, y1 = box
    for _ in range(n):
        r = rnd.uniform(rmin, rmax)
        x, y = rnd.uniform(x0, x1), rnd.uniform(y0, y1)
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, 38), outline=(255, 255, 255, 150),
                  width=max(1, int(r * 0.12)))
        d.ellipse([x - r * 0.55, y - r * 0.62, x - r * 0.25, y - r * 0.32], fill=(255, 255, 255, 190))
    art.over(lay)


# ------------------------------------------------------------------ motifs

PLANE = [(0.0, 0.415), (0.012, 0.385), (0.05, 0.355), (0.12, 0.34), (0.72, 0.34), (0.79, 0.33), (0.885, 0.075),
         (0.95, 0.075), (0.945, 0.305), (0.985, 0.27), (1.0, 0.27), (0.985, 0.33), (0.90, 0.385), (0.78, 0.425),
         (0.70, 0.438), (0.60, 0.438), (0.59, 0.66), (0.52, 0.66), (0.37, 0.438), (0.15, 0.438), (0.06, 0.428),
         (0.015, 0.40)]
PLANE_ENGINE = (0.405, 0.505, 0.062, 0.030)
CAR = [(0.005, 0.215), (0.0, 0.17), (0.02, 0.125), (0.10, 0.108), (0.24, 0.095), (0.36, 0.04), (0.46, 0.008),
       (0.58, 0.006), (0.72, 0.035), (0.86, 0.075), (0.96, 0.085), (0.995, 0.12), (1.0, 0.20), (0.985, 0.24),
       (0.02, 0.24)]
BOLT = [(0.55, 0.0), (0.15, 0.55), (0.42, 0.55), (0.28, 1.0), (0.85, 0.38), (0.56, 0.38), (0.75, 0.0)]
GOLD = [(0.0, C("#8a6a1f")), (0.3, C("#f5d98a")), (0.5, C("#fff6d0")), (0.7, C("#d4a537")), (1.0, C("#8a6a1f"))]


def synth_sun(r, top, bottom, stripes=7, first=0.42):
    img = vgrad(2 * r, 2 * r, [(0.0, top), (1.0, bottom)])
    mask = Image.new("L", (2 * r, 2 * r), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse([0, 0, 2 * r - 1, 2 * r - 1], fill=255)
    y = first * 2 * r
    th = 0.012 * 2 * r
    for _ in range(stripes):
        md.rectangle([0, int(y), 2 * r, int(y + th)], fill=0)
        y += th * 2.1 + 0.022 * 2 * r
    out = new(2 * r, 2 * r)
    out.paste(img, (0, 0), mask)
    return out


def palm(d, x, y, h, col, lean=0.12, seed=1, fronds=9):
    rnd = random.Random(seed)
    top = (x + lean * h, y - h)
    n = 14
    left, right = [], []
    for k in range(n + 1):
        t = k / float(n)
        px = x + lean * h * (t ** 1.6)
        py = y - h * t
        wd = h * (0.035 - 0.016 * t)
        left.append((px - wd, py))
        right.append((px + wd, py))
    d.polygon(left + right[::-1], fill=col)
    for k in range(fronds):
        a = -math.pi * (0.06 + 0.88 * k / float(fronds - 1)) + rnd.uniform(-0.08, 0.08)
        ln = h * rnd.uniform(0.36, 0.50)
        droop = rnd.uniform(0.35, 0.60)
        pts = []
        for j in range(13):
            t = j / 12.0
            pts.append((top[0] + math.cos(a) * ln * t,
                        top[1] - math.sin(a) * ln * t + droop * ln * t * t * 0.9))
        up, dn = [], []
        for j, (px, py) in enumerate(pts):
            t = j / 12.0
            wd = ln * 0.12 * (math.sin(math.pi * min(1.0, t * 1.12)) ** 0.7) + 1
            up.append((px, py - wd * 0.35))
            dn.append((px, py + wd))
        d.polygon(up + dn[::-1], fill=col)


def vtext(s, weight, size, fill, tracking=0.0, pad=8):
    f = font(weight, size)
    tw = int(text_w(ImageDraw.Draw(new(4, 4)), s, f, tracking)) + 2 * pad
    asc, desc = f.getmetrics()
    th = asc + desc + 2 * pad
    img = new(tw, th)
    draw_text(ImageDraw.Draw(img), (tw / 2.0, th / 2.0), s, f, fill, tracking)
    return img.rotate(90, expand=True, resample=Image.BICUBIC)


def can(w, h, c_top, c_bot, wave=(255, 255, 255), label="VERANO", sub="COLA"):
    out = new(w, h)
    r = int(w * 0.14)
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, int(h * 0.05), w - 1, h - 1], radius=r, fill=255)
    xs = np.linspace(0.0, 1.0, w)
    shade = 0.30 + 0.72 * np.exp(-((xs - 0.30) / 0.20) ** 2) + 0.30 * np.exp(-((xs - 0.86) / 0.05) ** 2)
    shade = np.clip(shade, 0.0, 1.0)
    body = np.array(vgrad(w, h, [(0.0, c_top), (1.0, c_bot)])).astype(np.float64)
    body[..., :3] *= shade[None, :, None]
    body = Image.fromarray(np.clip(body, 0, 255).astype(np.uint8), "RGBA")
    silver = np.array(lgrad(w, h, [(0.0, C("#5d6168")), (0.3, C("#f1f3f5")), (0.55, C("#a9aeb6")),
                                   (0.9, C("#6b7078")), (1.0, C("#3c4046"))])).astype(np.float64)
    silver[..., :3] *= (0.55 + 0.45 * shade / shade.max())[None, :, None]
    silver = Image.fromarray(np.clip(silver, 0, 255).astype(np.uint8), "RGBA")
    out.paste(body, (0, 0), mask)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    d.polygon(wave_pts(w, h, h * 0.60, h * 0.035, w * 0.9, 0.4, h * 0.74), fill=wave + (255,))
    d.polygon(wave_pts(w, h, h * 0.70, h * 0.03, w * 0.8, 2.0, h * 0.82), fill=mix(wave, c_bot, 0.3) + (255,))
    lay.putalpha(ImageChops.multiply(lay.getchannel("A"), mask))
    out = Image.alpha_composite(out, lay)
    rim = new(w, h)
    rd = ImageDraw.Draw(rim)
    rd.rectangle([0, 0, w, int(h * 0.10)], fill=(255, 255, 255, 255))
    rd.rectangle([0, int(h * 0.955), w, h], fill=(255, 255, 255, 255))
    rd.ellipse([w * 0.14, h * 0.035, w * 0.86, h * 0.085], fill=(0, 0, 0, 100))
    out.paste(silver, (0, 0), ImageChops.multiply(rim.getchannel("A"), mask))
    t1 = vtext(label, "Heavy", h * 0.10, (255, 255, 255, 255), h * 0.012)
    out.alpha_composite(t1, (int(w * 0.40 - t1.width / 2.0), int(h * 0.345 - t1.height / 2.0)))
    t2 = vtext(sub, "Heavy", h * 0.055, wave + (255,), h * 0.02)
    out.alpha_composite(t2, (int(w * 0.70 - t2.width / 2.0), int(h * 0.345 - t2.height / 2.0)))
    return out


def bottle(w, h):
    half = [(0.10, 0.0), (0.10, 0.05), (0.115, 0.06), (0.12, 0.30), (0.14, 0.33), (0.22, 0.375), (0.34, 0.41),
            (0.46, 0.435), (0.50, 0.47), (0.50, 0.955), (0.44, 0.995), (0.0, 0.995)]
    pts = [(0.5 + x, y) for x, y in half] + [(0.5 - x, y) for x, y in reversed(half[:-1])]
    pts = [(x * w, y * h) for x, y in pts]
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).polygon(pts, fill=255)
    out = new(w, h)
    out.paste(lgrad(w, h, [(0.0, C("#1c0c04")), (0.28, C("#8a4a16")), (0.55, C("#4a240b")), (1.0, C("#140802"))]),
              (0, 0), mask)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    d.rectangle([w * 0.04, h * 0.55, w * 0.96, h * 0.81], fill=C("#d4a537") + (255,))
    d.rectangle([w * 0.07, h * 0.565, w * 0.93, h * 0.795], fill=C("#fff1d0") + (255,))
    d.polygon(wave_pts(w, h, 0.715 * h, 0.014 * h, w * 1.2, 0.5, 0.795 * h), fill=C("#064e5c") + (255,))
    d.rectangle([0, h * 0.0, w, h * 0.035], fill=C("#d4a537") + (255,))
    lay.putalpha(ImageChops.multiply(lay.getchannel("A"), mask))
    out = Image.alpha_composite(out, lay)
    hl = new(w, h)
    ImageDraw.Draw(hl).rectangle([w * 0.20, h * 0.10, w * 0.27, h * 0.92], fill=(255, 255, 255, 55))
    hl.putalpha(ImageChops.multiply(hl.getchannel("A"), mask))
    out = Image.alpha_composite(out, hl)
    edge = new(w, h)
    ImageDraw.Draw(edge).line(pts + [pts[0]], fill=C("#0a0502") + (255,), width=max(2, w // 28), joint="curve")
    edge.putalpha(ImageChops.multiply(edge.getchannel("A"), mask))
    out = Image.alpha_composite(out, edge)
    t = vtext("PACIFICA", "Heavy", h * 0.036, C("#064e5c") + (255,), h * 0.005)
    out.alpha_composite(t, (int(w * 0.68 - t.width / 2.0), int(h * 0.645 - t.height / 2.0)))
    return out


def mango(size):
    out = new(size, size)
    pts = spline([(0.50, 0.08), (0.74, 0.14), (0.90, 0.36), (0.86, 0.62), (0.66, 0.86), (0.42, 0.92), (0.22, 0.78),
                  (0.12, 0.52), (0.20, 0.24)], True, 12)
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).polygon([(x * size, y * size) for x, y in pts], fill=255)
    out.paste(rgrad(size, size, C("#ffe45c"), C("#e8381a"), (0.34, 0.32), 0.70), (0, 0), mask)
    rim = new(size, size)
    ImageDraw.Draw(rim).polygon([(x * size, y * size) for x, y in pts], outline=C("#b3260f") + (150,),
                                width=max(2, size // 40))
    rim.putalpha(ImageChops.multiply(rim.getchannel("A"), mask))
    out = Image.alpha_composite(out, rim)
    d = ImageDraw.Draw(out)
    leaf = spline([(0.50, 0.10), (0.62, 0.0), (0.80, 0.02), (0.88, 0.12), (0.74, 0.16), (0.58, 0.15)], True, 10)
    d.polygon([(x * size, y * size) for x, y in leaf], fill=C("#2e9e4f"))
    d.line([(0.52 * size, 0.10 * size), (0.84 * size, 0.09 * size)], fill=C("#1d6b35"), width=max(1, size // 60))
    hl = new(size, size)
    ImageDraw.Draw(hl).ellipse([0.22 * size, 0.26 * size, 0.40 * size, 0.48 * size], fill=(255, 255, 255, 80))
    return Image.alpha_composite(out, hl.filter(ImageFilter.GaussianBlur(size * 0.025)))


def car(W, body_top, body_bot, glass=C("#0b1a26")):
    """Sports car in side view, nose to the left; units of the car length."""
    H = int(W * 0.30)
    out = new(W, H)

    def P(pts):
        return [(x * W, y * W) for x, y in pts]

    mask = Image.new("L", (W, H), 0)
    md = ImageDraw.Draw(mask)
    md.polygon(spline(P(CAR), True, 10), fill=255)
    for wx in (0.19, 0.81):
        md.ellipse([(wx - 0.080) * W, (0.208 - 0.080) * W, (wx + 0.080) * W, (0.208 + 0.080) * W], fill=0)
    out.paste(vgrad(W, H, [(0.0, body_top), (0.45, mix(body_top, body_bot, 0.35)), (1.0, body_bot)]), (0, 0), mask)
    lay = new(W, H)
    d = ImageDraw.Draw(lay)
    win = spline(P([(0.275, 0.092), (0.37, 0.046), (0.46, 0.019), (0.58, 0.017), (0.70, 0.041), (0.80, 0.079),
                    (0.55, 0.088), (0.30, 0.092)]), True, 8)
    d.polygon(win, fill=glass + (255,))
    d.line(P([(0.555, 0.017), (0.565, 0.088)]), fill=body_bot + (255,), width=max(2, W // 120))
    d.line(P([(0.03, 0.135), (0.24, 0.105), (0.90, 0.092)]), fill=(255, 255, 255, 100), width=max(2, W // 110))
    d.polygon(P([(0.008, 0.165), (0.055, 0.142), (0.06, 0.168), (0.012, 0.185)]), fill=(255, 250, 220, 255))
    d.polygon(P([(0.992, 0.135), (0.95, 0.118), (0.95, 0.142), (0.994, 0.155)]), fill=(255, 40, 40, 255))
    lay.putalpha(ImageChops.multiply(lay.getchannel("A"), mask))
    out = Image.alpha_composite(out, lay)
    d = ImageDraw.Draw(out)
    for wx in (0.19, 0.81):
        cx, cy = wx * W, 0.208 * W
        d.ellipse([cx - 0.070 * W, cy - 0.070 * W, cx + 0.070 * W, cy + 0.070 * W], fill=C("#101114"))
        d.ellipse([cx - 0.046 * W, cy - 0.046 * W, cx + 0.046 * W, cy + 0.046 * W], fill=C("#b9bec6"))
        d.ellipse([cx - 0.015 * W, cy - 0.015 * W, cx + 0.015 * W, cy + 0.015 * W], fill=C("#2a2d33"))
    return out.crop(out.getbbox())


def disco(r):
    n = 2 * r
    yy, xx = np.mgrid[0:n, 0:n].astype(np.float64)
    nx, ny = (xx - r + 0.5) / r, (yy - r + 0.5) / r
    rr = nx * nx + ny * ny
    nz = np.sqrt(np.clip(1.0 - rr, 0.0, 1.0))
    lon, lat = np.arctan2(nx, nz), np.arcsin(np.clip(ny, -1.0, 1.0))
    cu, cv = 22, 12
    fu, fv = (lon / (2.0 * math.pi) + 0.5) * cu, (lat / math.pi + 0.5) * cv
    lu, lv = fu - np.floor(fu), fv - np.floor(fv)
    clu, clv = (np.floor(fu) + 0.5) / cu * 2.0 * math.pi - math.pi, (np.floor(fv) + 0.5) / cv * math.pi - math.pi / 2.0
    cnx, cny, cnz = np.cos(clv) * np.sin(clu), np.sin(clv), np.cos(clv) * np.cos(clu)
    light = np.clip(cnx * -0.45 + cny * -0.55 + cnz * 0.70, 0.0, 1.0)
    sparkle = np.random.RandomState(5).rand(cv, cu)[np.clip(fv.astype(int), 0, cv - 1), np.clip(fu.astype(int), 0, cu - 1)]
    shade = 0.16 + 0.85 * light ** 1.5 + 0.9 * (sparkle > 0.93)
    shade = np.where((lu < 0.08) | (lu > 0.92) | (lv < 0.10) | (lv > 0.90), shade * 0.35, shade)
    arr = np.zeros((n, n, 4), dtype=np.uint8)
    arr[..., 0] = np.clip(shade * 235, 0, 255).astype(np.uint8)
    arr[..., 1] = np.clip(shade * 230, 0, 255).astype(np.uint8)
    arr[..., 2] = np.clip(shade * 255, 0, 255).astype(np.uint8)
    arr[..., 3] = np.where(rr <= 1.0, 255, 0)
    return Image.fromarray(arr, "RGBA")


def globe(r, line, fill):
    n = 2 * r + 8
    out = new(n, n)
    d = ImageDraw.Draw(out)
    c = n / 2.0
    d.ellipse([c - r, c - r, c + r, c + r], fill=fill + (255,), outline=line + (255,), width=max(2, r // 26))
    for k in (0.33, 0.66):
        d.ellipse([c - r * k, c - r, c + r * k, c + r], outline=line + (255,), width=max(1, r // 55))
    for k in (-0.5, 0.0, 0.5):
        yy = c + r * k
        hw = r * math.sqrt(1.0 - k * k)
        d.ellipse([c - hw, yy - hw * 0.22, c + hw, yy + hw * 0.22], outline=line + (255,), width=max(1, r // 55))
    d.line([c, c - r, c, c + r], fill=line + (255,), width=max(1, r // 55))
    return out


def watch(r):
    n = int(r * 2.6)
    out = new(n, n)
    d = ImageDraw.Draw(out)
    c = n / 2.0
    d.rectangle([c - r * 0.55, 0, c + r * 0.55, n], fill=C("#17110d"))
    for k in range(1, 7):
        yy = n * k / 7.0
        d.line([c - r * 0.5, yy, c + r * 0.5, yy], fill=C("#2e2118"), width=max(1, r // 40))
    d.ellipse([c - r, c - r, c + r, c + r], fill=C("#d4a537"))
    d.ellipse([c - r * 0.92, c - r * 0.92, c + r * 0.92, c + r * 0.92], fill=C("#8a6a1f"))
    face = rgrad(n, n, C("#1b463a"), C("#06110e"), (0.5, 0.5), 0.36)
    m = Image.new("L", (n, n), 0)
    ImageDraw.Draw(m).ellipse([c - r * 0.85, c - r * 0.85, c + r * 0.85, c + r * 0.85], fill=255)
    out.paste(face, (0, 0), m)
    for k in range(60):
        a = k * math.pi / 30.0
        r0 = r * (0.69 if k % 5 == 0 else 0.76)
        d.line([c + r0 * math.sin(a), c - r0 * math.cos(a), c + r * 0.81 * math.sin(a), c - r * 0.81 * math.cos(a)],
               fill=C("#f5d98a"), width=max(1, r // (38 if k % 5 == 0 else 90)))
    for ang, ln, wd in ((-60.0, 0.42, 22), (60.0, 0.62, 16)):
        a = math.radians(ang)
        d.line([c, c, c + r * ln * math.sin(a), c - r * ln * math.cos(a)], fill=C("#fff3c4"), width=max(2, r // wd))
    d.ellipse([c - r * 0.05, c - r * 0.05, c + r * 0.05, c + r * 0.05], fill=C("#d4a537"))
    d.rectangle([c + r * 0.97, c - r * 0.10, c + r * 1.14, c + r * 0.10], fill=C("#d4a537"))
    return out


def coco(r):
    n = int(r * 3.4)
    out = new(n, n)
    d = ImageDraw.Draw(out)
    c = n / 2.0
    cy = c + r * 0.30
    d.line([c + r * 0.10, cy - r * 0.20, c + r * 0.80, cy - r * 1.80], fill=C("#ffffff"), width=max(3, r // 8))
    for k in range(6):
        t0, t1 = k / 6.0, k / 6.0 + 0.08
        d.line([c + r * (0.10 + 0.70 * t0), cy - r * (0.20 + 1.60 * t0), c + r * (0.10 + 0.70 * t1),
                cy - r * (0.20 + 1.60 * t1)], fill=C("#e63946"), width=max(3, r // 8))
    ux, uy = c - r * 0.25, cy - r * 1.30
    d.line([c - r * 0.05, cy - r * 0.30, ux, uy], fill=C("#7a4a21"), width=max(2, r // 20))
    for k in range(6):
        a0, a1 = math.pi * k / 6.0, math.pi * (k + 1) / 6.0
        d.polygon([(ux, uy), (ux - r * 0.90 * math.cos(a0), uy - r * 0.55 * math.sin(a0)),
                   (ux - r * 0.90 * math.cos(a1), uy - r * 0.55 * math.sin(a1))],
                  fill=(C("#ff4d6d"), C("#ffffff"))[k % 2])
    d.ellipse([c - r, cy - r * 0.82, c + r, cy + r * 0.82], fill=C("#4f2d14"))
    d.ellipse([c - r * 0.92, cy - r * 0.74, c + r * 0.92, cy + r * 0.74], fill=C("#7a4a21"))
    d.ellipse([c - r * 0.86, cy - r * 0.82, c + r * 0.86, cy + r * 0.44], fill=C("#fffaf0"))
    d.ellipse([c - r * 0.74, cy - r * 0.72, c + r * 0.74, cy + r * 0.28], fill=C("#f1e6cc"))
    d.ellipse([c + r * 0.45, cy - r * 1.04, c + r * 1.07, cy - r * 0.42], fill=C("#5aa63a"))
    d.ellipse([c + r * 0.54, cy - r * 0.95, c + r * 0.98, cy - r * 0.51], fill=C("#d9f2a0"))
    return out


def surfboard(w, h, c0, c1, stripe):
    pts = []
    n = 40
    for k in range(n + 1):
        t = k / float(n)
        hw = w * 0.5 * (math.sin(math.pi * t ** 0.85) ** 0.6) * (1.0 - 0.25 * t)
        pts.append((w / 2.0 + hw, h * t))
    poly = pts + [(w - x, y) for x, y in reversed(pts)]
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).polygon(poly, fill=255)
    out = new(w, h)
    out.paste(lgrad(w, h, [(0.0, c0), (1.0, c1)]), (0, 0), mask)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    d.polygon([(w * 0.43, 0), (w * 0.57, 0), (w * 0.55, h), (w * 0.45, h)], fill=stripe + (255,))
    d.line([(w * 0.5, 0), (w * 0.5, h)], fill=mix(stripe, c0, 0.4) + (255,), width=max(1, w // 30))
    lay.putalpha(ImageChops.multiply(lay.getchannel("A"), mask))
    return Image.alpha_composite(out, lay)


def diamond(s):
    out = new(s, s)
    d = ImageDraw.Draw(out)
    def Q(pts):
        return [(x * s, y * s) for x, y in pts]
    T = [(0.22, 0.12), (0.78, 0.12), (1.0, 0.38), (0.5, 0.95), (0.0, 0.38)]
    d.polygon(Q([(0.0, 0.38), (0.11, 0.38), (0.22, 0.12)]), fill=C("#a67c1e"))
    d.polygon(Q([(0.89, 0.38), (1.0, 0.38), (0.78, 0.12)]), fill=C("#8a6a1f"))
    xs = [0.22, 0.39, 0.61, 0.78]
    for k, col in enumerate(("#fff3c4", "#f5d98a", "#d4a537")):
        mid = (xs[k] + xs[k + 1]) / 2.0
        d.polygon(Q([(xs[k], 0.12), (xs[k + 1], 0.12), (mid + 0.11, 0.38), (mid - 0.11, 0.38)]), fill=C(col))
    d.polygon(Q([(0.0, 0.38), (0.11, 0.38), (0.5, 0.95)]), fill=C("#b8892a"))
    d.polygon(Q([(0.89, 0.38), (1.0, 0.38), (0.5, 0.95)]), fill=C("#8a6a1f"))
    d.polygon(Q([(0.11, 0.38), (0.5, 0.38), (0.5, 0.95)]), fill=C("#f5d98a"))
    d.polygon(Q([(0.5, 0.38), (0.89, 0.38), (0.5, 0.95)]), fill=C("#e0b548"))
    ln = C("#6b4f12")
    d.line(Q([(0.0, 0.38), (1.0, 0.38)]), fill=ln, width=max(1, s // 80))
    for x in (0.11, 0.5, 0.89):
        d.line(Q([(x, 0.38), (0.5, 0.95)]), fill=ln, width=max(1, s // 100))
    d.line(Q(T + [T[0]]), fill=ln, width=max(1, s // 70), joint="curve")
    return out


def crowd(art, y, col, seed=3):
    rnd = random.Random(seed)
    lay = new(art.w, art.h)
    d = ImageDraw.Draw(lay)
    x = -art.w * 0.02
    while x < art.w * 1.02:
        s = art.h * rnd.uniform(0.085, 0.12)
        d.ellipse([x - s * 0.5, y - s * 2.3, x + s * 0.5, y - s * 1.3], fill=col)
        d.rounded_rectangle([x - s * 0.85, y - s * 1.45, x + s * 0.85, y + s * 2.0], radius=s * 0.4, fill=col)
        for sgn in (-1.0, 1.0):
            if rnd.random() < 0.6:
                a = rnd.uniform(-0.5, 0.5) + sgn * 0.3
                d.line([x + sgn * s * 0.7, y - s * 1.2, x + sgn * s * 0.7 + math.sin(a) * s * 1.7,
                        y - s * 1.2 - math.cos(a) * s * 1.7], fill=col, width=max(2, int(s * 0.28)))
        x += s * rnd.uniform(1.5, 2.1)
    art.over(lay)


def grid_floor(art, hy, vx, col):
    w, h = art.w, art.h
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for k in range(12):
        t = (k / 11.0) ** 1.8
        yy = hy + (h - hy) * t
        d.line([0, yy, w, yy], fill=col + (255,), width=max(1, int(SS * (1 + 2 * t))))
    for k in range(-16, 17):
        d.line([vx + k * w * 0.012, hy, vx + k * w * 0.16, h], fill=col + (255,), width=max(1, int(SS * 1.5)))
    m = Image.new("L", (w, h), 0)
    ImageDraw.Draw(m).rectangle([0, hy, w, h], fill=255)
    lay.putalpha(ImageChops.multiply(lay.getchannel("A"), m))
    art.over(lay, blur=0.012 * h, alpha=0.7)
    art.over(lay)
    lay = new(w, h)
    ImageDraw.Draw(lay).rectangle([0, hy - 0.004 * h, w, hy + 0.004 * h], fill=C("#ffd0f4") + (255,))
    art.over(lay, blur=0.008 * h, alpha=0.9)


def frond_spray(d, ox, oy, base, n, spread, ln, col, width, droop=0.22):
    for k in range(n):
        a = base + (k - (n - 1) / 2.0) * spread
        pts = []
        for j in range(15):
            t = j / 14.0
            pts.append((ox + ln * t * math.cos(a), oy - ln * t * math.sin(a) + droop * ln * t * t))
        d.line(pts, fill=col, width=width, joint="curve")
        for j in range(1, 29):
            t = j / 28.0
            px = ox + ln * t * math.cos(a)
            py = oy - ln * t * math.sin(a) + droop * ln * t * t
            ll = 0.15 * ln * (math.sin(math.pi * min(1.0, t * 1.05)) ** 0.7) + 3
            for sgn in (-1.0, 1.0):
                aa = a + sgn * (1.15 - 0.45 * t)
                d.polygon([(px, py), (px + ll * math.cos(aa), py - ll * math.sin(aa) + 0.10 * ll),
                           (px + 0.016 * ln * math.cos(a), py - 0.016 * ln * math.sin(a))], fill=col)


# ------------------------------------------------------------------ the ads

def ad_verano_cola(w, h):
    port = h > w
    art = Art(w, h, rgrad(w, h, C("#ff5a4a"), C("#a80b1c"), (0.55, 0.42), 0.85))
    ccx, ccy = (0.5, 0.50) if port else (0.74, 0.46)
    rays(art, ccx * w, ccy * h, (255, 255, 255), 20, 22, 0.1)
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([ccx * w - 0.40 * h, ccy * h - 0.40 * h, ccx * w + 0.40 * h, ccy * h + 0.40 * h],
                                fill=(255, 240, 220, 46))
    art.over(lay)
    bubbles(art, random.Random(4), 26, (ccx * w - 0.36 * h, ccy * h - 0.42 * h, ccx * w + 0.36 * h, ccy * h + 0.40 * h),
            0.008 * h, 0.04 * h)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    d.polygon(wave_pts(w, h, 0.80 * h, 0.03 * h, 0.5 * w, 0.0, h), fill=C("#c8142a") + (255,))
    d.polygon(wave_pts(w, h, 0.845 * h, 0.03 * h, 0.42 * w, 1.4, h), fill=C("#fff4e6") + (255,))
    d.polygon(wave_pts(w, h, 0.93 * h, 0.02 * h, 0.36 * w, 2.6, h), fill=C("#ffd9c7") + (255,))
    art.over(lay)
    ch = (0.52 if port else 0.74) * h
    paste_rot(art, can(int(ch * 0.40), int(ch), C("#ff3b30"), C("#b00d1e")), ccx * w, ccy * h, 8.0 if port else 13.0)
    if port:
        art.text((0.5 * w, 0.115 * h), "VERANO", "Heavy", 0.185 * w, (255, 255, 255, 255), tracking=0.006 * w,
                 shadow=(0, 0.012 * h, (90, 0, 10, 160)))
        art.text((0.5 * w, 0.225 * h), "COLA", "Heavy", 0.12 * w, C("#ffe1cf") + (255,), tracking=0.03 * w)
        art.text((0.5 * w, 0.905 * h), "TASTE THE TIDE", "SemiBold", 0.052 * w, C("#b00d1e") + (255,), tracking=0.012 * w)
    else:
        art.text((0.31 * w, 0.33 * h), "VERANO", "Heavy", 0.27 * h, (255, 255, 255, 255), tracking=0.008 * w,
                 shadow=(0, 0.014 * h, (90, 0, 10, 170)))
        art.text((0.31 * w, 0.555 * h), "COLA", "Heavy", 0.15 * h, C("#ffe1cf") + (255,), tracking=0.05 * w)
        art.text((0.31 * w, 0.715 * h), "TASTE THE TIDE", "SemiBold", 0.062 * h, (255, 255, 255, 255), tracking=0.022 * h)
        art.text((0.5 * w, 0.935 * h), "SERVE ICE COLD", "SemiBold", 0.04 * h, C("#b00d1e") + (255,), tracking=0.02 * h)
    return art


def ad_flamingo_air(w, h):
    port = h > w
    art = Art(w, h, vgrad(w, h, [(0.0, C("#2b1055")), (0.42, C("#b5179e")), (0.72, C("#ff6b6b")), (1.0, C("#ffb347"))]))
    rnd = random.Random(8)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for _ in range(70):
        x, y = rnd.uniform(0, w), rnd.uniform(0, 0.4 * h)
        r = rnd.uniform(0.8, 2.2) * SS
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, rnd.randint(90, 220)))
    art.over(lay)
    scx, scy, sr = (0.5, 0.52, 0.30 * w) if port else (0.72, 0.60, 0.30 * h)
    paste_rot(art, synth_sun(int(sr), C("#fff07a"), C("#ff3d6e")), scx * w, scy * h)
    hy = 0.76 * h if port else 0.80 * h
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    d.rectangle([0, hy, w, h], fill=C("#1b0b40") + (255,))
    for k in range(16):
        yy = hy + (h - hy) * (k + 0.5) / 16.0
        ww = (0.10 + 0.5 * rnd.random()) * w * (0.4 + 0.6 * k / 16.0)
        d.rectangle([scx * w - ww / 2.0, yy, scx * w + ww / 2.0, yy + (h - hy) * 0.018], fill=C("#ff7aa8") + (150,))
    art.over(lay)
    ps = 0.62 * w if port else 0.36 * w
    pl = new(int(ps), int(ps * 0.72))
    pd = ImageDraw.Draw(pl)
    pd.polygon([(x * ps, y * ps * 0.72) for x, y in PLANE], fill=(255, 255, 255, 255))
    ex, ey, erx, ery = PLANE_ENGINE
    pd.ellipse([(ex - erx) * ps, (ey - ery) * ps * 0.72, (ex + erx) * ps, (ey + ery) * ps * 0.72], fill=(255, 255, 255, 255))
    pcx, pcy = (0.52, 0.40) if port else (0.76, 0.43)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    trail = spline([(pcx * w + ps * 0.42, pcy * h + ps * 0.04), (pcx * w + ps * 0.72, pcy * h + ps * 0.22),
                    (w * 1.03, pcy * h + ps * 0.60)], False, 16)
    d.line(trail, fill=(255, 255, 255, 170), width=max(2, int(0.012 * h)), joint="curve")
    art.over(lay)
    paste_rot(art, pl, pcx * w, pcy * h, -16.0)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    if port:
        palm(d, 0.14 * w, h * 1.02, 0.42 * h, C("#12062b"), 0.10, 3)
        palm(d, 0.88 * w, h * 1.02, 0.36 * h, C("#12062b"), -0.14, 5)
    else:
        palm(d, 0.03 * w, h * 1.02, 0.72 * h, C("#12062b"), 0.10, 3)
        palm(d, 0.95 * w, h * 1.02, 0.60 * h, C("#12062b"), -0.12, 5)
    art.over(lay)
    if port:
        art.text((0.5 * w, 0.10 * h), "FLAMINGO", "Heavy", 0.17 * w, (255, 255, 255, 255), tracking=0.004 * w,
                 shadow=(0, 0.008 * h, (40, 10, 80, 170)))
        art.text((0.5 * w, 0.19 * h), "AIR", "Heavy", 0.15 * w, C("#fff07a") + (255,), tracking=0.03 * w)
        art.text((0.5 * w, 0.265 * h), "FLY THE COAST", "SemiBold", 0.045 * w, (255, 255, 255, 255), tracking=0.012 * w)
    else:
        art.text((0.30 * w, 0.24 * h), "FLAMINGO", "Heavy", 0.21 * h, (255, 255, 255, 255), tracking=0.006 * h,
                 shadow=(0, 0.012 * h, (40, 10, 80, 170)))
        art.text((0.30 * w, 0.455 * h), "AIR", "Heavy", 0.21 * h, C("#fff07a") + (255,), tracking=0.03 * h)
        art.text((0.30 * w, 0.625 * h), "FLY THE COAST", "SemiBold", 0.06 * h, (255, 255, 255, 255), tracking=0.03 * h)
    return art


def ad_radio_tide(w, h):
    port = h > w
    art = Art(w, h, vgrad(w, h, [(0.0, C("#05010f")), (0.6, C("#140633")), (1.0, C("#2a0845"))]))
    rnd = random.Random(2)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for _ in range(90):
        x, y = rnd.uniform(0, w), rnd.uniform(0, 0.6 * h)
        r = rnd.uniform(0.8, 2.0) * SS
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, rnd.randint(60, 200)))
    art.over(lay)
    hy = 0.70 * h if port else 0.80 * h
    scx, scy, sr = (0.5, 0.60, 0.30 * w) if port else (0.5, 0.68, 0.22 * h)
    paste_rot(art, synth_sun(int(sr), C("#ffe14d"), C("#ff2e88"), 7, 0.36), scx * w, scy * h)
    grid_floor(art, hy, scx * w, C("#ff2bd6"))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    n = 9 if port else 12
    for side in (-1.0, 1.0):
        for k in range(n):
            x0 = scx * w + side * (sr * 1.25 + k * (0.5 * w - sr * 1.25) / n)
            bh = (0.03 + 0.15 * rnd.random() ** 1.4) * h
            col = mix(C("#ff2bd6"), C("#00e5ff"), bh / (0.18 * h))
            d.rectangle([x0, hy - bh, x0 + (0.5 * w - sr * 1.25) / n * 0.72, hy], fill=col + (255,))
    art.over(lay, blur=0.012 * h, alpha=0.7)
    art.over(lay)
    if port:
        art.text((0.5 * w, 0.10 * h), "RADIO", "Heavy", 0.22 * w, (255, 255, 255, 255), tracking=0.01 * w,
                 glow=0.02 * h, glow_fill=C("#ff2bd6"))
        art.text((0.5 * w, 0.20 * h), "TIDE", "Heavy", 0.22 * w, (255, 255, 255, 255), tracking=0.03 * w,
                 glow=0.02 * h, glow_fill=C("#ff2bd6"))
        art.text((0.5 * w, 0.30 * h), "98.7 FM", "Heavy", 0.11 * w, C("#7df9ff") + (255,), tracking=0.01 * w,
                 glow=0.012 * h, glow_fill=C("#00e5ff"))
        art.text((0.5 * w, 0.93 * h), "THE SOUND OF SAN VERANO", "SemiBold", 0.043 * w, C("#7df9ff") + (255,),
                 tracking=0.008 * w)
    else:
        art.text((0.5 * w, 0.17 * h), "RADIO TIDE", "Heavy", 0.20 * h, (255, 255, 255, 255), tracking=0.012 * h,
                 glow=0.022 * h, glow_fill=C("#ff2bd6"))
        art.text((0.5 * w, 0.345 * h), "98.7 FM", "Heavy", 0.11 * h, C("#7df9ff") + (255,), tracking=0.02 * h,
                 glow=0.014 * h, glow_fill=C("#00e5ff"))
        art.text((0.5 * w, 0.94 * h), "THE SOUND OF SAN VERANO", "SemiBold", 0.05 * h, C("#7df9ff") + (255,),
                 tracking=0.02 * h)
    return art


def ad_luxe(w, h):
    port = h > w
    art = Art(w, h, rgrad(w, h, C("#22222a"), C("#040405"), (0.5, 0.42), 0.8))
    if port:
        paste_rot(art, diamond(int(0.62 * w)), 0.5 * w, 0.27 * h)
        art.text_grad((0.5 * w, 0.585 * h), "LUXE", "Heavy", 0.25 * w, GOLD, tracking=0.02 * w)
        art.text((0.5 * w, 0.70 * h), "CASINO & RESORT", "Medium", 0.055 * w, C("#f5d98a") + (255,), tracking=0.016 * w)
        art.text((0.5 * w, 0.755 * h), "SAN VERANO", "Regular", 0.042 * w, C("#d4a537") + (255,), tracking=0.02 * w)
        sparkles = ((0.16, 0.14, 0.03), (0.84, 0.20, 0.04), (0.80, 0.44, 0.025), (0.20, 0.47, 0.02))
    else:
        paste_rot(art, diamond(int(0.56 * h)), 0.185 * w, 0.50 * h)
        art.text_grad((0.61 * w, 0.36 * h), "LUXE", "Heavy", 0.34 * h, GOLD, tracking=0.02 * w)
        lay = new(w, h)
        ImageDraw.Draw(lay).rectangle([0.39 * w, 0.555 * h, 0.83 * w, 0.555 * h + 0.006 * h], fill=C("#d4a537") + (255,))
        art.over(lay)
        art.text((0.61 * w, 0.64 * h), "CASINO & RESORT", "Medium", 0.068 * h, C("#f5d98a") + (255,), tracking=0.022 * h)
        art.text((0.61 * w, 0.75 * h), "SAN VERANO", "Regular", 0.05 * h, C("#d4a537") + (255,), tracking=0.03 * h)
        sparkles = ((0.34, 0.16, 0.035), (0.88, 0.20, 0.05), (0.30, 0.70, 0.03), (0.93, 0.62, 0.025), (0.08, 0.24, 0.03))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for (x, y, r) in sparkles:
        d.polygon(star4(x * w, y * h, r * h), fill=C("#fff6d0") + (255,))
    art.over(lay, blur=0.012 * h, alpha=0.8)
    art.over(lay)
    vignette(art, 0.5)
    return art


def ad_mango_mambo(w, h):
    port = h > w
    art = Art(w, h, vgrad(w, h, [(0.0, C("#ffd23f")), (1.0, C("#ff8a1f"))]))
    lay = new(w, h)
    ImageDraw.Draw(lay).polygon([(0, 0.62 * h), (w, 0.30 * h), (w, h), (0, h)], fill=C("#ff7a1a") + (255,))
    art.over(lay)
    halftone(art, (0.5 * w, 0.0, w, 0.5 * h), (255, 255, 255), 0.03 * h, 0.016 * h, (-1, 1), 120)
    mcx, mcy, ms = (0.5, 0.33, 0.58 * w) if port else (0.745, 0.50, 0.70 * h)
    rnd = random.Random(6)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for _ in range(14):
        a, rr = rnd.uniform(0, 2 * math.pi), ms * rnd.uniform(0.52, 0.78)
        r = ms * rnd.uniform(0.02, 0.06)
        x, y = mcx * w + rr * math.cos(a), mcy * h + rr * math.sin(a)
        d.ellipse([x - r, y - r, x + r, y + r], fill=(C("#ffb627"), C("#ff6a13"), C("#fff1a8"))[rnd.randint(0, 2)] + (255,))
    art.over(lay)
    paste_rot(art, mango(int(ms)), mcx * w, mcy * h, 10.0)
    bl = new(int(ms * 0.5), int(ms * 0.9))
    bd = ImageDraw.Draw(bl)
    bd.polygon([(x * ms * 0.5, y * ms * 0.9) for x, y in BOLT], fill=C("#ffffff"))
    bd.line([(x * ms * 0.5, y * ms * 0.9) for x, y in BOLT + [BOLT[0]]], fill=C("#3b0d54"), width=max(2, int(ms * 0.02)),
            joint="curve")
    paste_rot(art, bl, mcx * w - ms * 0.42, mcy * h + ms * 0.12, -12.0)
    purple = C("#3b0d54") + (255,)
    if port:
        art.text((0.5 * w, 0.665 * h), "MANGO", "Heavy", 0.21 * w, purple, tracking=0.004 * w)
        art.text((0.5 * w, 0.785 * h), "MAMBO", "Heavy", 0.21 * w, (255, 255, 255, 255), tracking=0.004 * w,
                 stroke=0.012 * w, stroke_fill=purple)
        art.text((0.5 * w, 0.875 * h), "ENERGY DRINK", "SemiBold", 0.062 * w, purple, tracking=0.02 * w)
    else:
        art.text((0.30 * w, 0.29 * h), "MANGO", "Heavy", 0.25 * h, purple, tracking=0.006 * h)
        art.text((0.31 * w, 0.53 * h), "MAMBO", "Heavy", 0.25 * h, (255, 255, 255, 255), tracking=0.006 * h,
                 stroke=0.014 * h, stroke_fill=purple)
        art.text((0.305 * w, 0.715 * h), "ENERGY DRINK", "SemiBold", 0.068 * h, purple, tracking=0.03 * h)
        art.text((0.305 * w, 0.80 * h), "ZERO SLEEP. 100% TROPIC.", "SemiBold", 0.04 * h, (255, 255, 255, 255),
                 tracking=0.012 * h)
    return art


def ad_pacifica(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#0e8791")), (1.0, C("#063b4a"))]))
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([0.90 * w - 0.20 * h, 0.13 * h - 0.20 * h, 0.90 * w + 0.20 * h, 0.13 * h + 0.20 * h],
                                fill=C("#fff1d0") + (255,))
    art.over(lay)
    for (y0, amp, col, ph) in ((0.56, 0.07, "#159aa3", 0.0), (0.68, 0.06, "#0b7480", 1.3), (0.82, 0.05, "#07505f", 2.4)):
        lay = new(w, h)
        d = ImageDraw.Draw(lay)
        pts = wave_pts(w, h, y0 * h, amp * h, 0.55 * w, ph, h)
        d.polygon(pts, fill=C(col) + (255,))
        d.line(pts[1:-1], fill=C("#e9fbff") + (255,), width=max(2, int(0.008 * h)), joint="curve")
        art.over(lay)
    paste_rot(art, bottle(int(0.20 * h), int(0.86 * h)), 0.19 * w, 0.50 * h, -6.0)
    art.text((0.555 * w, 0.27 * h), "PACIFICA", "Heavy", 0.20 * h, C("#fff1d0") + (255,), tracking=0.008 * h,
             shadow=(0, 0.012 * h, (3, 40, 52, 200)))
    bx, by, br = 0.875 * w, 0.53 * h, 0.105 * h
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([bx - br, by - br, bx + br, by + br], fill=C("#fff1d0") + (255,),
                                outline=C("#063b4a") + (255,), width=max(2, int(0.01 * h)))
    art.over(lay)
    art.text((bx, by), "BEER", "Heavy", 0.07 * h, C("#0b7480") + (255,))
    art.text((0.545 * w, 0.505 * h), "COLD AS THE PACIFIC", "SemiBold", 0.066 * h, (255, 255, 255, 255), tracking=0.016 * h)
    art.text((0.545 * w, 0.60 * h), "EST. 1987  ·  SAN VERANO", "Medium", 0.038 * h, C("#bfeef2") + (255,), tracking=0.014 * h)
    return art


def ad_solaris(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#0b0f15")), (0.66, C("#1d2733")), (0.68, C("#2b3644")), (1.0, C("#0c0f13"))]))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for k in range(9):
        yy = (0.44 + 0.03 * k) * h
        d.rectangle([0, yy, w, yy + 0.004 * h], fill=C("#ff3b30") + (30 + 10 * k,))
    art.over(lay, blur=0.004 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([0.16 * w, 0.80 * h, 0.84 * w, 0.94 * h], fill=C("#ff2a2a") + (130,))
    art.over(lay, blur=0.04 * h)
    paste_rot(art, car(int(0.56 * w), C("#ff4b3a"), C("#8f0b12")), 0.5 * w, 0.66 * h)
    art.text((0.5 * w, 0.16 * h), "SOLARIS", "Regular", 0.20 * h, (255, 255, 255, 255), tracking=0.05 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).rectangle([0.44 * w, 0.268 * h, 0.56 * w, 0.278 * h], fill=C("#ff3b30") + (255,))
    art.over(lay)
    art.text((0.5 * w, 0.335 * h), "THE NEW ELECTRIC SPORT", "Medium", 0.052 * h, C("#9fb3c8") + (255,), tracking=0.03 * h)
    return art


def ad_tidebreak(w, h):
    port = h > w
    art = Art(w, h, vgrad(w, h, [(0.0, C("#3fd0ff")), (1.0, C("#0a78c2"))]))
    scx, scy, sr = (0.5, 0.56, 0.30 * w) if port else (0.73, 0.44, 0.30 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([scx * w - sr, scy * h - sr, scx * w + sr, scy * h + sr], fill=C("#ffe066") + (255,))
    art.over(lay)
    lay = new(w, h)
    frond_spray(ImageDraw.Draw(lay), 0.0, 0.0, 0.40, 5, 0.22, (0.62 if port else 0.44) * w, C("#0b5d8f") + (255,),
               max(3, int(0.012 * h)), droop=0.45)
    art.over(lay)
    bh = (0.50 if port else 0.84) * h
    bcx, bcy = (scx, 0.60) if port else (scx, scy + 0.06)
    paste_rot(art, surfboard(int(bh * 0.2), int(bh), C("#ff5d73"), C("#ffb347"), C("#ffffff")), bcx * w, bcy * h, 12.0)
    lay = new(w, h)
    ImageDraw.Draw(lay).polygon(wave_pts(w, h, 0.90 * h, 0.025 * h, 0.4 * w, 0.7, h), fill=(255, 255, 255, 235))
    art.over(lay)
    if port:
        art.text((0.5 * w, 0.115 * h), "TIDE", "Heavy", 0.25 * w, (255, 255, 255, 255), tracking=0.01 * w,
                 shadow=(0, 0.01 * h, (6, 70, 130, 190)))
        art.text((0.5 * w, 0.235 * h), "BREAK", "Heavy", 0.25 * w, C("#ffe066") + (255,), tracking=0.01 * w,
                 shadow=(0, 0.01 * h, (6, 70, 130, 190)))
        art.text((0.5 * w, 0.95 * h), "SURF · SUN · REPEAT", "SemiBold", 0.05 * w, C("#0a78c2") + (255,), tracking=0.012 * w)
    else:
        art.text((0.31 * w, 0.33 * h), "TIDE", "Heavy", 0.27 * h, (255, 255, 255, 255), tracking=0.01 * h,
                 shadow=(0, 0.012 * h, (6, 70, 130, 190)))
        art.text((0.31 * w, 0.58 * h), "BREAK", "Heavy", 0.27 * h, C("#ffe066") + (255,), tracking=0.01 * h,
                 shadow=(0, 0.012 * h, (6, 70, 130, 190)))
        art.text((0.31 * w, 0.76 * h), "SURF · SUN · REPEAT", "SemiBold", 0.058 * h, (255, 255, 255, 255), tracking=0.02 * h)
    return art


def ad_neon_tide(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#0b0221")), (0.45, C("#2d0b59")), (0.78, C("#ff2e88")), (1.0, C("#ff9e3d"))]))
    paste_rot(art, synth_sun(int(0.27 * h), C("#ffe14d"), C("#ff2e88"), 7, 0.40), 0.5 * w, 0.66 * h)
    grid_floor(art, 0.78 * h, 0.5 * w, C("#ff2bd6"))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    palm(d, 0.08 * w, h * 1.03, 0.80 * h, C("#0b0221"), 0.12, 3)
    palm(d, 0.93 * w, h * 1.03, 0.70 * h, C("#0b0221"), -0.14, 9)
    art.over(lay)
    art.text_grad((0.5 * w, 0.20 * h), "NEON TIDE", "Heavy", 0.25 * h,
                  [(0.0, C("#3df5ff")), (0.45, C("#ffffff")), (0.55, C("#ffffff")), (1.0, C("#ff4fd8"))],
                  tracking=0.008 * h, glow=0.02 * h, glow_fill=C("#ff2e88"))
    art.text((0.5 * w, 0.365 * h), "THE CITY NEVER SLEEPS", "SemiBold", 0.055 * h, C("#7df9ff") + (255,), tracking=0.03 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).rounded_rectangle([0.42 * w, 0.875 * h, 0.58 * w, 0.955 * h], radius=0.01 * h, fill=(255, 255, 255, 255))
    art.over(lay)
    art.text((0.5 * w, 0.915 * h), "OUT NOW", "Heavy", 0.05 * h, C("#0b0221") + (255,), tracking=0.01 * h)
    return art


def ad_verano_nights(w, h):
    port = h > w
    art = Art(w, h, rgrad(w, h, C("#7b2cbf"), C("#10002b"), (0.5, 0.35), 0.85))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for (x0, x1, col) in ((0.0, 0.34, C("#ff4fd8")), (1.0, 0.62, C("#4fd8ff"))):
        d.polygon([(x0 * w, 0), (x1 * w, h)], fill=col + (46,))
        d.polygon([(x0 * w, 0), ((x0 + x1) * 0.5 * w, h)], fill=col + (30,))
    art.over(lay, blur=0.02 * h)
    bcx, bcy, br = (0.5, 0.34, 0.24 * w) if port else (0.77, 0.36, 0.24 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).line([bcx * w, 0, bcx * w, bcy * h - br], fill=(255, 255, 255, 200), width=max(2, int(0.006 * h)))
    art.over(lay)
    paste_rot(art, disco(int(br)), bcx * w, bcy * h)
    crowd(art, h * (1.14 if port else 1.10), C("#0a0118"), 3)
    if port:
        art.text((0.5 * w, 0.575 * h), "VERANO", "Heavy", 0.19 * w, (255, 255, 255, 255), tracking=0.006 * w)
        art.text((0.5 * w, 0.66 * h), "NIGHTS", "Heavy", 0.19 * w, C("#ff7ae0") + (255,), tracking=0.006 * w,
                 glow=0.016 * h, glow_fill=C("#ff2bd6"))
        art.text((0.5 * w, 0.72 * h), "OPEN TILL SUNRISE", "SemiBold", 0.048 * w, C("#ffe14d") + (255,), tracking=0.01 * w)
    else:
        art.text((0.34 * w, 0.24 * h), "VERANO", "Heavy", 0.22 * h, (255, 255, 255, 255), tracking=0.01 * h)
        art.text((0.34 * w, 0.45 * h), "NIGHTS", "Heavy", 0.22 * h, C("#ff7ae0") + (255,), tracking=0.01 * h,
                 glow=0.02 * h, glow_fill=C("#ff2bd6"))
        art.text((0.34 * w, 0.60 * h), "OPEN TILL SUNRISE", "SemiBold", 0.058 * h, C("#ffe14d") + (255,), tracking=0.022 * h)
        art.text((0.34 * w, 0.675 * h), "LIVE DJ  ·  COCKTAILS  ·  VIP", "Medium", 0.036 * h, (255, 255, 255, 255),
                 tracking=0.014 * h)
    return art


def ad_aqua_viva(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#19c3e6")), (1.0, C("#006ba6"))]))
    path = [(0.02 * w, 0.12 * h), (0.16 * w, 0.34 * h), (0.06 * w, 0.56 * h), (0.24 * w, 0.70 * h), (0.40 * w, 0.50 * h),
            (0.30 * w, 0.28 * h), (0.46 * w, 0.14 * h), (0.56 * w, 0.30 * h)]
    lay = new(w, h)
    band(ImageDraw.Draw(lay), path, 0.10 * h, C("#ffd60a"), C("#e85d04"))
    art.over(lay)
    rnd = random.Random(12)
    sx, sy = 0.56 * w, 0.33 * h
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for _ in range(22):
        a, rr = rnd.uniform(-math.pi, 0.0), rnd.uniform(0.03, 0.2) * h
        r = rnd.uniform(0.008, 0.028) * h
        x, y = sx + rr * math.cos(a) * 1.4, sy + rr * math.sin(a)
        d.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, 220))
    d.ellipse([sx - 0.10 * h, sy - 0.03 * h, sx + 0.10 * h, sy + 0.05 * h], fill=(255, 255, 255, 230))
    art.over(lay)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    pts = wave_pts(w, h, 0.80 * h, 0.025 * h, 0.45 * w, 0.5, h)
    d.polygon(pts, fill=C("#7fe3f5") + (255,))
    d.line(pts[1:-1], fill=(255, 255, 255, 255), width=max(2, int(0.012 * h)), joint="curve")
    d.ellipse([0.10 * w, 0.85 * h, 0.10 * w + 0.22 * h, 0.85 * h + 0.10 * h], fill=C("#ff4d6d") + (255,),
              outline=C("#ffffff") + (255,), width=max(2, int(0.012 * h)))
    art.over(lay)
    art.text((0.73 * w, 0.50 * h), "AQUA VIVA", "Heavy", 0.19 * h, (255, 255, 255, 255), tracking=0.006 * h,
             shadow=(0, 0.014 * h, (0, 60, 110, 200)))
    art.text((0.73 * w, 0.645 * h), "WATERPARK", "SemiBold", 0.08 * h, C("#ffd60a") + (255,), tracking=0.03 * h)
    art.text((0.73 * w, 0.74 * h), "MAKE A SPLASH THIS SUMMER", "Medium", 0.042 * h, (255, 255, 255, 255), tracking=0.012 * h)
    return art


def ad_san_verano_intl(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#ffffff")), (1.0, C("#d6e6f5"))]))
    gx, gy, gr = 0.20 * w, 0.50 * h, 0.34 * h
    paste_rot(art, globe(int(gr), C("#0b2545"), C("#eaf2fb")), gx, gy)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    for (a0, a1, lift) in ((-0.75, 0.5, 0.55), (-0.2, 2.2, 0.75), (0.6, 3.6, 0.45)):
        pts = []
        for k in range(33):
            t = k / 32.0
            a = a0 + (a1 - a0) * t
            r = gr * (1.0 + lift * math.sin(math.pi * t) * 0.55)
            pts.append((gx + r * math.cos(a) * 0.95, gy + r * math.sin(a) * 0.80))
        d.line(pts, fill=C("#ff6b5b") + (255,), width=max(2, int(0.008 * h)), joint="curve")
        d.ellipse([pts[0][0] - 0.014 * h, pts[0][1] - 0.014 * h, pts[0][0] + 0.014 * h, pts[0][1] + 0.014 * h],
                  fill=C("#ff6b5b") + (255,))
        d.ellipse([pts[-1][0] - 0.014 * h, pts[-1][1] - 0.014 * h, pts[-1][0] + 0.014 * h, pts[-1][1] + 0.014 * h],
                  fill=C("#0b2545") + (255,))
    art.over(lay)
    navy = C("#0b2545") + (255,)
    art.text((0.635 * w, 0.27 * h), "SAN VERANO", "Heavy", 0.16 * h, navy, tracking=0.006 * h)
    art.text((0.635 * w, 0.42 * h), "INTERNATIONAL", "Medium", 0.085 * h, navy, tracking=0.03 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).rectangle([0.435 * w, 0.515 * h, 0.835 * w, 0.515 * h + 0.008 * h], fill=C("#ff6b5b") + (255,))
    art.over(lay)
    art.text((0.635 * w, 0.63 * h), "NONSTOP TO 40 CITIES", "SemiBold", 0.07 * h, C("#ff6b5b") + (255,), tracking=0.012 * h)
    art.text((0.635 * w, 0.75 * h), "sanverano.aero", "Regular", 0.045 * h, C("#5b6b7f") + (255,), tracking=0.01 * h)
    return art


def ad_coco_loco(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#fff5dc")), (1.0, C("#ffd596"))]))
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    frond_spray(d, 0.0, 0.0, 0.75, 5, 0.26, 0.30 * w, C("#1f8a4c") + (255,), max(3, int(0.008 * h)))
    frond_spray(d, w, 0.0, math.pi - 0.55, 5, 0.26, 0.36 * w, C("#14633a") + (255,), max(3, int(0.008 * h)))
    frond_spray(d, w, h, math.pi + 0.45, 4, 0.24, 0.30 * w, C("#1f8a4c") + (255,), max(3, int(0.008 * h)), droop=-0.10)
    art.over(lay)
    paste_rot(art, coco(int(0.27 * h)), 0.745 * w, 0.57 * h)
    brown = C("#5a2d0c") + (255,)
    art.text((0.33 * w, 0.33 * h), "COCO", "Heavy", 0.27 * h, brown, tracking=0.01 * h)
    art.text((0.33 * w, 0.57 * h), "LOCO", "Heavy", 0.27 * h, C("#d7263d") + (255,), tracking=0.01 * h)
    art.text((0.33 * w, 0.745 * h), "COCONUT RUM", "SemiBold", 0.066 * h, brown, tracking=0.03 * h)
    return art


def ad_zenith(w, h):
    art = Art(w, h, rgrad(w, h, C("#17463a"), C("#03100c"), (0.3, 0.5), 0.9))
    paste_rot(art, watch(int(0.30 * h)), 0.22 * w, 0.5 * h)
    art.text_grad((0.64 * w, 0.34 * h), "ZENITH", "Regular", 0.19 * h, GOLD, tracking=0.05 * h)
    lay = new(w, h)
    ImageDraw.Draw(lay).rectangle([0.43 * w, 0.47 * h, 0.85 * w, 0.47 * h + 0.005 * h], fill=C("#d4a537") + (255,))
    art.over(lay)
    art.text((0.64 * w, 0.545 * h), "TIME, PERFECTED", "Medium", 0.058 * h, C("#f5d98a") + (255,), tracking=0.03 * h)
    art.text((0.64 * w, 0.66 * h), "GENEVA  ·  EST. 1889", "Regular", 0.04 * h, C("#b9a15a") + (255,), tracking=0.02 * h)
    vignette(art, 0.5)
    return art


def ad_visit(w, h):
    art = Art(w, h, vgrad(w, h, [(0.0, C("#3a0ca3")), (0.35, C("#f72585")), (0.62, C("#ff9e3d")), (0.715, C("#ffd166")),
                                 (0.725, C("#0b6e8f")), (1.0, C("#063b4a"))]))
    lay = new(w, h)
    ImageDraw.Draw(lay).ellipse([0.5 * w - 0.27 * w, 0.60 * h - 0.27 * w, 0.5 * w + 0.27 * w, 0.60 * h + 0.27 * w],
                                fill=C("#fff3b0") + (255,))
    art.over(lay)
    rnd = random.Random(31)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    x = -0.02 * w
    while x < w:
        bw = rnd.uniform(0.05, 0.11) * w
        bh = rnd.uniform(0.03, 0.15) * h
        d.rectangle([x, 0.725 * h - bh, x + bw, 0.73 * h], fill=C("#0a3d52") + (255,))
        x += bw + rnd.uniform(0.0, 0.02) * w
    for k in range(5):
        yy = 0.76 * h + k * 0.035 * h
        ww = (0.15 + 0.45 * rnd.random()) * w
        d.rectangle([0.5 * w - ww / 2.0, yy, 0.5 * w + ww / 2.0, yy + 0.006 * h], fill=C("#ffd166") + (140,))
    art.over(lay)
    lay = new(w, h)
    d = ImageDraw.Draw(lay)
    palm(d, 0.12 * w, h * 1.02, 0.58 * h, C("#06283d"), 0.12, 3)
    palm(d, 0.90 * w, h * 1.02, 0.50 * h, C("#06283d"), -0.14, 7)
    art.over(lay)
    art.text((0.5 * w, 0.085 * h), "VISIT", "SemiBold", 0.07 * w, (255, 255, 255, 255), tracking=0.04 * w)
    art.text((0.5 * w, 0.185 * h), "SAN VERANO", "Heavy", 0.135 * w, (255, 255, 255, 255), tracking=0.002 * w,
             shadow=(0, 0.008 * h, (60, 10, 110, 190)))
    art.text((0.5 * w, 0.285 * h), "WHERE THE SUN STAYS", "SemiBold", 0.045 * w, C("#ffe14d") + (255,), tracking=0.012 * w)
    return art


ADS = {
    "verano_cola": (ad_verano_cola, "both"),
    "flamingo_air": (ad_flamingo_air, "both"),
    "radio_tide": (ad_radio_tide, "both"),
    "luxe": (ad_luxe, "both"),
    "mango_mambo": (ad_mango_mambo, "both"),
    "tidebreak": (ad_tidebreak, "both"),
    "verano_nights": (ad_verano_nights, "both"),
    "pacifica_beer": (ad_pacifica, "land"),
    "solaris": (ad_solaris, "land"),
    "neon_tide": (ad_neon_tide, "land"),
    "aqua_viva": (ad_aqua_viva, "land"),
    "san_verano_intl": (ad_san_verano_intl, "land"),
    "coco_loco": (ad_coco_loco, "land"),
    "zenith": (ad_zenith, "land"),
    "visit_san_verano": (ad_visit, "port"),
}


# ------------------------------------------------------------------ foliage

def gen_frond():
    W, H = 1024, 256
    S = 2
    img = new(W * S, H * S)
    d = ImageDraw.Draw(img)
    rnd = random.Random(11)
    n = 52
    for k in range(n):
        t = (k + 0.5) / float(n)
        x0 = (20 + t * (W - 44)) * S
        ln = (H * 0.47) * S * (math.sin(math.pi * (0.06 + 0.94 * t) ** 0.8) ** 0.55) * rnd.uniform(0.9, 1.0) + 6
        for side in (-1.0, 1.0):
            ang = math.radians(50 - 20 * t)
            ex = x0 + math.cos(ang) * ln * 0.95
            ey = H * S / 2.0 + side * math.sin(ang) * ln
            wd = 7.0 * S * (1.0 - 0.45 * t)
            g = mix(C("#2c6b2f"), C("#9cc24a"), min(1.0, t * 0.65 + rnd.uniform(0.0, 0.35)))
            d.polygon([(x0 - wd, H * S / 2.0), (x0 + wd, H * S / 2.0), (ex, ey)], fill=g + (255,))
            d.line([(x0, H * S / 2.0), (ex, ey)], fill=mix(g, (0, 0, 0), 0.28) + (255,), width=S)
    d.polygon([(8 * S, H * S / 2.0 - 6 * S), ((W - 10) * S, H * S / 2.0 - 1.5 * S), ((W - 10) * S, H * S / 2.0 + 1.5 * S),
               (8 * S, H * S / 2.0 + 6 * S)], fill=C("#a9a25c") + (255,))
    img.resize((W, H), Image.LANCZOS).save(os.path.join(OUT_PROPS, "frond.png"))


def leaf_shape(cx, cy, ln, rot, aspect=0.36):
    pts = []
    for k in range(9):
        t = k / 8.0
        pts.append((t * ln, ln * aspect * (math.sin(math.pi * t) ** 0.8)))
    pts += [(x, -y) for x, y in reversed(pts)]
    ca, sa = math.cos(rot), math.sin(rot)
    return [(cx + x * ca - y * sa, cy + x * sa + y * ca) for x, y in pts]


def leaf_half(cx, cy, ln, rot, aspect=0.36, side=1.0):
    """One half of a leaf: out along one edge from the stalk to the tip, back along the midrib."""
    pts = []
    for k in range(9):
        t = k / 8.0
        pts.append((t * ln, side * ln * aspect * (math.sin(math.pi * t) ** 0.8)))
    ca, sa = math.cos(rot), math.sin(rot)
    return [(cx + x * ca - y * sa, cy + x * sa + y * ca) for x, y in pts]


def gen_leaves():
    """A dense spray of leaves on forking twigs, lit from the upper left, for tree and bush cards."""
    S, K = 512, 3
    N = S * K
    rnd = random.Random(23)
    img = new(N, N)
    d = ImageDraw.Draw(img)
    # the dark heart that keeps a crown from looking hollow
    for _ in range(9):
        cx, cy = N * rnd.uniform(0.43, 0.57), N * rnd.uniform(0.43, 0.57)
        r = N * rnd.uniform(0.15, 0.23)
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=C("#0f2915") + (255,))
    dark, light, yellow = C("#174a20"), C("#7fbb42"), C("#b9c94a")
    c0 = (N / 2.0, N / 2.0)

    def curve(p0, p1, p2, t):
        u = 1.0 - t
        x = u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0]
        y = u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1]
        dx = 2 * u * (p1[0] - p0[0]) + 2 * t * (p2[0] - p1[0])
        dy = 2 * u * (p1[1] - p0[1]) + 2 * t * (p2[1] - p1[1])
        return x, y, math.atan2(dy, dx)

    def twig(x, y, ang, ln, bend):
        ex, ey = x + math.cos(ang) * ln, y + math.sin(ang) * ln
        mx = (x + ex) / 2.0 - math.sin(ang) * bend * ln * 0.5
        my = (y + ey) / 2.0 + math.cos(ang) * bend * ln * 0.5
        return ((x, y), (mx, my), (ex, ey))

    twigs = []          # (points, depth, leaf size at the base, leaf size at the tip, leaf pairs)
    # nine sprays that start from different points and reach outward: a clump, not one rosette
    for k in range(9):
        a = 2 * math.pi * (k + rnd.uniform(-0.35, 0.35)) / 9.0
        off = N * rnd.uniform(0.03, 0.15)
        ln = N * rnd.uniform(0.19, 0.28)
        depth = rnd.random()
        main = twig(c0[0] + math.cos(a) * off, c0[1] + math.sin(a) * off, a + rnd.uniform(-0.45, 0.45), ln, rnd.uniform(-0.5, 0.5))
        twigs.append((main, depth, 0.060, 0.038, 12))
        for (t, sgn) in ((0.28, 1.0), (0.44, -1.0), (0.60, 1.0), (0.76, -1.0)):
            x, y, th = curve(main[0], main[1], main[2], t + rnd.uniform(-0.05, 0.05))
            side = twig(x, y, th + sgn * math.radians(rnd.uniform(36, 64)), ln * rnd.uniform(0.32, 0.46), rnd.uniform(-0.5, 0.5))
            twigs.append((side, depth * rnd.uniform(0.7, 1.0), 0.052, 0.034, 7))
    for k in range(5):
        inner = twig(c0[0] + rnd.uniform(-0.10, 0.10) * N, c0[1] + rnd.uniform(-0.10, 0.10) * N, rnd.uniform(0, 2 * math.pi),
                     N * rnd.uniform(0.10, 0.17), rnd.uniform(-0.6, 0.6))
        twigs.append((inner, rnd.random() * 0.8, 0.058, 0.040, 8))
    twigs.sort(key=lambda tw: tw[1])
    for (pts, depth, s0, s1, steps) in twigs:
        p0, p1, p2 = pts
        line = [curve(p0, p1, p2, i / 10.0)[:2] for i in range(11)]
        ln = math.hypot(p2[0] - p0[0], p2[1] - p0[1])
        # a soft shadow under the whole spray separates it from the layers behind it
        sh = new(N, N)
        ImageDraw.Draw(sh).line(line, fill=(6, 20, 10, 150), width=max(2, int(ln * 0.30)), joint="curve")
        sh = sh.filter(ImageFilter.GaussianBlur(N * 0.014))
        sh.putalpha(ImageChops.multiply(sh.getchannel("A"), img.getchannel("A").point(lambda v: 255 if v > 0 else 0)))
        img = Image.alpha_composite(img, sh)
        d = ImageDraw.Draw(img)
        d.line(line, fill=C("#3a2a16") + (255,), width=max(2, K))
        for i in range(1, steps + 2):
            end = i > steps
            t = 1.0 if end else i / float(steps)
            x, y, th = curve(p0, p1, p2, t)
            size = N * (s1 * 1.15 if end else s0 + (s1 - s0) * t) * rnd.uniform(0.82, 1.15)
            for sgn in ((1.0,) if end else (-1.0, 1.0)):
                rot = th if end else th + sgn * math.radians(56 - 20 * t + rnd.uniform(-14, 14))
                sun = max(0.0, min(1.0, 0.5 + (-(y - N / 2.0) - 0.35 * (x - N / 2.0)) / (N * 0.55)))
                v = (0.30 + 0.70 * depth) * (0.40 + 0.60 * sun) * rnd.uniform(0.80, 1.08)
                g = mix(dark, light, min(1.0, v))
                if rnd.random() < 0.05:
                    g = mix(g, yellow, 0.7)
                d.polygon(leaf_shape(x, y, size, rot), fill=g + (255,))
                lit = (255, 255, 255) if math.sin(rot) + math.cos(rot) > 0.0 else (0, 0, 0)
                d.polygon(leaf_half(x, y, size, rot, 0.36, 1.0), fill=mix(g, lit, 0.13) + (255,))
                d.polygon(leaf_half(x, y, size, rot, 0.36, -1.0), fill=mix(g, (0, 0, 0) if lit[0] else (255, 255, 255), 0.13) + (255,))
                d.line([(x, y), (x + size * 0.92 * math.cos(rot), y + size * 0.92 * math.sin(rot))],
                       fill=mix(g, (0, 0, 0), 0.32) + (255,), width=max(1, K // 2 + 1))
    img.resize((S, S), Image.LANCZOS).save(os.path.join(OUT_PROPS, "leaves.png"))


def wrap_blur(a, axis, radius):
    out = np.zeros_like(a)
    for k in range(-radius, radius + 1):
        out += np.roll(a, k, axis=axis)
    return out / float(2 * radius + 1)


def gen_barks():
    rs = np.random.RandomState(3)
    W, H = 256, 512
    # palm: stacked rings, fibrous
    base = rs.rand(H, W)
    fib = wrap_blur(wrap_blur(base, 0, 2), 1, 14)
    fib = (fib - fib.min()) / (fib.max() - fib.min())
    yy = np.arange(H)[:, None]
    ring = ((yy % 32) / 32.0)
    band = np.clip(ring * 2.2, 0.0, 1.0) ** 0.7
    v = 0.34 + 0.30 * fib + 0.26 * band
    col = np.stack([v * 0.78, v * 0.66, v * 0.52], axis=-1)
    Image.fromarray(np.clip(col * 255, 0, 255).astype(np.uint8), "RGB").save(os.path.join(OUT_PROPS, "bark_palm.png"))
    # tree: vertical ridges
    base = rs.rand(H, W)
    rid = wrap_blur(wrap_blur(base, 0, 26), 1, 2)
    rid = (rid - rid.min()) / (rid.max() - rid.min())
    fine = wrap_blur(rs.rand(H, W), 1, 1)
    v = 0.22 + 0.50 * rid + 0.10 * fine
    col = np.stack([v * 0.62, v * 0.50, v * 0.40], axis=-1)
    Image.fromarray(np.clip(col * 255, 0, 255).astype(np.uint8), "RGB").save(os.path.join(OUT_PROPS, "bark_tree.png"))


def gen_shrub():
    S = 512
    K = 2
    img = new(S * K, S * K, C("#173d1c") + (255,))
    d = ImageDraw.Draw(img)
    rnd = random.Random(41)
    for _ in range(900):
        cx, cy = rnd.uniform(0, S * K), rnd.uniform(0, S * K)
        ln = S * K * rnd.uniform(0.035, 0.07)
        rot = rnd.uniform(0, 2 * math.pi)
        g = mix(C("#1f5c26"), C("#7dbb43"), rnd.random() ** 1.3)
        if rnd.random() < 0.05:
            g = C("#c3cf55")
        pts = leaf_shape(cx, cy, ln, rot)
        for dx in (-S * K, 0, S * K):
            for dy in (-S * K, 0, S * K):
                if -ln < cx + dx < S * K + ln and -ln < cy + dy < S * K + ln:
                    d.polygon([(x + dx, y + dy) for x, y in pts], fill=g + (255,))
    img.resize((S, S), Image.LANCZOS).convert("RGB").save(os.path.join(OUT_PROPS, "shrub.png"))


def gen_stop():
    S, K = 512, 2
    img = new(S * K, S * K)
    d = ImageDraw.Draw(img)
    c = S * K / 2.0
    for r, col in ((S * K * 0.49, "#ffffff"), (S * K * 0.44, "#c8102e")):
        d.polygon([(c + r * math.cos(math.pi / 8 + k * math.pi / 4), c + r * math.sin(math.pi / 8 + k * math.pi / 4))
                   for k in range(8)], fill=C(col) + (255,))
    draw_text(d, (c, c), "STOP", font("Heavy", S * K * 0.31), (255, 255, 255, 255), tracking=S * K * 0.012)
    img.resize((S, S), Image.LANCZOS).convert("RGB").save(os.path.join(OUT_PROPS, "stop.png"))


def main():
    argv = sys.argv[1:]
    os.makedirs(OUT_ADS, exist_ok=True)
    os.makedirs(OUT_PROPS, exist_ok=True)
    ids = [a for a in argv if not a.startswith("--")] or list(ADS.keys())
    for aid in ([] if "--foliage-only" in argv else ids):
        fn, mode = ADS[aid]
        sizes = {"both": [LAND, PORT], "land": [LAND], "port": [PORT]}[mode]
        for size in sizes:
            w, h = size[0] * SS, size[1] * SS
            img = fn(w, h).img.convert("RGB").resize(size, Image.LANCZOS)
            name = aid + ("_p" if (mode == "both" and size == PORT) else "")
            img.save(os.path.join(OUT_ADS, name + ".png"))
            print("AD %-22s %dx%d" % (name, size[0], size[1]))
    if "--no-foliage" not in argv:
        gen_frond()
        gen_leaves()
        gen_barks()
        gen_shrub()
        gen_stop()
        print("PROPS frond leaves bark_palm bark_tree shrub stop")


if __name__ == "__main__":
    main()
