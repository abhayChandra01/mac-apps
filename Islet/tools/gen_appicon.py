#!/usr/bin/env python3
"""Draws Islet.icns: a dark rounded square with the notch and a sunrise glow under it."""
from PIL import Image, ImageDraw, ImageFilter
S = 1024; k = 2; n = S * k
def rr(box, r, fill, size=n):
    m = Image.new('L', (size, size), 0); ImageDraw.Draw(m).rounded_rectangle([v * k for v in box], r * k, fill=fill); return m
bg = Image.new('RGB', (n, n)); d = ImageDraw.Draw(bg)
for y in range(n):
    t = y / n; d.line([(0, y), (n, y)], fill=(int(34 + 14 * t), int(36 + 8 * t), int(58 + 42 * t)))
small = Image.new('RGB', (256, 256), (0, 0, 0)); g = ImageDraw.Draw(small)
g.ellipse((58, 40, 150, 120), fill=(90, 200, 250)); g.ellipse((108, 40, 200, 120), fill=(255, 140, 110)); g.ellipse((92, 62, 166, 132), fill=(183, 156, 255))
glow = small.filter(ImageFilter.GaussianBlur(20)).resize((n, n), Image.BICUBIC)
bg = Image.composite(glow, bg, glow.convert('L').point(lambda v: min(255, int(v * 1.5))))
notch = rr((292, 60, 732, 420), 92, 255); ImageDraw.Draw(notch).rectangle((292 * k, 60 * k, 732 * k, 300 * k), fill=255)
bg.paste((6, 6, 9), mask=notch)
dr = ImageDraw.Draw(bg)
for i, (h, c) in enumerate([(70, (90, 200, 250)), (150, (183, 156, 255)), (106, (255, 140, 110)), (180, (255, 255, 255))]):
    x = 412 + i * 60; dr.rounded_rectangle([x * k, (290 - h / 2) * k, (x + 28) * k, (290 + h / 2) * k], 14 * k, fill=c)
out = Image.new('RGBA', (n, n)); out.paste(bg, mask=rr((100, 100, 924, 924), 186, 255))
out.resize((S, S), Image.LANCZOS).save('Islet.icns', sizes=[(s, s) for s in (16, 32, 64, 128, 256, 512, 1024)])
out.resize((512, 512), Image.LANCZOS).save('/tmp/icon.png')
