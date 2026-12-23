#!/usr/bin/env python3
"""Build the Squatcher app icon, launch cover and header mark from cover-eye.jpg.

Source art: tools/cover-eye.jpg (509x360, the blue eye on black). The app icon
is a square crop around the iris; the launch cover keeps the full landscape
image; the header mark is a small square crop for the Watch tab title row.
Run from anywhere: python tools/make_icon.py
"""
from PIL import Image, ImageFilter
import os

HERE = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.normpath(os.path.join(HERE, "..", "App", "Assets.xcassets"))
SRC = os.path.join(HERE, "cover-eye.jpg")


def square_crop(im, cx, cy, side):
    """Crop a square centered at (cx, cy); out-of-bounds pixels are black."""
    half = side / 2.0
    left = int(round(cx - half))
    top = int(round(cy - half))
    right = left + int(round(side))
    bottom = top + int(round(side))
    return im.crop((left, top, right, bottom))


def write_png(im, *parts):
    path = os.path.join(ASSETS, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    im.save(path, "PNG")
    print(path, im.size, im.mode)


def main():
    src = Image.open(SRC).convert("RGB")
    w, h = src.size
    # The iris is the area that is not near-black: bbox (96, 24, 410, 338).
    gray = src.convert("L")
    box = gray.point(lambda v: 255 if v > 24 else 0).getbbox()
    if box is None:
        box = (0, 0, w, h)
    x0, y0, x1, y1 = box
    cx = (x0 + x1) / 2.0
    cy = (y0 + y1) / 2.0
    side = float(max(x1 - x0, y1 - y0))

    # App icon: 1024x1024, RGB, no alpha. A small black margin keeps the iris
    # clear of the rounded corners iOS puts on home-screen icons.
    icon_side = side * 1.10
    icon = square_crop(src, cx, cy, icon_side).resize((1024, 1024), Image.LANCZOS)
    icon = icon.filter(ImageFilter.UnsharpMask(radius=2.2, percent=55, threshold=2))
    write_png(icon, "AppIcon.appiconset", "AppIcon-1024.png")

    # Launch cover: the full landscape art, three scales so it sits at about
    # 339x240 points on every iPhone.
    for scale, size in ((1, (339, 240)), (2, (678, 480)), (3, (1017, 720))):
        cover = src.resize(size, Image.LANCZOS)
        write_png(cover, "LaunchCover.imageset", "launch-%dx.png" % scale)

    # Eye mark: a square crop for the Watch tab title row (40 pt).
    mark_side = side * 1.02
    for scale, pixels in ((1, 40), (2, 80), (3, 120)):
        mark = square_crop(src, cx, cy, mark_side).resize((pixels, pixels), Image.LANCZOS)
        write_png(mark, "EyeMark.imageset", "eye-%dx.png" % scale)


if __name__ == "__main__":
    main()
