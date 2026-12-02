# spieli's website

Two sites in one image (`oci/site/`), built by `.github/workflows/site.yml` and run on the
VPS from `deploy/site/`:

- **spieli.eu**: the landing page, `landing.html`.
- **docs.spieli.eu**: the MkDocs build of `docs/` in spieli's pixel look (`docs-theme/`,
  set as `custom_dir` in `mkdocs.yml`), with `docs-start.html` as its start page in place of
  MkDocs' own `index.html`. `docs/index.md` still builds, for search and for plain `mkdocs serve`.

`build.py <out>` turns `landing.html` and `docs-start.html` into the two pages: it inlines
`sprites.svg.part` (sprites taken from `marketing/poster/poster.html`) and copies the pin and
the fonts from `docs-theme/assets/spieli/`, the only copy of each in the repo.

Both pages pick their language like the app (`?lang=`, then the browser language, else
English; de, en, sk), and turn to night by the visitor's clock (`?night=1|0` forces it).

Mermaid is not committed: the image build fetches it from npm, pinned by checksum
(`MERMAID_VERSION` and `MERMAID_SHA256` in `oci/site/Dockerfile`). Material would otherwise
load it from unpkg.com.

Preview locally:

    python3 web/build.py /tmp/web && python3 -m http.server -d /tmp/web/landing
    mkdocs serve        # the docs, without the start page and without Mermaid
