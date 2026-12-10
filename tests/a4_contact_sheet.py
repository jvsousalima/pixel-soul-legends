"""Gera build/a4_contact_sheet.png a partir de build/a4_preview.json (nearest, escala inteira)."""
import json
import sys
from PIL import Image, ImageDraw

data = json.load(open("build/a4_preview.json", encoding="utf-8"))
SCALE = int(sys.argv[1]) if len(sys.argv) > 1 else 8
groups = []
for e in data:
    if not groups or groups[-1][0] != e["Group"]:
        groups.append((e["Group"], []))
    groups[-1][1].append(e)

def hexrgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))

def render(e, bg):
    w, h = e["Width"], e["Height"]
    img = Image.new("RGBA", (w, h), bg + (255,))
    px = img.load()
    for i, c in enumerate(e["Cells"]):
        if c:
            px[i % w, i // w] = hexrgb(c) + (255,)
    return img.resize((w * SCALE, h * SCALE), Image.NEAREST)

def sheet(bg, path):
    pad = 6
    rows = []
    for name, items in groups:
        cellw = max(i["Width"] for i in items) * SCALE + pad
        cellh = max(i["Height"] for i in items) * SCALE + pad
        cols = max(1, min(len(items), 1500 // cellw))
        nrows = (len(items) + cols - 1) // cols
        rows.append((name, items, cellw, cellh, cols, nrows))
    width = max(r[2] * r[4] for r in rows) + pad
    height = sum(r[3] * r[5] + 14 for r in rows) + pad
    canvas = Image.new("RGB", (width, height), bg)
    d = ImageDraw.Draw(canvas)
    y = pad
    for name, items, cellw, cellh, cols, nrows in rows:
        d.text((pad, y), name, fill=(200, 200, 200) if sum(bg) < 300 else (30, 30, 30))
        y += 14
        for idx, e in enumerate(items):
            x = pad + (idx % cols) * cellw
            yy = y + (idx // cols) * cellh
            canvas.paste(render(e, bg), (x, yy))
        y += cellh * nrows
    canvas.save(path)
    print(path, canvas.size)

sheet((30, 34, 52), "build/a4_contact_sheet_dark.png")
sheet((226, 214, 190), "build/a4_contact_sheet_light.png")
for e in data:
    if e["Group"] in ("hero", "awakened", "boss", "enemy") and e["Rects"] > (80 if e["Group"] == "boss" else 45):
        print("ORCAMENTO ESTOURADO:", e["Group"], e["Name"], e["Rects"])
