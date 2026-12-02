# spieli website deployment

`compose.yml` runs the `spieli-site` image (landing page on spieli.eu, docs on docs.spieli.eu);
`traefik-site.yml` routes both hosts to it. Sources: `web/` (pages and docs theme), `docs/`,
`oci/site/` (Dockerfile, nginx). See `web/README.md`.
