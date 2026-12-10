"""Renders the app icon (variant C) into the iOS AppIcon set.

Design on a 160x160 grid: dark background, orange ring, two-tone
navigation arrow pointing up. Run: python3 tool/make_icon.py
"""
import json
import os
import re

from PIL import Image, ImageDraw

SET = 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
BIG = 4096  # supersampled canvas
S = BIG / 160


def render() -> Image.Image:
    img = Image.new('RGB', (BIG, BIG), '#212121')
    d = ImageDraw.Draw(img)
    r, w = 62 * S, 6 * S
    c = 80 * S
    d.ellipse([c - r - w / 2, c - r - w / 2, c + r + w / 2, c + r + w / 2], fill='#FF9100')
    d.ellipse([c - r + w / 2, c - r + w / 2, c + r - w / 2, c + r - w / 2], fill='#212121')
    pt = lambda x, y: (x * S, y * S)
    d.polygon([pt(80, 35), pt(115, 120), pt(80, 100), pt(45, 120)], fill='#FF9100')
    d.polygon([pt(80, 35), pt(80, 100), pt(45, 120)], fill='#E65100')
    return img


def main() -> None:
    master = render()
    names = {i['filename'] for i in json.load(open(os.path.join(SET, 'Contents.json')))['images']}
    for name in names:
        m = re.match(r'Icon-App-([\d.]+)x[\d.]+@(\d)x\.png', name)
        px = round(float(m.group(1)) * int(m.group(2)))
        master.resize((px, px), Image.LANCZOS).save(os.path.join(SET, name), optimize=True)
        print(name, px)


if __name__ == '__main__':
    main()
