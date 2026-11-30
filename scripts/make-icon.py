#!/usr/bin/env python3
"""Optional development utility; the generated icon is checked in, no runtime dependency."""
from pathlib import Path
from PIL import Image, ImageDraw
root = Path(__file__).resolve().parent.parent
iconset = root / '.build' / 'AppIcon.iconset'
iconset.mkdir(parents=True, exist_ok=True)
image = Image.new('RGBA', (1024, 1024))
draw = ImageDraw.Draw(image)
draw.rounded_rectangle((40, 40, 984, 984), radius=220, fill='#101f21')
draw.rounded_rectangle((48, 48, 976, 976), radius=214, outline='#294442', width=5)
heights = [140, 250, 380, 530, 350, 210, 400, 260, 140]
for index, height in enumerate(heights):
    x = 218 + index * 69
    draw.rounded_rectangle((x, 512-height//2, x+38, 512+height//2), radius=19, fill='#76e4bd')
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        image.resize((size*scale, size*scale), Image.Resampling.LANCZOS).save(iconset / f'icon_{size}x{size}{"@2x" if scale == 2 else ""}.png')
image.save(root/'Resources'/'AppIcon.icns', format='ICNS')
