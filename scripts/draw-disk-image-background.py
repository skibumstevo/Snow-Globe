#!/usr/bin/env python3
"""Draw the background picture of the disk image's window.

The picture is dusk in a snow globe: a blue-gray sky that lightens toward the
bottom, fine snow settling there, an arrow from the app's place to the
Applications link's, and two lines of instructions. The Finder draws the two
icons and their names on top of it, at the places scripts/make-disk-image-window.py
gives them; the numbers below must agree with that script's.

    python3 scripts/draw-disk-image-background.py

It writes scripts/disk-image/background.tiff, which holds the picture at
720 x 440 and at 1440 x 880 pixels, so that the Finder shows it sharp on any
display. Requires Python 3 with Pillow, and macOS for its system font and
tiffutil. All places and sizes are in points from the top left of the
window's content (the part under the title bar).
"""

import math
import random
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

WIN_W, WIN_H = 720, 440          # the window's content
ICON = 160                       # the Finder's icon size
LABEL_GAP = 4                    # from an icon's bottom to the top of its name, about as the Finder does
APP_C = (190, 185)               # the app's icon, center
LINE1 = ("Drag Snow Globe onto Applications", 350, 20, 590)    # text, y of its center, size, weight
LINE2 = ("Then open it from Applications.", 380, 14, 400)
ARROW = dict(x0=305, x1=415, y=185, stroke=6.5, head_len=24, head_angle=42)
SCALE = 2                        # the large picture is drawn at 2x and the small one shrunk from it
SS = 4                           # shapes and text are drawn this much larger again, then shrunk, for smooth edges

DUSK_TOP, DUSK_MID, DUSK_BOTTOM = (72, 84, 107), (103, 115, 138), (110, 123, 147)
WHITE = (255, 255, 255)
SHADOW = (8, 14, 28)             # under the arrow and the words, so they stand off the sky

SF = "/System/Library/Fonts/SFNS.ttf"
OUT = Path(__file__).resolve().parent / "disk-image" / "background.tiff"


def px(v):
    return int(round(v * SCALE))


def font(size_px, weight=400):
    """The system font at a weight; Helvetica Neue if it cannot be varied."""
    f = ImageFont.truetype(SF, size_px)
    try:
        vals = []
        for a in f.get_variation_axes():
            n = a["name"]
            if n == b"Weight":
                vals.append(weight)
            elif n == b"Optical Size":
                vals.append(max(a["minimum"], min(a["maximum"], size_px / SCALE)))
            else:
                vals.append(a["default"])
        f.set_variation_by_axes(vals)
    except Exception:
        f = ImageFont.truetype("/System/Library/Fonts/HelveticaNeue.ttc", size_px)
    return f


def shrink(mask, size):
    return mask.resize(size, Image.Resampling.BOX)


def text_mask(size, text, center, pt, weight):
    """A mask of text centered on center (pixels)."""
    W, H = size
    big = Image.new("L", (W * SS, H * SS), 0)
    f = font(int(round(pt * SCALE * SS)), weight)
    ImageDraw.Draw(big).text((center[0] * SS, center[1] * SS), text, font=f, fill=255, anchor="mm")
    return shrink(big, size)


def paint(img, mask, color):
    """Lay a solid color through mask onto the RGBA img."""
    a = color[3] if len(color) == 4 else 255
    if a != 255:
        mask = mask.point(lambda v: v * a // 255)
    layer = Image.new("RGBA", img.size, color[:3] + (0,))
    layer.putalpha(mask)
    img.alpha_composite(layer)


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def vgradient(size, stops):
    """stops: (t, rgb) pairs, t from 0 at the top to 1 at the bottom."""
    W, H = size
    col = Image.new("RGB", (1, H))
    for y in range(H):
        t = y / (H - 1)
        for (t0, c0), (t1, c1) in zip(stops, stops[1:]):
            if t0 <= t <= t1:
                col.putpixel((0, y), lerp(c0, c1, (t - t0) / (t1 - t0) if t1 > t0 else 0))
                break
    return col.resize((W, H), Image.Resampling.NEAREST)


def dither(img, amount=2, seed=23):
    """A little noise, so that the slow gradient does not show bands: each
    pixel lightened or darkened alike in all three channels by a Gaussian
    amount with a spread of `amount` levels. Drawn from a generator of its own
    with a fixed seed, so that the picture is the same on every Mac."""
    rnd = random.Random(seed)
    W, H = img.size
    # Gaussian with a spread of 40 about 128, kept to a byte, then scaled down
    # to a spread of `amount`.
    field = bytes(min(255, max(0, int(round(128 + rnd.gauss(0, 40))))) for _ in range(W * H))
    noise = Image.frombytes("L", (W, H), field).point(lambda v: 128 + (v - 128) * amount // 40)
    n3 = Image.merge("RGB", (noise, noise, noise))
    return ImageChops.add(img.convert("RGB"), n3, 1.0, -128)


def snow_layer(size, quiet_bands, seed=7, count=200, soft=20, strength=0.85):
    """Fine snow, sparse above, denser and softer toward the bottom, as if
    settling; few flakes in quiet_bands, so that none dots a letter."""
    W, H = size
    rnd = random.Random(seed)
    big = Image.new("L", (W * 2, H * 2), 0)
    d = ImageDraw.Draw(big)

    def quiet(y):
        for y0, y1 in quiet_bands:
            if y0 - 6 <= y <= y1 + 6:
                return 0.15
        return 1.0

    flakes = []
    for _ in range(count):
        y = WIN_H * (rnd.random() ** 0.62)
        flakes.append((rnd.random() * WIN_W, y, 0.45 + rnd.random() ** 2.2 * 1.15, 0.35 + rnd.random() * 0.6))
    for _ in range(int(count * 0.55)):          # the drift settled along the bottom
        y = WIN_H - 70 * (rnd.random() ** 1.6)
        flakes.append((rnd.random() * WIN_W, y, 0.4 + rnd.random() * 0.6, 0.25 + rnd.random() * 0.45))
    for x, y, r, a in flakes:
        if rnd.random() > quiet(y):
            continue
        k = SCALE * 2
        v = int(255 * a * strength)
        d.ellipse([(x - r) * k, (y - r) * k, (x + r) * k, (y + r) * k], fill=v)
    sharp = big.resize((W, H), Image.Resampling.BOX)

    blur = Image.new("L", (W, H), 0)
    d2 = ImageDraw.Draw(blur)
    for _ in range(soft):                        # a few flakes out of focus, near the glass
        x, y = rnd.random() * WIN_W, WIN_H * (rnd.random() ** 0.5)
        if quiet(y) < 1:
            continue
        r = 1.8 + rnd.random() * 2.4
        d2.ellipse([(x - r) * SCALE, (y - r) * SCALE, (x + r) * SCALE, (y + r) * SCALE],
                   fill=int(255 * (0.18 + rnd.random() * 0.2) * strength))
    blur = blur.filter(ImageFilter.GaussianBlur(1.4 * SCALE))
    layer = Image.new("RGBA", (W, H), WHITE + (0,))
    layer.putalpha(ImageChops.lighter(sharp, blur))
    return layer


def settle_glow(size, alpha_max=26, height_pt=90):
    """A faint lightening along the bottom, where the snow lies."""
    W, H = size
    g = Image.new("L", (1, H), 0)
    h = px(height_pt)
    for y in range(H - h, H):
        t = (y - (H - h)) / h
        g.putpixel((0, y), int(alpha_max * t * t))
    layer = Image.new("RGBA", (W, H), WHITE + (0,))
    layer.putalpha(g.resize((W, H)))
    return layer


def arrow_mask(size):
    W, H = size
    a = ARROW
    k = SCALE * SS
    big = Image.new("L", (W * SS, H * SS), 0)
    d = ImageDraw.Draw(big)
    w = a["stroke"] * k
    tip = (a["x1"] * k, a["y"] * k)
    ang = math.radians(a["head_angle"])
    back = tip[0] - a["head_len"] * k * math.cos(ang)
    rise = a["head_len"] * k * math.sin(ang)

    def seg(p, q):
        d.line([p, q], fill=255, width=int(w))
        for c in (p, q):
            d.ellipse([c[0] - w / 2, c[1] - w / 2, c[0] + w / 2, c[1] + w / 2], fill=255)
    # The shaft stops a little short of the tip, so that the point stays crisp.
    seg((a["x0"] * k, a["y"] * k), (tip[0] - w * 0.25, tip[1]))
    seg(tip, (back, tip[1] - rise))
    seg(tip, (back, tip[1] + rise))
    return shrink(big, size)


def with_shadow(img, mask, alpha, shadow_alpha):
    """White through mask, over a soft dark shadow one point lower."""
    s = ImageChops.offset(mask.filter(ImageFilter.GaussianBlur(px(3))), 0, px(1))
    paint(img, s, SHADOW + (shadow_alpha,))
    paint(img, mask, WHITE + (alpha,))


def draw():
    """The picture at 2x, as RGB."""
    size = (px(WIN_W), px(WIN_H))
    label_y = APP_C[1] + ICON / 2 + LABEL_GAP
    quiet = [(label_y, label_y + 20),                                  # the icons' names
             (LINE1[1] - 13, LINE1[1] + 13), (LINE2[1] - 10, LINE2[1] + 10)]
    bg = vgradient(size, [(0, DUSK_TOP), (0.62, DUSK_MID), (1, DUSK_BOTTOM)])
    bg = dither(bg).convert("RGBA")
    bg.alpha_composite(settle_glow(size))
    bg.alpha_composite(snow_layer(size, quiet))
    with_shadow(bg, arrow_mask(size), 240, 90)
    for text, y, pt, weight, alpha in (LINE1 + (242,), LINE2 + (236,)):
        with_shadow(bg, text_mask(size, text, (px(WIN_W / 2), px(y)), pt, weight), alpha, 110)
    return bg.convert("RGB")


def main():
    large = draw()
    small = large.resize((WIN_W, WIN_H), Image.Resampling.LANCZOS)
    OUT.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        one, two = Path(work) / "background.png", Path(work) / "background@2x.png"
        # The resolutions tell the Finder that both are the same 720 x 440 points.
        small.save(one, dpi=(72, 72))
        large.save(two, dpi=(144, 144))
        subprocess.run(["tiffutil", "-cathidpicheck", str(one), str(two), "-out", str(OUT)],
                       check=True, stdout=subprocess.DEVNULL)
    print(f"Wrote {OUT}")


if __name__ == "__main__":
    main()
