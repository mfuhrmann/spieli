#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 spieli contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fail if the frontend contacts a third-party host the privacy page never names.

The Datenschutzerklärung is a legal document that goes stale silently. Adding a
`fetch()` to a new service is a one-line change in a component; noticing that it
also created an undisclosed third-country transfer is not. This turns that from
something a reviewer has to remember into a build failure.

The rule is one-directional: every host the frontend can contact must appear in
the shipped privacy page. That page is part template and part generated — the
basemap row and the external-service rows are emitted by
`oci/app/docker-entrypoint.sh` and depend on the operator's config — so both
files count as disclosure. The page may name MORE than this finds.

A host being proxied by default is NOT an exemption. `PROXY_*=false` sends the
browser straight to it, and the generated page grows the matching row, so the
row's text still has to exist somewhere in the repo for this check to find.

Hosts reached only by a link the visitor clicks are exempt, because nothing is
transferred until they choose to go there. That list is explicit rather than
inferred: classifying a host as link-only is a privacy judgement and belongs
somewhere a reviewer can see it.

Known limitation: this finds hosts written as literals in the source. A host
that only exists at runtime — because the URL arrives in an API response or an
OSM tag — cannot be found this way, so those are listed explicitly in
RUNTIME_DERIVED below and asserted the same way.

Usage:
    tools/check-privacy-disclosure.py
"""
import os
import re
import sys

SRC_DIR = 'app/src'
TEMPLATE = 'oci/app/datenschutz.template.html'
# The privacy page's service rows are generated here, conditional on which
# proxies are enabled, so this file is the other half of the disclosure.
ENTRYPOINT = 'oci/app/docker-entrypoint.sh'
DOCS = 'docs/reference/external-services.md'

# Reached only when the visitor clicks. No request is made until they do, so
# these need no disclosure — but the classification is a decision, so it is
# written down rather than guessed at.
LINK_ONLY = {
    'mapcomplete.org',
    'www.wikidata.org',
    'wikidata.org',
    # www.openstreetmap.org is NOT here since #1151: the browser fetches the
    # OAuth token from it when a visitor logs in to send a hint.
    'openstreetmap.org',
    'de.wikipedia.org',
    'en.wikipedia.org',
    'www.mapillary.com',
    'github.com',
    'hosted.weblate.org',
    'spieli.eu',              # the docs (spieli.eu/docs/), linked from the hub's troubleshooting hints
    'openfreemap.org',        # attribution link only; tiles are server-side
    'www.openmaptiles.org',   # attribution link only
    'mangrove.reviews',       # the human-facing site; the API host is disclosed
    'panoramax.xyz',          # ditto
    'nominatim.openstreetmap.org.evil.com',
    'realfavicongenerator.net',
    'purl.org',
    'www.w3.org',
    'opendatacommons.org',
    'osmfoundation.org',      # privacy-policy link in the hint form (#1000)
}

# Placeholder and fixture hosts that only appear in tests or config examples.
IGNORE_SUFFIXES = ('.example', '.example.com', '.example.org', '.invalid', '.test')
IGNORE_EXACT = {'example.com', 'example.org', 'a.example', 'wikimedia.org.evil.com'}

# Contacted at runtime from data rather than from a literal in the source, so
# the scan below cannot see them. Each entry needs a reason.
# wiki.openstreetmap.org was in LINK_ONLY until #862, which was wrong: 14
# equipment illustrations exist only on the OSM wiki, and the frontend reached
# them through an <img> onerror fallback. It is an image host, not just a link,
# whenever the Commons proxy is disabled.
RUNTIME_DERIVED = {
    # Image URLs come from the Commons API response and from OSM `image` tags,
    # so the host never appears as a literal outside tests.
    'upload.wikimedia.org': 'image URLs returned by the Commons API / OSM tags',
    # Wikimedia serves thumbnails from a different host than originals, and
    # which one is their business — the imageinfo API returns thumbnails here.
    # Found the hard way: a rewrite that assumed one host sent every thumbnail
    # straight to Wikimedia while appearing to work.
    'thumb.wikimedia.org': 'thumbnail URLs returned by the Commons API',
    # Resolved at build time into equipmentImages.generated.json rather than
    # written as a literal, so the host appears in no source file.
    'wiki.openstreetmap.org': 'equipment illustrations that exist only on the OSM wiki',
}

HOST_RE = re.compile(r'https?://([A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,})')


def source_files():
    for root, _dirs, files in os.walk(SRC_DIR):
        for name in files:
            if name.endswith('.test.js'):
                continue
            if name.endswith(('.js', '.svelte')):
                yield os.path.join(root, name)


def main():
    found = {}
    for path in source_files():
        with open(path, encoding='utf-8') as fh:
            text = fh.read()
        for host in HOST_RE.findall(text):
            found.setdefault(host, set()).add(path)

    def ignored(host):
        return (host in IGNORE_EXACT
                or host in LINK_ONLY
                or host.endswith(IGNORE_SUFFIXES))

    must_disclose = {h: sorted(p) for h, p in found.items() if not ignored(h)}
    for host, why in RUNTIME_DERIVED.items():
        must_disclose.setdefault(host, [f'(runtime: {why})'])

    with open(TEMPLATE, encoding='utf-8') as fh:
        template = fh.read()
    # Only the generated HTML is disclosure. Scanning the whole entrypoint
    # would let a passing mention in a shell COMMENT satisfy the check —
    # verified: deleting a host from its table row still passed, because the
    # host was named in a comment a few lines above.
    with open(ENTRYPOINT, encoding='utf-8') as fh:
        template += ''.join(line for line in fh
                            if '<td>' in line or '<p>' in line or '<code>' in line)
    with open(DOCS, encoding='utf-8') as fh:
        docs = fh.read()

    missing_template = sorted(h for h in must_disclose if h not in template)
    missing_docs = sorted(h for h in must_disclose if h not in docs)

    if missing_template or missing_docs:
        print('ERROR: the frontend contacts hosts that are not disclosed.',
              file=sys.stderr)
        for host in sorted(set(missing_template) | set(missing_docs)):
            where = []
            if host in missing_template:
                where.append(f'{TEMPLATE} / {ENTRYPOINT}')
            if host in missing_docs:
                where.append(DOCS)
            print(f'    {host}', file=sys.stderr)
            print(f'        referenced by: {", ".join(must_disclose[host])}',
                  file=sys.stderr)
            print(f'        missing from:  {", ".join(where)}', file=sys.stderr)
        print('\n  Add it to both, or — if the visitor only reaches it by '
              'clicking a link — add it to LINK_ONLY in this script with a '
              'one-line reason.', file=sys.stderr)
        return 1

    print(f'  ok  {len(must_disclose)} contacted host(s) disclosed: '
          + ', '.join(sorted(must_disclose)))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
