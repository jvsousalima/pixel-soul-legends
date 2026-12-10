"""Zoom em grupos: python tests/a4_zoom.py <grupo> <escala> -> build/a4_zoom_<grupo>.png"""
import json, sys
from PIL import Image
data = json.load(open("build/a4_preview.json", encoding="utf-8"))
group, scale = sys.argv[1], int(sys.argv[2])
items = [e for e in data if e["Group"] == group]
hexrgb = lambda h: tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))
cw = max(e["Width"] for e in items) * scale + 8
ch = max(e["Height"] for e in items) * scale + 8
cols = max(1, 1400 // cw)
rows = (len(items) + cols - 1) // cols
canvas = Image.new("RGB", (cols * cw, rows * ch), (30, 34, 52))
for n, e in enumerate(items):
    w, h = e["Width"], e["Height"]
    img = Image.new("RGB", (w, h), (30, 34, 52))
    px = img.load()
    for i, c in enumerate(e["Cells"]):
        if c:
            px[i % w, i // w] = hexrgb(c)
    canvas.paste(img.resize((w * scale, h * scale), Image.NEAREST), ((n % cols) * cw + 4, (n // cols) * ch + 4))
canvas.save(f"build/a4_zoom_{group}.png")
