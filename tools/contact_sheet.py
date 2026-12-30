"""Builds a labelled contact sheet from screenshots so a set can be reviewed in one image."""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

BG = (24, 24, 28)
FG = (225, 225, 225)
BAD = (150, 32, 36)
GAP = 8
MARGIN = 8
USAGE = "usage: contact_sheet.py OUT.png IMAGE [IMAGE ...] [--cols N] [--width PX]"


def parse_args(argv):
    """Splits argv into the output path, the input paths and the layout options."""
    cols, width, items = 3, 1800, []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("--cols", "--width"):
            if i + 1 >= len(argv):
                sys.exit("%s needs a value" % arg)
            try:
                value = int(argv[i + 1])
            except ValueError:
                sys.exit("%s needs a number" % arg)
            if arg == "--cols":
                cols = max(1, value)
            else:
                width = max(200, value)
            i += 2
            continue
        items.append(arg)
        i += 1
    if len(items) < 2:
        sys.exit(USAGE)
    return items[0], items[1:], cols, width


def expand(paths):
    """Replaces every directory with the *.png files inside it, sorted by name."""
    out = []
    for path in paths:
        target = Path(path)
        if target.is_dir():
            out.extend(sorted(str(f) for f in target.glob("*.png")))
        else:
            out.append(str(target))
    return out


def load_font(size):
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def fit(image, width, height):
    """Scales the image to fit the box, keeping its aspect ratio."""
    scale = min(width / image.width, height / image.height)
    size = (max(1, round(image.width * scale)), max(1, round(image.height * scale)))
    return image.resize(size, Image.Resampling.LANCZOS)


def main(argv):
    out_path, inputs, cols, width = parse_args(argv)
    paths = expand(inputs)
    if not paths:
        sys.exit("no images found")

    font = load_font(15)
    label_h = 20
    cell_w = max(40, (width - 2 * MARGIN - GAP * (cols - 1)) // cols)
    img_h = round(cell_w * 9 / 16)
    for path in paths:
        try:
            with Image.open(path) as probe:
                img_h = max(img_h, round(cell_w * probe.height / probe.width))
        except Exception:
            pass
    cell_h = img_h + label_h
    rows = -(-len(paths) // cols)

    sheet = Image.new("RGB", (width, 2 * MARGIN + rows * cell_h + (rows - 1) * GAP), BG)
    for index, path in enumerate(paths):
        cell = Image.new("RGB", (cell_w, cell_h), BG)
        draw = ImageDraw.Draw(cell)
        try:
            with Image.open(path) as source:
                thumb = fit(source.convert("RGB"), cell_w, img_h)
            cell.paste(thumb, ((cell_w - thumb.width) // 2, (img_h - thumb.height) // 2))
        except Exception:
            draw.rectangle((0, 0, cell_w - 1, img_h - 1), fill=BAD)
        draw.text((cell_w / 2, img_h + label_h / 2), Path(path).stem, font=font, fill=FG, anchor="mm")
        x = MARGIN + (index % cols) * (cell_w + GAP)
        y = MARGIN + (index // cols) * (cell_h + GAP)
        sheet.paste(cell, (x, y))

    sheet.save(out_path)
    print("%s: %dx%d, %d images, %d cols" % (out_path, sheet.width, sheet.height, len(paths), cols))


if __name__ == "__main__":
    main(sys.argv[1:])
