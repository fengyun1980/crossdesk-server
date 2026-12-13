#!/usr/bin/env python3
"""Build the PNG icons required by an fnOS app package."""
import os
import sys

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOGO = os.path.join(ROOT, "..", "..", "src", "admin", "web", "crossdesk-logo.png")
BRAND = (75, 63, 227, 255)


def rounded_background(size: int, radius: int) -> Image.Image:
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=BRAND)
    return canvas


def render(size: int) -> Image.Image:
    canvas = rounded_background(size, int(size * 0.22))
    logo = Image.open(LOGO).convert("RGBA")
    inner = int(size * 0.66)
    logo = logo.resize((inner, inner), Image.LANCZOS)
    offset = (size - inner) // 2
    canvas.alpha_composite(logo, (offset, offset))
    return canvas


def main() -> None:
    out_dir = os.path.join(ROOT, "app", "ui", "images")
    os.makedirs(out_dir, exist_ok=True)
    for size, name in ((256, "ICON_256.PNG"), (64, "ICON.PNG")):
        icon = render(size)
        icon.save(os.path.join(ROOT, name))
        icon.save(os.path.join(out_dir, "icon_%d.png" % size))
    print("icons written to %s" % ROOT)


if __name__ == "__main__":
    main()
