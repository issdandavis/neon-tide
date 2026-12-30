"""Lettering textures for the airport and marina signs (white glyphs on transparent).

    python3 tools/gen_text_textures.py

Writes assets/textures/text/<id>.png.
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
FONT = os.path.join(ROOT, "assets", "fonts", "FiraSans-Heavy.ttf")
OUT = os.path.join(ROOT, "assets", "textures", "text")

TEXTS = [
    ("san_verano", "SAN VERANO INTERNATIONAL", 2048, 192),
    ("hangar_1", "HANGAR 1", 1024, 192),
    ("hangar_2", "HANGAR 2", 1024, 192),
    ("hangar_3", "HANGAR 3", 1024, 192),
    ("cargo", "CARGO", 1024, 192),
    ("aeropuerto", "AEROPUERTO", 1024, 192),
    ("marina", "MARINA AZUL", 1024, 192),
    ("pier", "VERANO PIER", 1024, 192),
    ("diner", "DINER", 512, 192),
    ("gasolina", "GASOLINA", 1024, 192),
    ("neon_tide", "NEON TIDE", 1024, 256),
    ("metro", "METRO", 1024, 192),
]


def spaced_width(draw, text, font, tracking):
    return sum(draw.textlength(ch, font=font) for ch in text) + tracking * (len(text) - 1)


def make(tid, text, width, height, tracking=10):
    size = height - 24
    font = ImageFont.truetype(FONT, size)
    img = Image.new("RGBA", (width, height), (255, 255, 255, 0))
    d = ImageDraw.Draw(img)
    while spaced_width(d, text, font, tracking) > width - 40 and size > 20:
        size -= 4
        font = ImageFont.truetype(FONT, size)
    tw = spaced_width(d, text, font, tracking)
    asc, desc = font.getmetrics()
    x = (width - tw) * 0.5
    y = (height - (asc + desc)) * 0.5
    for ch in text:
        d.text((x, y), ch, font=font, fill=(255, 255, 255, 255))
        x += d.textlength(ch, font=font) + tracking
    img.save(os.path.join(OUT, tid + ".png"))
    print("TEXT %-12s %dx%d  glyphs %.0f px" % (tid, width, height, size))


def main():
    os.makedirs(OUT, exist_ok=True)
    for t in TEXTS:
        make(*t)


if __name__ == "__main__":
    main()
