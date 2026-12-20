#!/usr/bin/env python3
"""Build the demo app's icon from a real Snow Globe render.

The GPU tests save PNG previews of the actual globe. This script takes one of
them, places the globe on a dark rounded-square tile with Apple's macOS icon
proportions (an 824 px tile centered in a 1024 px canvas, transparent margin,
soft shadow), and writes every size the asset catalog needs.

The committed icon comes from scripts/icon-source/flow-dark.png, the
"flow-dark.png" preview of tag 1.1.0's GPU regression test (dark appearance,
64% activity). Re-create the icon from it with:

    python3 scripts/make-icon.py

or from a fresh render of your choice:

    SNOW_GLOBE_VALIDATION_OUTPUT=/tmp/snowglobe-renders swift test -c release
    python3 scripts/make-icon.py /tmp/snowglobe-renders/flow-dark.png

(On a Mac where the regression test stops at an early check, it writes no
previews; the committed source frame avoids depending on that.)

Requires Python 3 with Pillow. Output goes to
Examples/SnowGlobeDemo/Assets.xcassets/AppIcon.appiconset unless --out is given.
"""

import argparse
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter

CANVAS = 1024
TILE = 824                      # Apple's macOS icon grid: 824 px tile in 1024
TILE_ORIGIN = (CANVAS - TILE) // 2
CORNER = 185                    # about 22.5% of the tile, close to Apple's shape
GLOBE_DIAMETER = 700            # globe size inside the tile
GLASS_LIFT = 0.7                # gamma below 1 brightens the faint glass
SUPERSAMPLE = 4                 # draw shapes large, then shrink, for smooth edges

SIZES = [16, 32, 128, 256, 512]  # each at 1x and 2x


def rounded_mask(size, box, radius):
    """Antialiased rounded rectangle mask."""
    big = Image.new("L", (size * SUPERSAMPLE, size * SUPERSAMPLE), 0)
    scaled = [v * SUPERSAMPLE for v in box]
    ImageDraw.Draw(big).rounded_rectangle(scaled, radius * SUPERSAMPLE, fill=255)
    return big.resize((size, size), Image.LANCZOS)


def find_globe(render):
    """Locate the globe: the bounding box of everything brighter than the background."""
    gray = render.convert("L")
    background = gray.histogram()
    # Darkest level that covers 5% of the picture: the empty background.
    total, level = 0, 0
    for level, count in enumerate(background):
        total += count
        if total >= gray.width * gray.height * 0.05:
            break
    lit = gray.point(lambda v: 255 if v > level + 10 else 0)
    box = lit.getbbox()
    if box is None:
        raise SystemExit("No globe found in the render (the picture is blank).")
    left, top, right, bottom = box
    center = ((left + right) / 2, (top + bottom) / 2)
    radius = max(right - left, bottom - top) / 2
    return center, radius


def tile_background():
    """Deep navy tile, lighter at the top, with a faint glow behind the globe."""
    top, bottom = (24, 33, 56), (5, 7, 14)
    tile = Image.new("RGB", (CANVAS, CANVAS))
    pixels = tile.load()
    for y in range(CANVAS):
        t = y / (CANVAS - 1)
        color = tuple(round(a + (b - a) * t) for a, b in zip(top, bottom))
        for x in range(CANVAS):
            pixels[x, y] = color
    glow = Image.new("L", (CANVAS, CANVAS), 0)
    r = GLOBE_DIAMETER * 0.62
    c = CANVAS / 2
    ImageDraw.Draw(glow).ellipse([c - r, c - r, c + r, c + r], fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    tint = Image.new("RGB", (CANVAS, CANVAS), (60, 90, 140))
    return Image.composite(tint, tile, glow)


def screen(base, layer):
    """Screen blend: bright parts of the render light the tile, black adds nothing."""
    return ImageChops.screen(base, layer)


def build_master(render_path):
    render = Image.open(render_path).convert("RGB")
    (cx, cy), radius = find_globe(render)
    # Make the render's own background pure black so the screen blend below
    # leaves the tile untouched outside the globe (no visible square).
    corner = render.crop((0, 0, 24, 24)).resize((1, 1), Image.BOX).getpixel((0, 0))
    render = ImageChops.subtract(render, Image.new("RGB", render.size, corner))
    render = Image.merge("RGB", [band.point(lambda v, c=c: min(255, round(v * 255 / (255 - c))))
                                 for band, c in zip(render.split(), corner)])
    # Crop a square a little larger than the globe so its glow is kept.
    half = radius * 1.12
    crop = render.crop((round(cx - half), round(cy - half), round(cx + half), round(cy + half)))
    size = round(GLOBE_DIAMETER * half / radius)
    crop = crop.resize((size, size), Image.LANCZOS)
    crop = ImageEnhance.Color(crop).enhance(1.4)
    # Lift the dim tones so the render's faint glass edge and highlight show up
    # against the tile; bright particles are barely changed.
    crop = crop.point(lambda v: round(255 * (v / 255) ** GLASS_LIFT))
    layer = Image.new("RGB", (CANVAS, CANVAS), (0, 0, 0))
    layer.paste(crop, ((CANVAS - size) // 2, (CANVAS - size) // 2))

    face = screen(tile_background(), layer)
    tile_box = (TILE_ORIGIN, TILE_ORIGIN, TILE_ORIGIN + TILE, TILE_ORIGIN + TILE)
    mask = rounded_mask(CANVAS, tile_box, CORNER)

    # A hairline of light around the tile edge keeps it distinct on dark docks.
    inner = rounded_mask(CANVAS, [v + (3 if i < 2 else -3) for i, v in enumerate(tile_box)], CORNER - 3)
    rim = ImageChops.subtract(mask, inner)
    face = Image.composite(Image.new("RGB", (CANVAS, CANVAS), (120, 140, 175)),
                           face, rim.point(lambda v: v * 45 // 255))

    icon = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    # Soft shadow below the tile, as in Apple's icon template.
    shadow = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    shadow_mask = mask.transform(mask.size, Image.AFFINE, (1, 0, 0, 0, 1, -12))
    shadow.putalpha(shadow_mask.point(lambda v: v * 90 // 255).filter(ImageFilter.GaussianBlur(14)))
    icon = Image.alpha_composite(icon, shadow)
    face_rgba = face.convert("RGBA")
    face_rgba.putalpha(mask)
    return Image.alpha_composite(icon, face_rgba)


def write_iconset(master, out):
    out.mkdir(parents=True, exist_ok=True)
    images = []
    for points in SIZES:
        for scale in (1, 2):
            pixels = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            small = master.resize((pixels, pixels), Image.LANCZOS)
            if pixels <= 64:
                # Tiny sizes lose contrast when shrunk; sharpen slightly.
                small = small.filter(ImageFilter.UnsharpMask(radius=1, percent=60, threshold=0))
            small.save(out / name)
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x",
                           "size": f"{points}x{points}"})
    contents = {"images": images, "info": {"author": "xcode", "version": 1}}
    (out / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


def main():
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("render", type=Path, nargs="?", default=root / "scripts/icon-source/flow-dark.png",
                        help="PNG written by the GPU tests (default: scripts/icon-source/flow-dark.png)")
    parser.add_argument("--out", type=Path,
                        default=root / "Examples/SnowGlobeDemo/Assets.xcassets/AppIcon.appiconset")
    args = parser.parse_args()
    master = build_master(args.render)
    write_iconset(master, args.out)
    catalog = args.out.parent / "Contents.json"
    if not catalog.exists():
        catalog.write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    print(f"Wrote {args.out}")


if __name__ == "__main__":
    main()
