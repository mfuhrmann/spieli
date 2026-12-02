# The website: spieli.eu and these docs

spieli.eu is the project's front door: a landing page in the poster's pixel look that sends
visitors on to the map at [spieli.app](https://spieli.app). These docs are served under
spieli.eu/docs/ from the same place. Both come from one nginx image, `spieli-site`, which is
not part of spieli releases.

| What | Where |
|---|---|
| Landing page | `web/landing.html` |
| Docs start page (replaces MkDocs' `index.html` in the image) | `web/docs-start.html` |
| Docs theme: header, footer, colours, fonts, word mark | `web/docs-theme/` (`custom_dir` in `mkdocs.yml`) |
| Sprites shared by both pages, taken from the poster | `web/sprites.svg.part` |
| Builds the two pages | `web/build.py` |
| Image | `oci/site/Dockerfile`, `oci/site/site.conf.template` |
| CI: build on every pull request, push `:latest` on every merge to `main` | `.github/workflows/site.yml` |
| Running it | `deploy/site/` (compose file and Traefik routes) |

## Changing a page

Edit `web/landing.html` or `web/docs-start.html` and preview:

```bash
python3 web/build.py /tmp/web
python3 -m http.server -d /tmp/web/landing      # the docs start page links into /docs/
```

Both pages are translated (de, en, sk) in the dictionary `T` at the bottom of each file and
pick their language like the app. The docs themselves stay English. Both turn to night by the
visitor's clock; `?night=1` and `?night=0` force it.

## The server row

The landing page's "many small servers" section shows the regions the hub actually has. It
reads `/federation/registry.json` and `/federation/status.json`, which the site's own nginx
fetches from the hub (`HUB_URL`, default `https://spieli.app`: its `registry.json` and
`federation-status.json`) and caches for a minute. So a new region appears on spieli.eu as
soon as it is in the hub's registry, and the visitor's browser never leaves spieli.eu.

- **Name** and **colour**: from the registry entry, the colour by the entry's position, so a
  region keeps its colour when others are added after it.
- **Link**: the entry's `site`, or the API's origin when the API sits at `/api`; `"site": false`
  for a region without its own map (see [`registry.json`](../reference/registry-json.md#entry-fields)).
- **Pin on the phone**: the centre of the region's `bbox` in the hub's status file, spread out a
  little so distant members do not squeeze the rest into a corner.
- **Lights**: green when the hub's last poll reached it, amber while it imports, red when it
  did not answer; the hover text gives the playground count.

`SNAPSHOT` in `landing.html` is shown until the live list arrives, and instead of it when the
hub cannot be reached. Refresh it when regions are added, so the first paint is close to the
real list; nothing breaks when it is out of date.

For the static preview above, put a copy of the two files into `/tmp/web/landing/federation/`
(`registry.json`, and `federation-status.json` saved as `status.json`), or leave them out to see
the snapshot.

`mkdocs serve` shows the docs in the theme, but without the start page and without Mermaid
diagrams. Mermaid is fetched by the image build, pinned by checksum, and served from
spieli.eu, so a reader's browser never contacts unpkg.com.

## Deploying

A merge to `main` that touches `docs/`, `mkdocs.yml`, `web/` or `oci/site/` publishes
`ghcr.io/mfuhrmann/spieli-site:latest`. On the VPS:

```bash
cd ~/spieli-site && docker compose pull && docker compose up -d
```

The old docs address, mfuhrmann.github.io/spieli/, is kept alive by `.github/workflows/docs.yml`:
on every merge it publishes one redirect page per docs page to GitHub Pages
(`tools/build-docs-redirects.py`), each sending the reader to the same page under
spieli.eu/docs/ with its anchor, plus a `404.html` that does the same for any other path.

spieli.eu answers only what is on the landing page. Old map links (`spieli.eu/#…`,
`spieli.eu/fulda`) are deliberately not forwarded to spieli.app.
