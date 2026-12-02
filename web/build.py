#!/usr/bin/env python3
"""Builds the two hand-made pages of spieli's website.

    python3 web/build.py <out>

writes
    <out>/landing/     spieli.eu: index.html, logo.png, fonts/
    <out>/docs-start/  the start page of spieli.eu/docs/: index.html, logo.png, fonts/
                       (copied over MkDocs' own index.html after `mkdocs build`)

Both pages are single HTML files: the sprites taken from marketing/poster/poster.html
(sprites.svg.part) are inlined at {{SPRITES}}, and {{P}} is the path prefix of their assets.
The fonts and the pin are the docs theme's copies, favicon and icons the app's, so there is one of
each in the repo.
"""
import os
import shutil
import sys

here = os.path.dirname(os.path.abspath(__file__))
assets = os.path.join(here, 'docs-theme', 'assets', 'spieli')


def read(name):
    with open(os.path.join(here, name), encoding='utf-8') as f:
        return f.read()


def page(out, html):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, 'index.html'), 'w', encoding='utf-8') as f:
        f.write(html)
    shutil.copyfile(os.path.join(assets, 'pin.png'), os.path.join(out, 'logo.png'))
    shutil.copytree(os.path.join(assets, 'fonts'), os.path.join(out, 'fonts'), dirs_exist_ok=True)
    app_public = os.path.join(here, '..', 'app', 'public')
    shutil.copyfile(os.path.join(app_public, 'favicon.ico'), os.path.join(out, 'favicon.ico'))
    os.makedirs(os.path.join(out, 'icons'), exist_ok=True)
    for icon in ('favicon-96x96.png', 'apple-touch-icon.png', 'icon-512.png'):
        shutil.copyfile(os.path.join(app_public, 'icons', icon), os.path.join(out, 'icons', icon))


def main(out):
    sprites = read('sprites.svg.part')
    page(os.path.join(out, 'landing'), read('landing.html').replace('{{SPRITES}}', sprites).replace('{{P}}', ''))
    page(os.path.join(out, 'docs-start'),
         read('docs-start.html').replace('{{SPRITES}}', sprites).replace('{{P}}', ''))


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
