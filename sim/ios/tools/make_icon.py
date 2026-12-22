#!/usr/bin/env python3
"""Draw the 1024x1024 SquachWatch app icon (no external assets)."""
from PIL import Image, ImageDraw
import os

SIZE = 1024
img = Image.new("RGB", (SIZE, SIZE), (10, 2, 24))
d = ImageDraw.Draw(img)

# Background gradient.
for y in range(SIZE):
    t = y / (SIZE - 1)
    r = int(11 + 28 * t)
    g = int(3 + 5 * t)
    b = int(28 + 30 * t)
    d.line([(0, y), (SIZE, y)], fill=(r, g, b))

# Retro grid on the lower part.
horizon = 720
for i in range(9):
    x = int(-SIZE + i * (SIZE * 1.25) / 8)
    d.line([(512 + (x - 512) * 0.12, horizon), (x, SIZE)], fill=(120, 20, 150), width=4)
for i in range(1, 7):
    y = horizon + int((SIZE - horizon) * (i / 6) ** 1.8)
    d.line([(0, y), (SIZE, y)], fill=(120, 20, 150), width=4)

# Small stars.
stars = [(150, 150), (250, 90), (800, 120), (880, 230), (110, 360),
         (910, 420), (300, 260), (720, 280), (190, 520), (850, 600)]
for x, y in stars:
    d.ellipse([x - 5, y - 5, x + 5, y + 5], fill=(255, 220, 255))

# Radio waves above the head.
for radius in (250, 320, 390):
    d.arc([512 - radius, 560 - radius, 512 + radius, 560 + radius],
          start=222, end=318, fill=(255, 70, 200), width=10)

# Fur tufts behind the head.
for (x, y, w, h) in [(330, 300, 160, 190), (430, 250, 150, 200), (540, 245, 150, 205),
                     (650, 300, 140, 190)]:
    d.polygon([(x, y + h), (x + w // 2, y), (x + w, y + h)], fill=(20, 10, 45))

# Ears.
for cx in (300, 724):
    d.ellipse([cx - 82, 420, cx + 82, 584], fill=(20, 10, 45), outline=(0, 240, 255), width=16)
    d.ellipse([cx - 38, 470, cx + 38, 540], fill=(255, 70, 200))

# Head.
d.ellipse([270, 300, 754, 820], fill=(22, 12, 50), outline=(0, 240, 255), width=22)

# Face patch.
d.ellipse([330, 450, 694, 760], fill=(40, 24, 78))

# Brow.
d.line([(372, 500), (470, 478)], fill=(0, 240, 255), width=18)
d.line([(554, 478), (652, 500)], fill=(0, 240, 255), width=18)

# Eyes.
for cx in (430, 594):
    d.ellipse([cx - 46, 512, cx + 46, 596], fill=(10, 4, 24), outline=(0, 240, 255), width=8)
    d.ellipse([cx - 20, 538, cx + 20, 578], fill=(255, 70, 200))
    d.ellipse([cx - 8, 544, cx + 6, 558], fill=(255, 255, 255))

# Nose.
d.ellipse([474, 610, 550, 664], fill=(12, 6, 28))
d.arc([486, 620, 538, 654], start=20, end=160, fill=(0, 240, 255), width=6)

# Smile.
d.arc([390, 620, 634, 742], start=20, end=160, fill=(0, 240, 255), width=16)
for x in (450, 512, 574):
    d.line([(x, 696), (x, 724)], fill=(0, 240, 255), width=8)

# Cheek dots.
for cx in (360, 664):
    d.ellipse([cx - 16, 642, cx + 16, 674], fill=(255, 70, 200))

out_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                       "App", "Assets.xcassets", "AppIcon.appiconset")
os.makedirs(out_dir, exist_ok=True)
out = os.path.join(out_dir, "AppIcon-1024.png")
img.save(out, "PNG")
print(out)
