# SPDX-License-Identifier: GPL-2.0-or-later
"""Henge X desk icons, original, in the macOS 26/27 manner: a continuous-corner tile, a glyph with depth and a soft
shadow, a glass rim lit at the top and the bottom. Usage: python3 gen.py outdir [size]"""
import math
import sys

import cairocffi as cairo
from PIL import Image, ImageFilter

S = int(sys.argv[2]) if len(sys.argv) > 2 else 512
U = S / 100.0


def surface():
    return cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)


def pil(surf):
    surf.flush()
    return Image.frombuffer("RGBA", (S, S), bytes(surf.get_data()), "raw", "BGRa", 0, 1).copy()


def hexc(h, a=1.0):
    h = h.lstrip("#")
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, a)


def vgrad(y0, y1, stops):
    g = cairo.LinearGradient(0, y0 * U, 0, y1 * U)
    for o, c in stops:
        g.add_color_stop_rgba(o, *c)
    return g


def squircle(c, x, y, w, h, n=5.0):
    """Apple-like continuous corners: a superellipse."""
    cx, cy, a, b = x + w / 2, y + h / 2, w / 2, h / 2
    pts = []
    for i in range(720):
        t = 2 * math.pi * i / 720
        ct, st = math.cos(t), math.sin(t)
        px = cx + a * math.copysign(abs(ct) ** (2 / n), ct)
        py = cy + b * math.copysign(abs(st) ** (2 / n), st)
        pts.append((px * U, py * U))
    c.move_to(*pts[0])
    for p in pts[1:]:
        c.line_to(*p)
    c.close_path()


def rrect(c, x, y, w, h, r):
    x, y, w, h, r = x * U, y * U, w * U, h * U, r * U
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    c.close_path()


def shadow(layer, blur, dy, alpha):
    a = layer.getchannel("A").filter(ImageFilter.GaussianBlur(blur * U))
    a = a.point(lambda v: int(v * alpha))
    sh = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sh.putalpha(a)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(sh, (0, int(round(dy * U))), sh)
    return out


def tile(top, bottom):
    s = surface()
    c = cairo.Context(s)
    squircle(c, 1, 1, 98, 98)
    c.set_source(vgrad(1, 99, [(0, hexc(top)), (1, hexc(bottom))]))
    c.fill()
    return pil(s)


def glass(img, rim=0.75, gloss=0.22):
    """The glass over a tile: a sheen on the upper half and a rim lit at the top and, less, at the bottom."""
    s = surface()
    c = cairo.Context(s)
    squircle(c, 1, 1, 98, 98)
    c.clip()
    c.set_source(vgrad(1, 52, [(0, (1, 1, 1, gloss)), (1, (1, 1, 1, 0))]))
    c.paint()
    c.reset_clip()
    squircle(c, 1.7, 1.7, 96.6, 96.6)
    c.set_line_width(1.2 * U)
    c.set_source(vgrad(1, 99, [(0, (1, 1, 1, rim)), (0.18, (1, 1, 1, rim * 0.25)), (0.75, (1, 1, 1, 0.06)),
                               (1, (1, 1, 1, rim * 0.45))]))
    c.stroke()
    return Image.alpha_composite(img, pil(s))


def folder_paths(c, x, y, w, h):
    """A folder in a w×h box: the back with its tab, then the front (returned as a function)."""
    sx, sy = w / 100.0, h / 78.0

    def P(px, py):
        return ((x + px * sx) * U, (y + py * sy) * U)

    r = 5
    c.move_to(*P(r, 0))
    c.line_to(*P(33, 0))
    c.curve_to(*P(37, 0), *P(39, 1.5), *P(41, 4))
    c.curve_to(*P(43, 6.6), *P(45, 8), *P(49, 8))
    c.line_to(*P(100 - r, 8))
    c.curve_to(*P(100, 8), *P(100, 8), *P(100, 8 + r))
    c.line_to(*P(100, 78 - r))
    c.curve_to(*P(100, 78), *P(100, 78), *P(100 - r, 78))
    c.line_to(*P(r, 78))
    c.curve_to(*P(0, 78), *P(0, 78), *P(0, 78 - r))
    c.line_to(*P(0, r))
    c.curve_to(*P(0, 0), *P(0, 0), *P(r, 0))
    c.close_path()


def folder(x, y, w, h, arrow=False):
    sy = h / 78.0
    s = surface()
    c = cairo.Context(s)
    folder_paths(c, x, y, w, h)
    c.set_source(vgrad(y, y + h, [(0, hexc("#5fb1fb")), (1, hexc("#2b7fe3"))]))
    c.fill()
    # The paper peeking out between back and front.
    rrect(c, x + w * 0.05, y + 13 * sy, w * 0.90, 20 * sy, 2.5)
    c.set_source(vgrad(y + 13 * sy, y + 26 * sy, [(0, hexc("#ffffff")), (1, hexc("#e4edf8"))]))
    c.fill()
    # The front, a little lighter, with a light top edge.
    fy = y + 20 * sy
    rrect(c, x, fy, w, h - 20 * sy, 5 * min(1, w / 70))
    c.set_source(vgrad(fy, y + h, [(0, hexc("#93cfff")), (0.55, hexc("#62b1fb")), (1, hexc("#4a9cf2"))]))
    c.fill()
    rrect(c, x + 0.6, fy + 0.35, w - 1.2, 2.2, 1.1)
    c.set_source_rgba(1, 1, 1, 0.55)
    c.fill()
    # A shade at the very bottom of the front.
    rrect(c, x, y + h - 4 * sy, w, 4 * sy, 4 * min(1, w / 70))
    c.set_source(vgrad(y + h - 4 * sy, y + h, [(0, (0.05, 0.25, 0.6, 0)), (1, (0.05, 0.25, 0.6, 0.18))]))
    c.fill()
    if arrow:
        cx, top, bot = x + w / 2, fy + 10 * sy, y + h - 11 * sy
        hw = w * 0.13

        def arrow_path(dy):
            c.move_to(cx * U, (top + dy) * U)
            c.line_to(cx * U, (bot + dy) * U)
            c.move_to((cx - hw) * U, (bot - hw + dy) * U)
            c.line_to(cx * U, (bot + dy) * U)
            c.line_to((cx + hw) * U, (bot - hw + dy) * U)

        c.set_line_cap(cairo.LINE_CAP_ROUND)
        c.set_line_join(cairo.LINE_JOIN_ROUND)
        c.set_line_width(w * 0.075 * U)
        arrow_path(0.9)
        c.set_source_rgba(1, 1, 1, 0.45)  # the light under the pressed-in arrow
        c.stroke()
        arrow_path(0)
        c.set_source(vgrad(top, bot, [(0, hexc("#2f80e6")), (1, hexc("#1f68cf"))]))
        c.stroke()
    return pil(s)


def gear():
    s = surface()
    c = cairo.Context(s)
    cx = cy = 50 * U
    teeth, ro, rr = 18, 40.0, 34.5
    for i in range(teeth * 4):
        t = 2 * math.pi * i / (teeth * 4) - math.pi / 2
        r = ro if i % 4 in (1, 2) else rr
        # Teeth narrower at the tip.
        dt = (0.11 if i % 4 == 1 else -0.11) * (2 * math.pi / teeth / 4) if i % 4 in (1, 2) else 0
        px, py = cx + r * U * math.cos(t + dt), cy + r * U * math.sin(t + dt)
        (c.move_to if i == 0 else c.line_to)(px, py)
    c.close_path()
    c.set_source(vgrad(10, 90, [(0, hexc("#7b818b")), (0.5, hexc("#4c5159")), (1, hexc("#2a2d33"))]))
    c.fill()
    # A bevel: a light ring just inside the teeth, a dark groove, then the face.
    for r, col, lw in ((32.5, (1, 1, 1, 0.28), 1.1), (30.6, (0, 0, 0, 0.45), 1.6)):
        c.arc(cx, cy, r * U, 0, 2 * math.pi)
        c.set_line_width(lw * U)
        c.set_source_rgba(*col)
        c.stroke()
    c.arc(cx, cy, 29.5 * U, 0, 2 * math.pi)
    face = cairo.RadialGradient(cx - 6 * U, cy - 10 * U, 2 * U, cx, cy, 30 * U)
    face.add_color_stop_rgba(0, *hexc("#a9afb8"))
    face.add_color_stop_rgba(1, *hexc("#5d636c"))
    c.set_source(face)
    c.fill()
    # Six round lightening holes.
    for k in range(6):
        t = 2 * math.pi * k / 6 - math.pi / 2 + math.pi / 6
        hx, hy = cx + 18.5 * U * math.cos(t), cy + 18.5 * U * math.sin(t)
        c.arc(hx, hy + 0.7 * U, 4.9 * U, 0, 2 * math.pi)
        c.set_source_rgba(1, 1, 1, 0.3)
        c.fill()
        c.arc(hx, hy, 4.9 * U, 0, 2 * math.pi)
        c.set_source(vgrad(0, 100, [(0, hexc("#1c1e22")), (1, hexc("#33373d"))]))
        c.fill()
    # The hub.
    c.arc(cx, cy, 9.5 * U, 0, 2 * math.pi)
    c.set_source(vgrad(40, 60, [(0, hexc("#f4f5f7")), (1, hexc("#9aa0a9"))]))
    c.fill()
    c.arc(cx, cy, 3.6 * U, 0, 2 * math.pi)
    c.set_source(vgrad(46, 54, [(0, hexc("#25282d")), (1, hexc("#4a4f57"))]))
    c.fill()
    return pil(s)


def controller():
    s = surface()
    c = cairo.Context(s)
    k = 1.0
    # Body: two grips joined by a bridge.
    c.move_to(30 * U, 33 * U)
    c.line_to(70 * U, 33 * U)
    c.curve_to(80 * U, 33 * U, 85 * U, 38 * U, 87 * U, 47 * U)
    c.line_to(90.5 * U, 63 * U)
    c.curve_to(92 * U, 71 * U, 83 * U, 75 * U, 78 * U, 69 * U)
    c.line_to(71 * U, 60 * U)
    c.line_to(29 * U, 60 * U)
    c.line_to(22 * U, 69 * U)
    c.curve_to(17 * U, 75 * U, 8 * U, 71 * U, 9.5 * U, 63 * U)
    c.line_to(13 * U, 47 * U)
    c.curve_to(15 * U, 38 * U, 20 * U, 33 * U, 30 * U, 33 * U)
    c.close_path()
    c.set_source(vgrad(33, 74, [(0, hexc("#fbfbfd")), (1, hexc("#c4c9d1"))]))
    c.fill_preserve()
    c.set_line_width(0.8 * U)
    c.set_source_rgba(1, 1, 1, 0.8)
    c.stroke()
    # D-pad.
    c.set_source(vgrad(40, 56, [(0, hexc("#3a3e46")), (1, hexc("#565b64"))]))
    rrect(c, 25.5, 43.5, 4.6, 13, 1.2)
    c.fill()
    rrect(c, 21.3, 47.7, 13, 4.6, 1.2)
    c.fill()
    # Face buttons.
    for (bx, by, col) in ((70, 42.5, "#5aa0f2"), (76, 48.5, "#ef6a6a"), (64, 48.5, "#f2c14e"), (70, 54.5, "#57c27a")):
        c.arc(bx * U, by * U, 2.9 * U, 0, 2 * math.pi)
        c.set_source(vgrad(by - 3, by + 3, [(0, hexc(col)), (1, hexc(col, 0.85))]))
        c.fill()
    # Sticks.
    for (bx, by) in ((40, 56), (60, 56)):
        c.arc(bx * U, by * U, 4.4 * U, 0, 2 * math.pi)
        c.set_source(vgrad(by - 4, by + 4, [(0, hexc("#8b919a")), (1, hexc("#3f434a"))]))
        c.fill()
    return pil(s)


def globe():
    """A globe, Henge X's own browser glyph: a blue sphere with its meridians and parallels, lit at the top left."""
    s = surface()
    c = cairo.Context(s)
    cx = cy = 50 * U
    r = 33 * U
    c.arc(cx, cy, r, 0, 2 * math.pi)
    body = cairo.RadialGradient(cx - 12 * U, cy - 14 * U, 3 * U, cx, cy, r)
    body.add_color_stop_rgba(0, *hexc("#8fd0ff"))
    body.add_color_stop_rgba(0.55, *hexc("#2f8ff0"))
    body.add_color_stop_rgba(1, *hexc("#1449b8"))
    c.set_source(body)
    c.fill()
    c.save()
    c.arc(cx, cy, r, 0, 2 * math.pi)
    c.clip()
    c.set_line_width(1.6 * U)
    c.set_source_rgba(1, 1, 1, 0.78)
    for k in (-2, -1, 0, 1, 2):
        # Meridians: ellipses narrowing towards the edge.
        w = abs(math.cos(k * math.pi / 5)) * r
        c.save()
        c.translate(cx, cy)
        c.scale(max(w, 0.01) / r, 1)
        c.arc(0, 0, r, 0, 2 * math.pi)
        c.restore()
        c.stroke()
    for k in (-2, -1, 0, 1, 2):
        y = cy + k * r * 0.38
        half = math.sqrt(max(r * r - (y - cy) ** 2, 0))
        c.move_to(cx - half, y)
        c.line_to(cx + half, y)
        c.stroke()
    c.restore()
    c.arc(cx, cy, r - 0.6 * U, 0, 2 * math.pi)
    c.set_line_width(1.2 * U)
    c.set_source_rgba(1, 1, 1, 0.55)
    c.stroke()
    return pil(s)


def compose(base, glyph, blur=2.4, dy=1.6, alpha=0.32):
    return Image.alpha_composite(Image.alpha_composite(base, shadow(glyph, blur, dy, alpha)), glyph)


def main(out):
    empty = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    files = compose(tile("#fdfeff", "#dfe5ee"), folder(15, 24, 70, 54.6))
    files = glass(files, rim=0.9, gloss=0.18)
    files.save(f"{out}/icon-files.png")
    downloads = compose(empty, folder(7, 15, 86, 67.1, arrow=True), blur=2.0, dy=1.8, alpha=0.38)
    downloads.save(f"{out}/icon-downloads.png")
    settings = compose(tile("#e7e9ec", "#a7acb4"), gear(), blur=2.2, dy=1.8, alpha=0.38)
    settings = glass(settings, rim=0.85, gloss=0.2)
    settings.save(f"{out}/icon-settings.png")
    game = compose(tile("#565c6a", "#1b1e25"), controller(), blur=2.0, dy=1.8, alpha=0.45)
    game = glass(game, rim=0.55, gloss=0.16)
    game.save(f"{out}/icon-game.png")
    browser = compose(tile("#fdfeff", "#dde3ec"), globe(), blur=2.2, dy=1.8, alpha=0.35)
    browser = glass(browser, rim=0.9, gloss=0.18)
    browser.save(f"{out}/icon-browser.png")


if __name__ == "__main__":
    main(sys.argv[1])
