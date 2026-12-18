# SPDX-License-Identifier: GPL-2.0-or-later
# Zereth's app icon: renders the two SVGs here into the asset catalog's three 1024 px variants
# (Default, Dark, and Tinted, which is Dark in grey: iOS tints it by brightness), opaque and full bleed
# (iOS rounds the corners), docs/icon.png at 512 px with the corners rounded for the README, and the Store's icon
# on the desk (boutique.svg, Henge/Resources/icon-store.png).
#
#   python3 tools/icon/render.py            (needs rsvg-convert and Pillow)
import os, subprocess, sys, tempfile
from PIL import Image, ImageDraw

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(os.path.dirname(here))
out = os.path.join(root, "ios/Henge/Assets.xcassets/AppIcon.appiconset")

def render(svg):
    with tempfile.TemporaryDirectory() as t:
        png = os.path.join(t, "icon.png")
        subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", png, os.path.join(here, svg)], check=True)
        return Image.open(png).convert("RGB")

light, dark = render("zereth.svg"), render("zereth-dark.svg")
light.save(os.path.join(out, "Icon-Default.png"))
dark.save(os.path.join(out, "Icon-Dark.png"))
dark.convert("L").convert("RGB").save(os.path.join(out, "Icon-Tinted.png"))

small = light.resize((512, 512), Image.LANCZOS).convert("RGBA")
mask = Image.new("L", (2048, 2048), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, 2047, 2047), radius=455, fill=255)
small.putalpha(mask.resize((512, 512), Image.LANCZOS))
small.save(os.path.join(root, "docs/icon.png"))
# The Store's icon on the desk (Henge/Resources/icon-store.png, 512 px, transparent around its rounded square).
with tempfile.TemporaryDirectory() as t:
    png = os.path.join(t, "store.png")
    subprocess.run(["rsvg-convert", "-w", "512", "-h", "512", "-o", png, os.path.join(here, "boutique.svg")], check=True)
    Image.open(png).convert("RGBA").save(os.path.join(root, "ios/Henge/Resources/icon-store.png"))
print("icons written to", out)
