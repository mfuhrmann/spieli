#!/usr/bin/env python3
"""Build the spieli shirt print (marketing/shirt/) for DTF printing.

Writes, committed so the files can be uploaded to a print shop without building:

  marketing/shirt/spieli-shirt-light.png   for light shirts (white too)
  marketing/shirt/spieli-shirt-dark.png    for dark shirts
  marketing/shirt/preview.png              both, on a light and a dark shirt

Each upload is a transparent 300 dpi canvas of the shop's whole print area
(350 x 396 mm), the motif 300 mm wide, centred, 40 mm from the top: the shop
places an upload over its print area and offers no positioning of its own.

The motif is the poster in shirt form: the big pin on a strip of meadow, trees,
two small pins, clouds and sun, the spieli.eu word mark and "DIE SPIELPLATZKARTE"
underneath. Meadow, trees, sun, clouds and small pins are pixel art drawn here in
cells of about 3 mm; sun, bush, small tree and word mark are read straight from
marketing/poster/poster.html, so the two stay one design. The big pin is the app
logo itself (app/src/images/spieli_logo.png) placed as an image. It is soft
pixel art, not on a clean grid, but at print size its soft edges are under a
millimetre; snapping it to a grid moved it visibly away from the logo.

DTF limits are checked on every build: ink thinner than 1 mm can lift in the
wash, gaps narrower than 0.5 mm can fill up. The motif is pixel art at ~3 mm,
so both should stay at 0 %.

Usage: python3 tools/build-shirt.py [--frame]
  --frame   also write <name>-frame.png (not committed): the upload with the
            print area outlined and 5 cm ticks, to see in the shop's mock-up
            where the motif sits. Never order these.

Needs fonttools (pip install fonttools), rsvg-convert and ImageMagick (magick).
"""

import argparse
import base64
import math
import re
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from fontTools.pens.svgPathPen import SVGPathPen
    from fontTools.pens.transformPen import TransformPen
    from fontTools.ttLib import TTFont
except ImportError:
    sys.exit("build-shirt: needs fonttools (pip install fonttools)")

ROOT = Path(__file__).resolve().parent.parent
SHIRT = ROOT / "marketing" / "shirt"
FONT = SHIRT / "fonts" / "Silkscreen-Bold.ttf"
LOGO = ROOT / "app" / "src" / "images" / "spieli_logo.png"
POSTER = ROOT / "marketing" / "poster" / "poster.html"

DPI = 300
AREA_MM = (350, 396)   # the shop's print area; every upload is a canvas of it
WIDTH_MM = 300         # printed width of the motif
TOP_MM = 40            # motif's distance from the top of the print area

INK = "#10243a"        # poster ink
LIGHT = "#ffffff"
GRASS, GRASS_DK, FAR = "#67bf5c", "#3d8b3d", "#9ad48e"   # poster meadow
RED, SHADOW = "#f8302a", "#46575a"                        # logo red and shadow
PIN_W = 47             # width of the big pin in cells

VARIANTS = {"light": INK, "dark": LIGHT}                  # variant: colour of the lettering
PREVIEW_SHIRT = {"light": "#ffffff", "dark": "#3d4045"}

TMP = Path(tempfile.mkdtemp(prefix="spieli-shirt-"))


def mm(v):
    return round(v / 25.4 * DPI)


def run(*cmd, capture=False):
    r = subprocess.run([str(c) for c in cmd], check=True, capture_output=capture, text=capture)
    return r.stdout if capture else None

# --- svg helpers ---------------------------------------------------------------


def rects(cells):
    """{(x, y): colour} -> svg rects, horizontal runs merged."""
    out, rows = [], {}
    for (x, y), c in cells.items():
        rows.setdefault(y, []).append((x, c))
    for y, row in rows.items():
        row.sort()
        i = 0
        while i < len(row):
            x0, c = row[i]
            j = i
            while j + 1 < len(row) and row[j + 1] == (row[j][0] + 1, c):
                j += 1
            out.append('<rect x="%g" y="%g" width="%g" height="1" fill="%s"/>' % (x0, y, j - i + 1, c))
            i = j + 1
    return "\n".join(out)


def text(s, px, x, y, col):
    """Silkscreen text, px = size of one font pixel (1/8 em), y = top of the caps.
    Returns (svg, width)."""
    f = TTFont(FONT)
    gs, cmap = f.getGlyphSet(), f.getBestCmap()
    sc = 8 * px / f["head"].unitsPerEm
    pen, cx = SVGPathPen(gs), 0.0
    for ch in s:
        g = cmap[ord(ch)]
        gs[g].draw(TransformPen(pen, (sc, 0, 0, -sc, x + cx, y + 5 * px)))
        cx += gs[g].width * sc
    # Silkscreen's advances end in one pixel of space
    return '<path d="%s" fill="%s"/>' % (pen.getCommands(), col), cx - px


def poster_svgs():
    return re.findall(r'<svg ([^>]*)>(.*?)</svg>', POSTER.read_text())


def poster_sprite(i):
    """The i-th inline pixel svg of the poster (0 sun, 2 bush, 10 tree) as cells."""
    return {(int(x), int(y)): c for x, y, c in re.findall(
        r'<rect x="(\d+)" y="(\d+)" width="1" height="1" fill="(#[0-9a-f]+)"', poster_svgs()[i][1])}


def word_cells(col):
    """The poster's hand-set spieli.eu word mark (41 x 9 cells)."""
    body = next(b for a, b in poster_svgs() if 'class="url"' in a)
    cells = {}
    for x, y, w, h in (map(int, m) for m in
                       re.findall(r'<rect x="(\d+)" y="(\d+)" width="(\d+)" height="(\d+)"', body)):
        for i in range(w):
            for j in range(h):
                cells[(x + i, y + j)] = col
    return cells


def art(rows, colours):
    return {(x, y): colours[ch] for y, r in enumerate(rows) for x, ch in enumerate(r) if ch in colours}


def put(cells, sprite, ox, oy, flip=False):
    w = max(x for x, _ in sprite) + 1
    for (x, y), c in sprite.items():
        cells[(ox + (w - 1 - x if flip else x), oy + y)] = c


def outline(cells, region, col):
    """Colour every empty cell 4-adjacent to a cell of region."""
    for (x, y) in list(region):
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            cells.setdefault((x + dx, y + dy), col)

# --- sprites ---------------------------------------------------------------------

# clouds as in the logo: white with a light blue underside, so they keep their
# volume on a white shirt, where the white itself disappears
CLOUD = [".......####.........", "......######........", "...############.....", "..##############....",
         "####################", ".ssssssssssssssssss."]
CLOUD_S = ["....####....", "..########..", "############", ".ssssssssss."]
CLOUD_COL = {"#": LIGHT, "s": "#cce6fd"}
TREE_BIG = [".....#####.....", "...##mmmmm##...", "..#mmmllmmmm#..", ".#mmmlllmmmmm#.",
            ".#mmllmmmmmmm#.", "#mmmmmmmmmmmmm#", "#mmmmmmmmmmmdm#", "#mmmmmmmmmmddm#",
            ".#mmmmmmmmddm#.", ".#mmmdmmmddm#..", "..##mmmmmmm##..", "....###t###....",
            "......ttt......", "......ttt......", "......ttt......", ".....ttttt....."]
TREE_COL = {"#": "#2e7d32", "m": "#4caf50", "l": "#81c784", "d": "#2e7d32", "t": "#8d5a34"}
MINIPIN_FAR = [".###.", "#rrr#", "#rwr#", "#rrr#", ".#r#.", "..#..", ".sss."]
MINIPIN_NEAR = ["..####..", ".#rrrr#.", "#rrrrrr#", "#rrwwrr#", "#rrwwrr#", "#rrrrrr#",
                ".#rrrr#.", "..#rr#..", "...##...", "..ssss.."]


def sun_cells():
    """Pixel sun: disc of radius 5, eight rays."""
    c = {}
    for x in range(-5, 6):
        for y in range(-5, 6):
            r = x * x + y * y
            if r <= 27:
                c[(x, y)] = "#ffd54f" if r <= 16 else "#ffca28"
    for dx, dy in ((1, 0), (0, 1), (-1, 0), (0, -1)):
        for k in (7, 8):
            c[(dx * k, dy * k)] = "#ffca28"
    for dx, dy in ((1, 1), (1, -1), (-1, 1), (-1, -1)):
        for k in (5, 6):
            c[(dx * k, dy * k)] = "#ffca28"
    return c


def pin_image(cx, tip_y, cells_wide):
    """The app logo as an embedded image, PIN_W cells wide, centred on cx, its tip
    on tip_y. Returns (svg, x, y, w, h) in cells.

    Trimmed, alpha cut at 50 % (DTF has no half-transparent ink; the soft edge
    pixels would print as a pale fringe) and scaled up with Lanczos to about twice
    the print resolution, so the renderer only has to place it."""
    png = TMP / "pin.png"
    run("magick", LOGO, "-trim", "+repage", png)
    w_px, h_px = map(int, run("magick", "identify", "-format", "%w %h", png, capture=True).split())
    # the tip: the lowest row with logo red in it; below it is the logo's shadow
    rows = run("magick", png, "-fx", "(r>0.7&&g<0.4&&b<0.4&&a>0.5)?1:0", "-scale", "1x%d!" % h_px,
               "-threshold", "0", "txt:-", capture=True)
    tip_px = max(int(m.group(1)) for m in re.finditer(r"^0,(\d+):.*\(255", rows, re.M))
    s = PIN_W / w_px
    target = 2 * mm(WIDTH_MM * PIN_W / cells_wide)
    run("magick", png, "-channel", "A", "-threshold", "50%", "+channel",
        "-filter", "Lanczos", "-resize", "%dx" % target, png)
    data = base64.b64encode(png.read_bytes()).decode()
    w, h = PIN_W, h_px * s
    x, y = cx - w / 2, tip_y - (tip_px + 0.5) * s
    return ('<image x="%g" y="%g" width="%g" height="%g" preserveAspectRatio="none" '
            'href="data:image/png;base64,%s"/>' % (x, y, w, h, data), x, y, w, h)

# --- the motif ---------------------------------------------------------------------


def motif(variant):
    """Return (svg path, width, height in cells) of the motif for one variant.

    The pin stands centred on a strip of meadow with rounded, stepped ends; a big
    cloud left, the sun behind a small cloud right (as on the poster); a tree
    group each side of the pin, a small pin far back at the left end and a bigger
    one in front, between the right pair of trees: there are more playgrounds.
    Nothing boxed in: the shirt is the sky."""
    fg = VARIANTS[variant]
    cells = {}
    for x in range(-46, 46):                       # meadow: back band with hills, front band
        e = 45.5 - abs(x + 0.5)                    # cells to the end
        hill = round(1.5 + 1.2 * math.sin(x / 5.0) + 0.6 * math.sin(x / 2.1 + 2))
        if e >= 4:
            top = -3 - hill + max(0, 9 - int(e))
            for y in range(min(top, -1), 0):
                cells[(x, y)] = FAR
        for y in range(0, 6):
            if e >= (3, 1, 0, 0, 1, 3)[y]:
                cells[(x, y)] = GRASS
        if (x * 7) % 9 < 3 and e > 8:
            cells[(x, -1)] = GRASS                 # tufts
    for x, y, w in ((-30, 3, 2), (-8, 4, 3), (14, 2, 2), (28, 4, 2)):
        for i in range(w):
            cells[(x + i, y)] = GRASS_DK           # the poster's grass dashes
    tree_s, bush = poster_sprite(10), poster_sprite(2)
    pc = {"#": INK, "r": RED, "w": LIGHT, "s": SHADOW}
    put(cells, tree_s, -27, -11)
    put(cells, bush, -33, -9)
    put(cells, art(TREE_BIG, TREE_COL), 12, -15)
    put(cells, bush, 37, -8, flip=True)
    put(cells, art(MINIPIN_FAR, pc), -40, -5)      # far: smaller, on the back meadow
    put(cells, art(MINIPIN_NEAR, pc), 28, -5)      # near: bigger, in the front grass
    sky = {}
    put(sky, art(CLOUD, CLOUD_COL), -44, -60)
    put(sky, art(CLOUD_S, CLOUD_COL), 18, -55)
    if variant == "light":                         # white clouds need an edge on a light shirt
        outline(sky, list(sky), INK)
    for (x, y), c in sun_cells().items():
        sky.setdefault((x + 32, y - 61), c)
    cells.update(sky)

    # lettering: word mark at 1.5 cells per pixel, tagline at 0.72 (caps 11 mm)
    ws, tpx, wy = 1.5, 0.72, 10
    tag, tag_w = "DIE SPIELPLATZKARTE", text("DIE SPIELPLATZKARTE", 0.72, 0, 0, fg)[1]
    word = '<g transform="translate(%g,%g) scale(%g)">%s</g>' % (-20.5 * ws, wy, ws, rects(word_cells(fg)))
    tag_svg, _ = text(tag, tpx, -tag_w / 2, wy + 11.5 * ws, fg)

    xs, ys = [x for x, _ in cells], [y for _, y in cells]
    x0, x1, y0 = min(xs), max(xs) + 1, min(ys)
    y1 = wy + 11.5 * ws + 5 * tpx
    pin = pin_image(0, 3, x1 - x0 + 2)
    W, H = x1 - x0 + 2, y1 - y0 + 2
    body = "\n".join([rects(cells), pin[0], word, tag_svg])
    svg = TMP / ("motif-%s.svg" % variant)
    svg.write_text('<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" '
                   'width="%gmm" height="%gmm" viewBox="0 0 %g %g" shape-rendering="crispEdges">\n'
                   '<g transform="translate(%g,%g)">%s</g>\n</svg>\n'
                   % (WIDTH_MM, WIDTH_MM * H / W, W, H, 1 - x0, 1 - y0, body))
    return svg, W, H

# --- output ----------------------------------------------------------------------------


def upload(svg, out):
    """Render svg WIDTH_MM wide onto the transparent print-area canvas."""
    motif_png = TMP / (svg.stem + ".png")
    run("rsvg-convert", "-w", mm(WIDTH_MM), svg, "-o", motif_png)
    run("magick", "-size", "%dx%d" % (mm(AREA_MM[0]), mm(AREA_MM[1])), "xc:none",
        motif_png, "-geometry", "+%d+%d" % (mm((AREA_MM[0] - WIDTH_MM) / 2), mm(TOP_MM)),
        "-composite", "-units", "PixelsPerInch", "-density", DPI, out)


def check(svg):
    """DTF limits at print size: share of ink thinner than 1 mm, share of the area
    in gaps narrower than 0.5 mm (morphological open / close with a disk)."""
    a, o, c = TMP / "a.png", TMP / "o.png", TMP / "c.png"
    run("rsvg-convert", "-w", mm(WIDTH_MM), svg, "-o", a)
    run("magick", a, "-alpha", "extract", "-threshold", "50%", a)
    run("magick", a, "-morphology", "Open", "Disk:%g" % (0.5 * DPI / 25.4), o)
    run("magick", a, "-morphology", "Close", "Disk:%g" % (0.25 * DPI / 25.4), c)
    mean = lambda *args: float(run("magick", *args, "-format", "%[fx:mean]", "info:", capture=True))
    ink = mean(a)
    thin = mean(a, o, "-compose", "minus_src", "-composite")
    gaps = mean(c, a, "-compose", "minus_src", "-composite")
    return thin / ink * 100, gaps * 100


def frame(src, out):
    """The upload with the print area outlined and ticks every 5 cm, for the shop's mock-up."""
    w, h = mm(AREA_MM[0]), mm(AREA_MM[1])
    ticks = []
    for cm in range(5, AREA_MM[1] // 10 + 1, 5):
        y = mm(cm * 10)
        ticks += ["-draw", "line 0,%d 150,%d" % (y, y), "-draw", "line %d,%d %d,%d" % (w - 151, y, w - 1, y)]
    run("magick", src, "-fill", "none", "-stroke", "#ff3399", "-strokewidth", 12,
        "-draw", "rectangle 6,6 %d,%d" % (w - 7, h - 7), "-strokewidth", 8, *ticks,
        "-units", "PixelsPerInch", "-density", DPI, out)


def preview(files):
    """Both uploads side by side, each on its shirt colour, with its file name."""
    tiles = []
    for variant, f in files.items():
        tiles += ["(", f, "-background", PREVIEW_SHIRT[variant], "-flatten", "-resize", "400x",
                  "-bordercolor", "#bbbbbb", "-border", 2, "-background", "#ffffff",
                  "-gravity", "center", "-extent", "480x560",
                  "-gravity", "south", "-splice", "0x50", "-font", FONT, "-pointsize", 14,
                  "-fill", INK, "-annotate", "+0+18", f.name.upper(), ")"]
    run("magick", *tiles, "+append", "+repage", SHIRT / "preview.png")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--frame", action="store_true", help="also write <name>-frame.png for the shop's mock-up")
    args = ap.parse_args()
    files = {}
    for variant in VARIANTS:
        svg, W, H = motif(variant)
        out = SHIRT / ("spieli-shirt-%s.png" % variant)
        upload(svg, out)
        thin, gaps = check(svg)
        print("%s: %.0f x %.0f mm, ink < 1 mm: %.1f %%, gaps < 0.5 mm: %.2f %%"
              % (out.relative_to(ROOT), WIDTH_MM, WIDTH_MM * H / W, thin, gaps))
        if args.frame:
            frame(out, out.with_name(out.stem + "-frame.png"))
        files[variant] = out
    preview(files)
    print(SHIRT.relative_to(ROOT) / "preview.png")


if __name__ == "__main__":
    main()
