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
| Image | `oci/site/Dockerfile`, `oci/site/nginx.conf` |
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

`mkdocs serve` shows the docs in the theme, but without the start page and without Mermaid
diagrams. Mermaid is fetched by the image build, pinned by checksum, and served from
spieli.eu, so a reader's browser never contacts unpkg.com.

## Deploying

A merge to `main` that touches `docs/`, `mkdocs.yml`, `web/` or `oci/site/` publishes
`ghcr.io/mfuhrmann/spieli-site:latest`. On the VPS:

```bash
cd ~/spieli-site && docker compose pull && docker compose up -d
```

spieli.eu answers only what is on the landing page. Old map links (`spieli.eu/#…`,
`spieli.eu/fulda`) are deliberately not forwarded to spieli.app.
