"""Sign atlas: 8x6 grid of white glowing labels on transparent, plus cell JSON.

Run:  python3 tools/gen_sign_atlas.py
"""
import json
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
PNG = ROOT / "assets" / "textures" / "signs.png"
JSON = PNG.with_suffix(".json")

SIZE, COLS, ROWS = 2048, 8, 6
CW, CH = 256, 341
MARGIN = 12         # no glyph or glow pixel may enter this border of a cell
INSET = 20          # ink box stays this far from the cell edge, leaving glow room
AVAIL_W, AVAIL_H = CW - 2 * INSET, CH - 2 * INSET
GLOW_SIGMA, GLOW_ALPHA = 4.0, 0.5
WIDE_MAX_H = 118    # wide labels target this cap height, then shrink to fit width
TALL_GAP = 0.04     # gap between stacked letters, as a fraction of the font size
ALPHA_FLOOR = 3     # drops the blurred tail so the glow stops cleanly at the margin

WIDE = ["HOTEL", "BAR", "LIQUOR", "PAWN", "TACOS", "24/7", "MOTEL", "CLUB", "DINER",
        "CAFE", "PIZZA", "TATTOO", "GYM", "LAUNDRY", "PHARMACY", "BANK", "CINEMA",
        "ARCADE", "SURF SHOP", "CUBANO", "FLAMINGO", "PALM", "OCEAN", "CORAL",
        "TROPIC", "NEON TIDE", "EL DORADO", "LA PALMA", "MERCADO", "BODEGA",
        "TIRES", "GROCERY", "SALON", "VAPES", "NAILS", "BAKERY"]
TALL = ["HOTEL", "BAR", "MOTEL", "CLUB", "DINER", "CAFE", "PIZZA", "OPEN", "TATTOO",
        "ARCADE", "LIQUOR", "PAWN"]

WEIGHT = {"thin": 100, "extralight": 200, "ultralight": 200, "light": 300, "book": 400,
          "regular": 400, "medium": 500, "semibold": 600, "demibold": 600, "bold": 700,
          "extrabold": 800, "ultrabold": 800, "heavy": 900, "black": 900}
SKIP = ("mono", "serif", "emoji", "symbol", "music", "math", "cjk", "arabic", "hebrew",
        "adlam", "nerd", "fangsong", "icon", "awesome", "powerline", "oblique",
        "italic", "script", "display")
CHARS = sorted(set("".join(WIDE + TALL)) - {" "})


def fc_fonts():
    """(path, family, style) for every font fontconfig knows about."""
    out = subprocess.run(["fc-list", ":", "file", "family", "style", "--format",
                          "%{file}\t%{family[0]}\t%{style[0]}\n"],
                         capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.split("\t")
        if len(parts) == 3:
            yield parts[0].strip(), parts[1].split(",")[0].strip(), parts[2].strip()


def pick_font():
    """Boldest upright sans-serif on the system, preferring Noto Sans."""
    cands = []
    for path, family, style in fc_fonts():
        fam, st = family.lower(), style.lower()
        if not path.lower().endswith((".ttf", ".otf")):
            continue
        if any(s in fam for s in SKIP) or any(s in st for s in SKIP):
            continue
        pref = 0 if fam.startswith("noto sans") else 1
        cands.append((-WEIGHT.get(st.replace(" ", ""), 400), pref, len(fam), path))
    for *_, path in sorted(cands):
        try:
            font = ImageFont.truetype(path, 48)
        except OSError:
            continue
        if all(font.getbbox(c)[2] > font.getbbox(c)[0] for c in CHARS):
            return path
    raise SystemExit("no usable bold sans-serif found via fc-list")


def best_size(path, fits, lo=6, hi=400):
    best = lo
    while lo <= hi:
        mid = (lo + hi) // 2
        if fits(ImageFont.truetype(path, mid)):
            best, lo = mid, mid + 1
        else:
            hi = mid - 1
    return best


def ink_of(font, text):
    x0, y0, x1, y1 = font.getbbox(text)
    img = Image.new("L", (x1 - x0, y1 - y0), 0)
    ImageDraw.Draw(img).text((-x0, -y0), text, font=font, fill=255)
    return img


def wide_ink(path, text):
    """Single line, cap height up to WIDE_MAX_H, width-bound for long names."""

    def fits(font):
        x0, y0, x1, y1 = font.getbbox(text)
        return x1 - x0 <= AVAIL_W and y1 - y0 <= min(AVAIL_H, WIDE_MAX_H)

    return ink_of(ImageFont.truetype(path, best_size(path, fits)), text)


def tall_ink(path, text):
    """One letter per line, stacked tight to fill the cell height."""

    def stack(font):
        bb = [font.getbbox(c) for c in text]
        hs = [b[3] - b[1] for b in bb]
        return hs, max(b[2] - b[0] for b in bb), \
            sum(hs) + round(font.size * TALL_GAP) * (len(text) - 1)

    def fits(font):
        _, widest, total = stack(font)
        return widest <= AVAIL_W and total <= AVAIL_H

    font = ImageFont.truetype(path, best_size(path, fits))
    heights, wmax, total = stack(font)
    gap = round(font.size * TALL_GAP)
    out = Image.new("L", (wmax, total), 0)
    y = 0
    for char, h in zip(text, heights):
        letter = ink_of(font, char)
        out.paste(letter, ((wmax - letter.width) // 2, y), letter)
        y += h + gap
    return out


def cell_image(ink):
    """Centre the ink in a cell, add the clipped glow, return straight RGBA."""
    canvas = Image.new("L", (CW, CH), 0)
    canvas.paste(ink, ((CW - ink.width) // 2, (CH - ink.height) // 2))
    a = np.asarray(canvas, dtype=np.float32) / 255.0
    glow = np.asarray(canvas.filter(ImageFilter.GaussianBlur(GLOW_SIGMA)),
                      dtype=np.float32) / 255.0 * GLOW_ALPHA
    alpha = glow + a * (1.0 - glow)
    keep = np.zeros_like(alpha)
    keep[MARGIN:CH - MARGIN, MARGIN:CW - MARGIN] = 1.0
    a8 = np.rint(alpha * keep * 255.0).astype(np.uint8)
    a8[a8 < ALPHA_FLOOR] = 0
    rgb = np.full(a8.shape + (3,), 255, np.uint8)
    rgb[a8 == 0] = 0
    return np.concatenate([rgb, a8[..., None]], axis=2)


def build():
    font_path = pick_font()
    atlas = np.zeros((SIZE, SIZE, 4), dtype=np.uint8)
    signs = []
    for i, name in enumerate(WIDE + TALL):
        kind = "wide" if i < len(WIDE) else "tall"
        ink = wide_ink(font_path, name) if kind == "wide" else tall_ink(font_path, name)
        x, y = (i % COLS) * CW, (i // COLS) * CH
        atlas[y:y + CH, x:x + CW] = cell_image(ink)
        signs.append({"name": name, "kind": kind, "x": x, "y": y, "w": CW, "h": CH})
    return font_path, atlas, signs


def verify():
    """Read both files back and check the atlas contract."""
    img = Image.open(PNG)
    assert img.size == (SIZE, SIZE) and img.mode == "RGBA", (img.size, img.mode)
    px = np.asarray(img, dtype=np.uint8)
    doc = json.loads(JSON.read_text())
    assert doc["size"] == [SIZE, SIZE] and len(doc["signs"]) == COLS * ROWS, doc["size"]
    signs = doc["signs"]
    covered = np.zeros((SIZE, SIZE), dtype=np.int32)
    for s in signs:
        x, y, w, h = s["x"], s["y"], s["w"], s["h"]
        assert min(x, y) >= 0 and x + w <= SIZE and y + h <= SIZE, s
        assert (w, h) == (CW, CH), s
        covered[y:y + h, x:x + w] += 1
        a = px[y:y + h, x:x + w, 3]
        assert a.max() == 255, f"no solid glyph pixels in {s['name']}"
        ring = max(a[:4].max(), a[-4:].max(), a[:, :4].max(), a[:, -4:].max())
        assert ring == 0, f"{s['name']} bleeds into the 4 px ring"
        rows, cols = np.nonzero(a == 255)
        assert min(rows.min(), cols.min(), h - 1 - rows.max(),
                   w - 1 - cols.max()) >= MARGIN, s
    assert covered.max() == 1, "cells overlap"
    assert (px[..., :3][px[..., 3] > 0] == 255).all(), "glyphs are not pure white"
    for kind, names in (("wide", WIDE), ("tall", TALL)):
        assert sorted(s["name"] for s in signs if s["kind"] == kind) == sorted(names), kind
    return signs


def main():
    font_path, atlas, signs = build()
    Image.fromarray(atlas, "RGBA").save(PNG)
    JSON.write_text(json.dumps({"size": [SIZE, SIZE], "signs": signs}, indent=2) + "\n")
    signs = verify()
    print("font:", font_path)
    print(f"signs: {len(signs)} ({len(WIDE)} wide, {len(TALL)} tall) on {SIZE}x{SIZE}")
    for s in signs[:3]:
        print(" ", s)
    print("wrote", PNG.relative_to(ROOT), "and", JSON.relative_to(ROOT))


if __name__ == "__main__":
    main()
