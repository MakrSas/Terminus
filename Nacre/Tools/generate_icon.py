"""Generate the original Nacre icon. Requires Pillow."""
from PIL import Image, ImageDraw, ImageFilter
from pathlib import Path
import math

size = 1024
image = Image.new("RGB", (size, size))
pixels = image.load()
for y in range(size):
    for x in range(size):
        u, v = (x - 512) / 300, (y - 500) / 300
        r = math.hypot(u, v)
        halo = math.exp(-((r - 1.13) / 0.32) ** 2)
        light = math.exp(-((u + 0.32) ** 2 + (v + 0.38) ** 2) / 0.32)
        if r < 0.88:
            z = math.sqrt(max(0, 1 - (r / 0.88) ** 2))
            rim = (1 - z) ** 2
            shine = math.exp(-((u + 0.33) ** 2 / 0.055 + (v + 0.38) ** 2 / 0.027))
            rgb = (52 + 95*z + 85*light + 66*shine + 35*rim,
                   48 + 78*z + 105*light + 65*shine + 35*rim,
                   108 + 94*z + 52*light + 42*shine + 30*rim)
        else:
            rgb = (12 + 30*halo + 8*light, 15 + 22*halo + 7*light, 31 + 64*halo + 13*light)
        pixels[x, y] = tuple(min(255, max(0, int(c))) for c in rgb)
out = Path(__file__).resolve().parents[1] / "Tools"
out.mkdir(parents=True, exist_ok=True)
image.save(out / "Nacre.png")
