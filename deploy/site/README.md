# spieli website deployment

`compose.yml` runs the `spieli-site` image (landing page on spieli.eu, docs under
spieli.eu/docs/); `traefik-site.yml` routes spieli.eu to it. Sources: `web/` (pages and docs theme), `docs/`,
`oci/site/` (Dockerfile, nginx). See `web/README.md`.
