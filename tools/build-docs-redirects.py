#!/usr/bin/env python3
"""Builds the redirect pages that replace the docs on GitHub Pages (#1108).

    python3 tools/build-docs-redirects.py <mkdocs-site-dir> <out-dir>

The docs moved from mfuhrmann.github.io/spieli/ to spieli.eu/docs/. Links to the
old address live on in release notes, forum posts, operators' bookmarks and old
installers, so GitHub Pages keeps serving one small page per docs page, each
sending the reader to the same page under spieli.eu/docs/:

- a script that carries the #anchor and ?query along (a meta refresh cannot),
- a meta refresh for readers without JavaScript,
- a canonical link, so search engines move the page instead of keeping both,
- a plain link, in case neither of the above runs.

404.html does the same for any path that is not a page (an old page that no
longer exists, a mistyped address): GitHub Pages serves it for every miss.
"""
import html
import os
import sys

OLD_PREFIX = '/spieli/'
NEW_BASE = 'https://spieli.eu/docs/'

PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>spieli docs have moved</title>
<link rel="canonical" href="{url}">
<meta http-equiv="refresh" content="0; url={url}">
<script>location.replace({target} + location.search + location.hash);</script>
</head>
<body>
<p>The spieli docs have moved to <a href="{url}">{url}</a>.</p>
</body>
</html>
"""

# For a miss, the target is computed from the requested path: /spieli/<path> to
# spieli.eu/docs/<path>. Anything outside /spieli/ goes to the docs start page.
NOT_FOUND = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>spieli docs have moved</title>
<meta http-equiv="refresh" content="0; url={base}">
<script>
  var p = location.pathname;
  var rest = p.indexOf({prefix}) === 0 ? p.slice({prefix_len}) : '';
  location.replace({base_js} + rest + location.search + location.hash);
</script>
</head>
<body>
<p>The spieli docs have moved to <a href="{base}">{base}</a>.</p>
</body>
</html>
"""


def js(value):
    """A JavaScript string literal, safe inside a script element."""
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('<', '\\x3c') + '"'


def main(site, out):
    pages = 0
    for root, _dirs, files in os.walk(site):
        if 'index.html' not in files:
            continue
        rel = os.path.relpath(root, site).replace(os.sep, '/')
        path = '' if rel == '.' else rel + '/'
        url = NEW_BASE + path
        target_dir = os.path.join(out, rel)
        os.makedirs(target_dir, exist_ok=True)
        with open(os.path.join(target_dir, 'index.html'), 'w', encoding='utf-8') as f:
            f.write(PAGE.format(url=html.escape(url, quote=True), target=js(url)))
        pages += 1
    with open(os.path.join(out, '404.html'), 'w', encoding='utf-8') as f:
        f.write(NOT_FOUND.format(base=html.escape(NEW_BASE, quote=True), base_js=js(NEW_BASE),
                                 prefix=js(OLD_PREFIX), prefix_len=len(OLD_PREFIX)))
    if pages == 0:
        sys.exit(f'no pages found in {site}: run mkdocs build first')
    print(f'{pages} redirect pages and 404.html written to {out}')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
