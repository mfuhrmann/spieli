# spieli's website: the spieli.eu landing page and, under /docs/, the documentation.
# Build context must be the repo root (needs docs/, mkdocs.yml and web/).

# ── Stage 1: Build ────────────────────────────────────────────────────────────
FROM python:3.13-alpine AS builder
WORKDIR /build

COPY docs/requirements.txt docs/requirements.txt
RUN pip install --no-cache-dir -r docs/requirements.txt

# Mermaid, served from our own origin instead of unpkg.com (see web/docs-theme/main.html).
# Pinned by checksum: bump MERMAID_VERSION and MERMAID_SHA256 together.
ARG MERMAID_VERSION=11.17.2
ARG MERMAID_SHA256=6ad2f42c3fc26bbf9e45cbb6d11898972573ea52b33a5f4ff51952899f950ffd
RUN wget -q -O /tmp/mermaid.tgz "https://registry.npmjs.org/mermaid/-/mermaid-${MERMAID_VERSION}.tgz" \
 && echo "${MERMAID_SHA256}  /tmp/mermaid.tgz" | sha256sum -c - \
 && tar -xzf /tmp/mermaid.tgz -C /tmp package/dist/mermaid.min.js

COPY mkdocs.yml ./
COPY docs/ docs/
COPY web/ web/
COPY app/public/favicon.ico app/public/favicon.ico
COPY app/public/icons/ app/public/icons/
RUN cp /tmp/package/dist/mermaid.min.js web/docs-theme/assets/spieli/mermaid.min.js \
 && mkdocs build --strict --site-dir /out/site/docs \
 && python3 web/build.py /out/web \
 && cp -r /out/web/landing/. /out/site/ \
 && cp -r /out/web/docs-start/. /out/site/docs/

# ── Stage 2: Serve ────────────────────────────────────────────────────────────
FROM nginx:alpine

# The hub the landing page's server row asks (#1112); the resolver comes from the container's
# /etc/resolv.conf, filled in by the image's 15-local-resolvers.envsh.
ENV HUB_URL=https://spieli.app \
    NGINX_ENTRYPOINT_LOCAL_RESOLVERS=1
RUN rm -f /etc/nginx/conf.d/default.conf
COPY oci/site/site.conf.template /etc/nginx/templates/default.conf.template
COPY --from=builder /out/site  /usr/share/nginx/site
