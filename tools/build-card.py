#!/usr/bin/env python3
"""Render the info card (marketing/card/) to a printable A4 sheet and a preview.

The card is a business card, 85 x 55 mm landscape: front the poster's
scene with the big pin, back the playground fence of the docs start page
with the QR code to spieli.eu on the signboard at its gate. Its pixel art
and webfonts are spieli's own: this script first copies them into
card.html, between <!--poster:NAME attrs--> ... <!--/poster--> markers
from marketing/poster/poster.html (sun, hills, meadow edge, trees, the
spieli.eu word mark, fonts) and <!--docs:NAME attrs--> ... <!--/docs-->
markers from web/docs-start.html (play equipment, the gate's leaf), so
the card stays one design with poster and docs and still opens on its
own in a browser.

For every language writes to marketing/card/print/:

  card-<lang>-a4.pdf   ten cards on A4 portrait (sheet.html), page 1 front,
                       page 2 back; print duplex, flip on the long edge
  card-<lang>.png      front above back, for a quick look

Rendering and flattening work as in build-poster.py (headless Chromium,
then Ghostscript to one opaque 600 dpi image per page, which a Brother
inkjet's PDF firmware prints faithfully).

Usage: python3 tools/build-card.py [--lang de,en,sk]
"""

import argparse
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CARD_DIR = ROOT / 'marketing' / 'card'
CARD = CARD_DIR / 'card.html'
POSTER = ROOT / 'marketing' / 'poster' / 'poster.html'
DOCS = ROOT / 'web' / 'docs-start.html'
OUT_DIR = CARD_DIR / 'print'
LANGS = ['de', 'en', 'sk']

sys.dont_write_bytecode = True   # no tools/__pycache__ from loading build-poster.py
_spec = importlib.util.spec_from_file_location('build_poster', ROOT / 'tools' / 'build-poster.py')
poster = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(poster)

# Which of the poster's <svg> elements each marker takes: the first whose
# attributes contain this text.
PICK = {
    'sun': 'deco sun',
    'hills': 'deco hills',
    'edge': 'front-edge',
    'tree': 'viewBox="0 0 11 11"',
    'bush': 'viewBox="0 0 7 9"',
    'url': 'class="url"',
    'arrow': 'viewBox="0 0 7 5"',
}
MARKER = re.compile(r'<!--(poster|docs):(\w+)([^>]*?)-->.*?<!--/\1-->', re.S)


def poster_parts():
    html = POSTER.read_text()
    svgs = re.findall(r'<svg ([^>]*)>(.*?)</svg>', html, re.S)
    parts = {}
    for name, needle in PICK.items():
        attrs, body = next((a, b) for a, b in svgs if needle in a)
        # keep what draws (viewBox, aspect, rendering, accessibility); class
        # and placement come from the card's marker
        keep = ' '.join(re.findall(r'(?:viewBox|preserveAspectRatio|shape-rendering|role|aria-[\w-]+)="[^"]*"', attrs))
        parts[name] = (keep, body)
    head = html[html.index('<link'):html.index('</style>') + len('</style>')]
    return parts, head


def docs_symbols():
    """The docs start page's sprites (<symbol id=...>), as (viewBox attribute, body)."""
    return {i: (f'viewBox="{v}"', b) for i, v, b in
            re.findall(r'<symbol id="([\w-]+)" viewBox="([^"]*)">(.*?)</symbol>', DOCS.read_text(), re.S)}


def sync():
    """Copy the poster's fonts and pixel art and the docs page's sprites into card.html;
    True if it changed."""
    parts, head = poster_parts()
    sprites = docs_symbols()
    old = CARD.read_text()

    def fill(m):
        src, name, attrs = m.group(1), m.group(2), m.group(3).strip()
        if src == 'poster' and name == 'fonts':
            inner = head
        else:
            keep, body = (parts if src == 'poster' else sprites)[name]
            if src == 'docs':
                keep += ' preserveAspectRatio="none" aria-hidden="true"'
            inner = f'<svg {attrs} {keep}>{body}</svg>' if attrs else f'<svg {keep}>{body}</svg>'
        return f'<!--{src}:{name}{m.group(3)}-->{inner}<!--/{src}-->'

    new = MARKER.sub(fill, old)
    if new != old:
        CARD.write_text(new)
    return new != old


def build(browser, gs, lang):
    out = OUT_DIR / f'card-{lang}-a4.pdf'
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        render(browser, gs, [f'sheet.html?side={side}&lang={lang}' for side in ('front', 'back')],
               tmp / 'sheet.pdf')
        # written aside and moved: an interrupted build never leaves a half-written file
        shutil.move(tmp / 'sheet.pdf', out)
        print(f'  {out.relative_to(ROOT)}')
        preview(browser, gs, lang, tmp)


def render(browser, gs, pages, out):
    """Each page by Chromium to PDF, then all flattened in one pass into one PDF,
    each page one opaque 600 dpi image (flattened once: no second recompression)."""
    with tempfile.TemporaryDirectory() as tmp:
        raws = []
        for i, page in enumerate(pages):
            raw = Path(tmp) / f'raw{i}.pdf'
            subprocess.run(
                [browser, '--headless', '--disable-gpu', '--no-pdf-header-footer',
                 f'--user-data-dir={Path(tmp) / "profile"}',
                 '--virtual-time-budget=10000', f'--print-to-pdf={raw}', CARD_DIR.as_uri() + '/' + page],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            if not raw.exists() or raw.stat().st_size == 0:
                sys.exit(f'Rendering {page} produced no PDF.')
            raws.append(str(raw))
        subprocess.run(
            [gs, '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=pdfwrite',
             '-dCompatibilityLevel=1.3', '-dHaveTransparency=false', '-r600',
             f'-sOutputFile={out}', *raws],
            check=True, timeout=1800)


def preview(browser, gs, lang, tmp):
    """Front above back of one card, 300 dpi, on a light grey ground."""
    pngs = []
    for side in ('front', 'back'):
        pdf = tmp / f'card-{side}.pdf'
        render(browser, gs, [f'card.html?side={side}&lang={lang}'], pdf)
        png = tmp / f'card-{side}.png'
        subprocess.run([gs, '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER', '-sDEVICE=png16m',
                        '-r1200', '-dDownScaleFactor=4', f'-sOutputFile={png}', str(pdf)],
                       check=True, timeout=600)
        pngs.append(str(png))
    out = OUT_DIR / f'card-{lang}.png'
    subprocess.run(['magick', '-background', '#e4e4e4', *pngs, '-bordercolor', '#e4e4e4',
                    '-border', '40', '-append', str(tmp / 'preview.png')], check=True)
    shutil.move(tmp / 'preview.png', out)
    print(f'  {out.relative_to(ROOT)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--lang', default=','.join(LANGS),
                        help='comma-separated languages (default: %(default)s)')
    args = parser.parse_args()
    langs = [lang.strip() for lang in args.lang.split(',') if lang.strip()]
    unknown = set(langs) - set(LANGS)
    if unknown:
        sys.exit(f'Unknown language(s): {", ".join(sorted(unknown))}. Known: {", ".join(LANGS)}.')

    if sync():
        print(f'  {CARD.relative_to(ROOT)} (pixel art and fonts from the poster)')
    browser = poster.find_browser()
    gs = poster.find_ghostscript()
    OUT_DIR.mkdir(exist_ok=True)
    with ThreadPoolExecutor(max_workers=min(len(langs), os.cpu_count() or 1)) as pool:
        for future in [pool.submit(build, browser, gs, lang) for lang in langs]:
            future.result()


if __name__ == '__main__':
    main()
