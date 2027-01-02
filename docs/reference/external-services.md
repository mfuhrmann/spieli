# External Services

Every third-party service spieli uses, who contacts it, and how to change that. Why it is built this way: [Privacy by design](../concepts/privacy.md). The settings: [Basemap and external services](../ops/basemap-and-services.md).

In a default deployment the visitor's browser contacts only this instance; the instance fetches the rest server-side, through a cache, without the visitor's address. Only two services are reached by the browser directly, and only in specific situations.

## Contacted by the browser directly

| Service | Host | When | Why it is not proxied | Switch off |
|---|---|---|---|---|
| [Panoramax](https://panoramax.xyz) viewer | `api.panoramax.xyz` | Only for a 360° photo the visitor opened, until they close it ([#1098](https://github.com/mfuhrmann/spieli/issues/1098)). Thumbnails and the photos themselves are proxied (below) | The viewer is a whole application that must not run on this origin. It sets an analytics cookie of its own, which is why it waits for a click: [Privacy by design → What still leaves](../concepts/privacy.md#what-still-leaves-and-when) | — |
| [OpenStreetMap notes](https://wiki.openstreetmap.org/wiki/Notes) and login | `api.openstreetmap.org` (`OSM_NOTES_URL`), `www.openstreetmap.org` (OAuth login and token) | A hint, only on Send: the login popup (the first time in a tab), the token exchange, the note. Revoking the token when the visitor logs out | The note is sent with the visitor's own OSM account ([#1151](https://github.com/mfuhrmann/spieli/issues/1151)); a proxy would put every visitor's token through this server and gain nothing | `OSM_NOTES_URL=false`, or leave `OSM_OAUTH_CLIENT_ID` unset |

Both are named in the generated Content Security Policy and on the generated privacy page.

## Fetched server-side (proxied)

Served to the browser from same-origin paths, cached on this instance. Opting a service out makes the browser contact its host directly; the generated CSP and privacy page then name it ([Security → nginx security headers](../ops/security.md#nginx-security-headers)).

| Service | Host | Used for | Same-origin path | Opt out with |
|---|---|---|---|---|
| Background map ([OpenFreeMap](https://openfreemap.org) / [OpenMapTiles](https://www.openmaptiles.org) by default) | `BASEMAP_UPSTREAM`, default `tiles.openfreemap.org` | Tiles, sprites, style | `/basemap/` | `BASEMAP_URL` / `BASEMAP_STYLE_URL` pointing at a third party (needs `BASEMAP_ATTRIBUTION`) |
| [Nominatim](https://nominatim.openstreetmap.org) | `nominatim.openstreetmap.org` | Place search; region names for URLs like `/fulda` | `/ext/nominatim/` | `PROXY_NOMINATIM=false` |
| [Wikimedia Commons](https://commons.wikimedia.org) | `commons.wikimedia.org` (API), `upload.wikimedia.org`, `thumb.wikimedia.org` (files) | Playground photo gallery; device and pitch illustrations | `/ext/commons/`, `/ext/wikimedia/<host>/` | `PROXY_COMMONS=false` |
| [OpenStreetMap wiki](https://wiki.openstreetmap.org) | `wiki.openstreetmap.org` | 14 device illustrations that exist only there | `/ext/wikimedia/<host>/` | `PROXY_COMMONS=false` |
| [Panoramax](https://panoramax.xyz) | `api.panoramax.xyz`, then the host of the instance holding the photo (mostly `panoramax.mapcomplete.org` or `panoramax.openstreetmap.fr`) | Street-level photo thumbnails (`thumb.jpg`) and the opened photo (`sd.jpg`) | `/ext/panoramax/` | — (no opt-out, see below) |
| [Mangrove.reviews](https://mangrove.reviews) | `api.mangrove.reviews` | Reading and submitting reviews. Proxied (default): read on selecting a playground, for the rating under its name. With the proxy off: only once the reviews section is opened | `/ext/mangrove/` | `PROXY_MANGROVE=false` |

### Panoramax images follow a redirect server-side

The image endpoint answers `308` with a `Location` on a per-instance derivative host, and which host that is belongs to the Panoramax federation, not to us. nginx does not follow redirects on its own, but it can intercept one: `proxy_intercept_errors` hands the `308` to a named location that proxies to the `Location` target, after checking that it looks like a derivative image (https, a DNS name, a path ending in `.jpg`). Some instances redirect once more (`panoramax.ign.fr` to its object storage), so a second hop is followed the same way; a third is not. A redirect is never cached, and all locations share one cache key, so a cached image costs no upstream request ([#863](https://github.com/mfuhrmann/spieli/issues/863)).

An image is kept for **one day** on the server and one day in the browser, and never served stale: the URL names the photo, not its revision, so a photo that was removed or blurred again on Panoramax would otherwise stay visible here ([#1179](https://github.com/mfuhrmann/spieli/issues/1179)). It is gone after two days at most. To drop it at once, clear the server's cache: `docker compose exec app sh -c 'rm -rf /var/cache/nginx/ext/*'`.

There is no `PROXY_PANORAMAX` opt-out. Going direct would put the browser on the derivative host, which nobody can list in advance, so a Content Security Policy for that path could only be correct with an `https:` wildcard.

What every proxy guarantees: no access log, no cookie, referrer, browser language or forwarded address on the outbound request, and no fallback to a direct connection when the upstream fails. The upstream's certificate is verified, and response headers that would act on your whole domain (such as HSTS) or send the browser elsewhere are dropped. Nominatim requests are limited to one per second, as its usage policy requires; cached answers are not counted. Details: [Privacy by design](../concepts/privacy.md) and [Basemap and external services → External-service proxies](../ops/basemap-and-services.md#external-service-proxies).

Serving the illustrations through this instance makes the operator their distributor, so the CC attribution is shown under each one where the wiki provides it; the OSM wiki provides none for its 14 files.

## Contacted only by the server

| Service | Purpose |
|---|---|
| [Geofabrik](https://download.geofabrik.de) | OSM extracts (`PBF_URL`), downloaded by the importer |
| [Nominatim](https://nominatim.openstreetmap.org) | The importer looks up the region's bounding box once per import, unless `OSM_BBOX` is set |

## Linked, not embedded

Reached only when the visitor clicks a link; nothing is transferred before that.

| Service | Purpose |
|---|---|
| [MapComplete](https://mapcomplete.org) | Contribute photos and equipment |
| [Wikidata](https://wikidata.org) | Operator entity linking |
| [OpenStreetMap](https://www.openstreetmap.org) | Source data, editing, directions |

## Stored in the browser

A key pair for signing reviews is created in `localStorage` on the visitor's first review, not before. Everything spieli keeps in the browser: [Privacy by design → What stays in your browser](../concepts/privacy.md#what-stays-in-your-browser).
