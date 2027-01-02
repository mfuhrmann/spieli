# CLAUDE.md

Guidance for AI coding assistants working in this repository (Claude Code, Cursor, GitHub Copilot, etc.).
For Copilot users: open this file manually — `.github/copilot-instructions.md` points here.

## What this project is

spieli is an interactive web map for exploring playgrounds based on OpenStreetMap data. It is deployable per-region (e.g. Fulda) by setting environment variables. The UI is fully internationalised via svelte-i18n. **A locale file in `locales/` is not live until it is registered** in `app/src/lib/i18n.js` *and* listed in `SUPPORTED` there — `de`, `en`, `sk`, `sv` and `es` today; the other locale files are unreachable at runtime, silently (#814). `app/src/lib/i18n.test.js` enforces that pairing and requires every locale file, registered or not, to parse under `intl-messageformat` (#751), so a broken string fails the Weblate PR that brings it in. Separately, de, en, fr and es include complete device name translations. `name_de` in `objPlaygroundEquipment.js` is the last fallback: a missing device name falls back to English first (`fallbackLocale: 'en'`), and `name_de` shows only when English lacks the key too.

**Locale file ownership** — new UI strings go into `locales/en.json` (Weblate's source template) plus `locales/de.json`, in the same commit. **Never edit any other locale file by hand**; they belong to Weblate translators, and editing them directly breaks Weblate's rebase onto `main`. The `i18n Guard` CI job enforces this. See [`docs/contributing/translations.md`](docs/contributing/translations.md).

## Git workflow

- **Never push directly to `main`.** All changes go through a feature branch and a pull request.
- **Never push directly to the canonical upstream.** Fork the repo, work on your fork, open a PR against `mfuhrmann/spieli`.
- Branch naming: `<type>/<issue-number>-<short-description>` (e.g. `feat/130-equipment-map-layer`).
- Use **Conventional Commits**: `<type>[optional scope]: <description>`. Types: `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `chore`, `ci`, `build`, `revert`.
- Always create a GitHub issue first, then a branch, then make code changes.
- **Always branch from `main`** unless explicitly building on another in-flight branch.
- **`main` always carries an `-rc` version** in `package.json` (e.g. `0.1.7-rc`).

### Release procedure

1. Bump `app/package.json` version: remove `-rc` (e.g. `0.1.7-rc` → `0.1.7`). Commit: `chore: release v0.1.7`.
2. Update `TAG=` in the `install` block in `docs/getting-started/quick-start.md` to the new tag. Commit together with step 1 or separately.
3. Tag: `git tag v0.1.7 && git push origin v0.1.7`. CI publishes `:latest`, `:0.1.7`, `:0.1` images, creates a GitHub release, and uploads `install.sh` + `install.sh.sha256` as release assets.
4. Advance `main`: bump to next `-rc` (e.g. `0.1.8-rc`). Commit: `chore: bump version to 0.1.8-rc`.

**PR labels for release notes** — label PRs before merging so the auto-generated release notes show the correct upgrade action:
- `requires-schema-update` — `api.sql` changed; operators must run `API_ONLY=1` after upgrading.
- `requires-reimport` — data model changed; operators must run a full re-import.
- `requires-env-update` — new or removed env var in `.env`; operators must update their `.env` before starting.
- `requires-compose-update` — `compose.yml` changed structurally (new service, renamed service, removed volume); operators must re-run `install.sh` or update manually.

**Versioning rule** — breaking = "pull + restart is NOT sufficient":
- Any merged PR carries a breaking label → next release bumps **minor** (e.g. `0.4.x` → `0.5.0`).
- No breaking labels → **patch** bump (e.g. `0.5.0` → `0.5.1`).

## Development commands

All common operations are via `make`. Run `make help` to list all targets.

```bash
make install      # install all deps (root + app/)
make dev          # Vite dev server at http://localhost:5173 (hot-reload; set `apiBaseUrl` for data, see below)
make build        # production build → app/dist/
make serve        # preview production build locally
make test         # unit tests + Playwright E2E tests
make test-unit    # unit tests only (app/src/lib/*.test.js + app/src/stores/*.test.js)
make lan-url      # print LAN IP for mobile testing

make basemap-assets   # regenerate the vendored basemap style + macro world outline
make equipment-images # re-resolve the equipment illustrations' File: names
make app-icons        # regenerate the maskable app icons from app/public/icons/icon-512.png
make holiday-states   # re-extract opening_hours state codes/names (after bumping opening_hours)
make poster           # render the printable poster (marketing/poster/) to PDF + PNG, de/en/sk
make card             # render the printable info card (marketing/card/) to PDF + PNG, de/en/sk
make shirt            # render the DTF shirt print uploads (marketing/shirt/); FRAME=1 adds mock-up frames
```

## Docker Compose stack

The user tests on port 8080 (Docker). Always run `make docker-build` after frontend changes.

```bash
cp .env.example .env   # set OSM_RELATION_ID and PBF_URL
make up                # start db + PostgREST + nginx/app
make import            # download PBF and import OSM data (required once before app has data)
make docker-build      # rebuild and restart only the app container — required to see changes
make db-apply          # apply importer/api.sql to running DB and reload PostgREST
make seed-load         # load 4-playground fixture (Fulda) for dev without a full import
make seed-extract      # regenerate dev/seed/seed.sql from running DB (maintainers only)
make db-shell          # psql shell in the running DB container
make installer         # run the interactive production installer
make down              # stop all containers
```

Docs:
```bash
make docs-install  # set up Python venv + MkDocs dependencies
make docs-serve    # MkDocs live-reload server at http://localhost:8000
make docs-build    # build static docs → site/
make docs-clean    # remove site/ and .venv
```

**Docker build cache pitfall**: `make docker-build` uses Docker's layer cache. If source file changes aren't picked up (all steps say `---> Using cache`), force a full rebuild:
```bash
docker compose build --no-cache app && docker compose up -d app
```
This happens because Docker sometimes fails to detect that `app/` files changed. Symptom: code changes have no effect despite a successful `make docker-build`.

**Local dev note**: there is no Overpass fallback any more (#1157). With `apiBaseUrl` empty in `app/public/config.js`, `make dev` shows the map but no playgrounds. For data without a database, point `apiBaseUrl` at a live data node (they allow cross-origin reads), e.g. `https://hessen.spieli.osm-fulda.de/api`, and do not commit it; or use the Docker stack with `make seed-load`.

## Architecture

```
Browser ──► nginx ──► Vite-built static assets (app/dist/)
                  └──► /api/ ──► PostgREST ──► PostgreSQL/PostGIS
```

- **Frontend**: Svelte 5 + Vite 8, OpenLayers for the map, Tailwind CSS + Bootstrap + shadcn-inspired primitives for UI. One palette and one self-hosted typeface (Nunito) in `src/styles/app.css` (#1081) — no colour literals in components; see the frontend guide's *Style system*
- **PostgREST**: auto-generates REST API from the `api` schema. All DB functions are in `importer/api.sql`.
- **nginx** (`oci/app/`): serves the build, proxies `/api/`, writes `app/public/config.js` at startup from env vars
- **osm2pgsql**: imports OSM PBF data in default pgsql mode (`--slim --drop --hstore`); creates `planet_osm_*` tables; schema bootstrap in `db/init.sql`
- **osmium-tool**: bbox clip + tag filter before osm2pgsql (reduces ~300 MB → ~5 MB per region). The clip is `--strategy=simple` on a padded box, and the importer deletes the outer 0.05° again after osm2pgsql, where `simple` truncates objects (#1129): same data as `smart` for everything spieli reads, at about 2.2 instead of 4 GB RAM

## App modes

`app/src/main.js` mounts either `StandaloneApp` or `HubApp` based on `appMode` in config:

- **`standalone`** (default): single-region map. Fetches playgrounds for a configured OSM relation.
- **`hub`**: federation mode — loads a `registry.json` listing multiple PostgREST backends, merges their playgrounds onto one shared map, shows an `InstancePanel` with backend status.

To test Hub mode locally: set `appMode: 'hub'` in `app/public/config.js`, run `make docker-build`. A local `registry.json` at `app/public/registry.json` points to `/api` for testing.

## Runtime configuration

`app/public/config.js` is the config bridge — sets `window.APP_CONFIG`. In Docker, `oci/app/docker-entrypoint.sh` overwrites it from env vars at startup. `app/src/lib/config.js` reads `window.APP_CONFIG` and exports named constants.

### Basemap delivery

Same-origin by default; nothing to switch on. The entrypoint generates two nginx files:

- `/etc/nginx/basemap-location.conf` — the `^~ /basemap/` prefix location (`^~` is load-bearing: regex locations are matched *before* plain prefixes, so without it the `~* \.png$` static block claims every sprite and raster tile) plus the `@basemap_upstream` named location that proxies and caches.
- `/etc/nginx/conf.d/09-basemap-cache.conf` — `proxy_cache_path` and the maps driving `Accept-Encoding` and the visitor-facing `Cache-Control`.

Those maps are keyed on `$request_uri` and `$status`, never `$upstream_status` or `$upstream_http_*`: those are **empty on a cache hit**, so a map keyed on them falls to its default on every hit.

| Env var | Role |
|---|---|
| `BASEMAP_UPSTREAM` | Origin the cache fetches from (default `https://tiles.openfreemap.org`). Origin only — a path is refused at startup, because `proxy_pass` with a URI-bearing variable *replaces* the request URI instead of prefixing it. |
| `BASEMAP_COVERAGE_BBOX` | Where the basemap has *detailed* data. A regional tileset renders global context at low zoom but answers 204 outside its extract above ~z7, and an empty tile is indistinguishable from an empty map — this is what lets the app say so. Rule and parsing in `app/src/lib/basemapCoverage.js`, unit-tested; `Map.svelte` only feeds it view state. |
| `BASEMAP_CACHE_MAX_SIZE` / `_KEYS_ZONE` / `_INACTIVE` | Cache sizing. Validated, not sanitised: `4.5g` is rejected rather than silently becoming `45g`. |
| `BASEMAP_STYLE_URL` / `BASEMAP_URL` | Opt *out* to a third-party provider. Requires `BASEMAP_ATTRIBUTION`, and is refused alongside `BASEMAP_PROXY` when the style is not same-origin. |

The proxying half is only generated when the effective style routes the browser through `/basemap/`; otherwise `/basemap/` serves vendored files from disk and no cache zone is allocated.

**Shared cache (multi-stack hosts only)** — `deploy/basemap-cache/` is one nginx cache per *host*, which every stack points `BASEMAP_UPSTREAM` at, joined via `compose.override.basemap-cache.yml`. The browser never touches it: it talks to its own stack, which fetches through the cache server-side, so there is no Traefik router, CORS exception or CSP allowance involved. One rewrite is load-bearing — the shared cache must rewrite the TileJSON's absolute upstream URLs to the relative `/basemap/` path, because each stack's own `sub_filter` looks for *its* upstream (now the cache, not the provider) and would otherwise find nothing and hand the browser the provider's URLs. The map renders identically either way, so CI asserts it. See [`docs/ops/shared-basemap-cache.md`](docs/ops/shared-basemap-cache.md).

`make basemap-style` builds **both** style variants from a single upstream fetch — `style.json` (upstream URLs, for `make dev`, which has no nginx) and `style.local.json` (all assets under `/basemap/`, what the container serves). `make basemap-fonts` vendors the webfonts and fails if the style asks for a weight it did not vendor, because that failure is otherwise invisible: a system-font fallback plus an upstream request on every page load.

### External-service delivery (`/ext/`)

Same-origin by default, like the basemap. `docker-entrypoint.sh` generates `/etc/nginx/ext-locations.conf` (the prefix/regex locations) and `/etc/nginx/conf.d/11-ext-cache.conf` (the shared `ext` cache zone, the `limit_req_zone`, and an internal loopback server on `127.0.0.1:8091`).

| Path | Upstream | Notes |
|---|---|---|
| `/ext/nominatim/` | `nominatim.openstreetmap.org` | `search`/`lookup`/`reverse` only. Proxies to the **loopback server**, which carries the rate limiter |
| `/ext/commons/` | `commons.wikimedia.org` | `/w/api.php` only |
| `/ext/wikimedia/<host>/<path>` | any `*.wikimedia.org` | Image bytes. A **regex** location, so its include must stay above the `~* \.(js|css|png…)$` static block |
| `/ext/mangrove/` | `api.mangrove.reviews` | `reviews` (GET) and `submit/<jwt>` (**PUT**) |
| `/ext/panoramax/` | `api.panoramax.xyz`, then the derivative host | `api/pictures/<uuid>/thumb.jpg` and `sd.jpg` only. A **regex** location, like `/ext/wikimedia/`. No opt-out (#863) |

Nine things here are load-bearing and were each found the hard way:

- **`access_log off` in every location.** Proxying moves the visitor's request stream onto the operator's disk; logging it is worse than the exposure it replaced. Emitted from `_ext_common` so a call site cannot forget it. Since #988 they are defence in depth: `oci/app/00-no-access-log.conf` sets `access_log off` (and `log_not_found off`) at http level for the whole container — `off` cancels every access_log of that level regardless of include order, so the stock `nginx.conf` needs no patching — and CI asserts that `/` and `/api/` leave no access-log line, with a positive control for the pattern. `error_log` stays, and the privacy page says what it can hold.
- **The rate limiter lives on the loopback server, not the visitor-facing location.** `limit_req` runs in the preaccess phase, *before* the cache lookup, so on the outer location it sheds requests that were already cached — two simultaneous visitors were enough to break search. Only misses reach the loopback hop; a shed request falls back to stale via `proxy_cache_use_stale … http_503`.
- **That loopback server needs a `server_name`.** The limiter is keyed on `$server_name`, and nginx *silently skips* `limit_req` when its key is empty — a limiter that parses and enforces nothing.
- **`set` must come BEFORE `rewrite … break`.** `break` stops the rewrite module, and `set` is one of its directives, so a `set` after it never runs — the `Cache-Control` header then renders empty and none is sent at all.
- **Comments inside the generated blocks must not use backticks.** These are unquoted heredocs, so `` `always` `` is command substitution: the shell tried to run `always`, `set` and `rewrite` as commands and the container died before nginx started.
- **The Wikimedia host is carried in the path, not assumed.** The imageinfo API returns thumbnails on `thumb.wikimedia.org` and originals on `upload.wikimedia.org`; a rewrite pinned to one host sends every thumbnail straight to Wikimedia while appearing to work. `proxiedImageUrl` in `app/src/lib/commons.js` does the rewrite (validate host first, rewrite second) and preserves the `?utm_*` query the API attaches.
- **nginx follows the Panoramax redirect, but only uncached.** The image endpoint answers `308` to a per-instance derivative host. `proxy_intercept_errors` + `error_page 308 = @ext_panoramax_follow` proxies to `$upstream_http_location` (copied into a variable first, shape-checked). The `308` must never be cached: on a hit `$upstream_http_location` is empty and every later request 502s. All locations share one `proxy_cache_key`, so the outer one finds the image a follow location stored and a cached thumbnail costs no upstream request at all. A second hop exists (`@ext_panoramax_follow2`, needed for `panoramax.ign.fr`), and `recursive_error_pages on` for it must sit in the **outer** location: nginx decides there whether the request may take another `error_page`.
- **Panoramax images use `_ext_base`, not `_ext_common`.** The difference is the stale directives: a stale copy can be a photo somebody had removed, so these are kept one day, never stale, and 403/404/410 are cached so they replace the image (#1179).
- **An upstream is not trusted with this origin.** `_ext_base` verifies certificates (#1181), hides headers that act on the whole origin such as HSTS (#1178) and ignores `X-Accel-*` (#1182). The Nominatim loopback server repeats the first and last, because it is the hop that talks to the outside.

**OSM notes are not proxied either** (#1000, #1151): `OSM_NOTES_URL` (default the public API, `false` = off) is posted to by the browser, only on Send, with the visitor's own OSM account — OAuth 2.0 + PKCE as a public client, scope `write_notes`, `OSM_OAUTH_CLIENT_ID` (no default; unset = no hints, MapComplete only). Nothing is sent anonymously any more. The login is a popup to the auth origin (`www.openstreetmap.org` for the public API, else the notes origin) that redirects to `/osm-login.html`, a second Vite entry; **the popup has no `window.opener`** by then, so it hands the code back through `localStorage`, and the token lives in `sessionStorage`. The entrypoint adds notes and auth origin to `connect-src` and a row to the privacy table only when both are set. Flow in `lib/osmLogin.js`, see the frontend guide's *Sending a hint with the visitor's OSM account*.

**The Panoramax viewer is not proxied**: it is an iframe that must not be served from this origin, gated behind a click (#852, only for 360° photos since #1098) and named in `frame-src`. Thumbnails and photos (`thumb.jpg`, `sd.jpg`) are proxied (`/ext/panoramax/`, #863): the endpoint answers 308 to a per-instance derivative host, and nginx intercepts that redirect (`proxy_intercept_errors` + `@ext_panoramax_follow`, never cached, one shared `proxy_cache_key`) instead of relaying it. **Equipment-attribute illustrations are proxied too** (#867): `tools/build-equipment-images.py` follows the `Special:FilePath` redirect chain at build time, and `equipmentAttributes.js` serves the resolved file through `proxiedImageUrl`; CI rejects a constructed `Special:FilePath` URL in `app/src`. So with every proxy on, `img-src` is `'self' data:`; the Wikimedia and OSM-wiki hosts return only with `PROXY_COMMONS=false`, Panoramax never (no opt-out).

Per-service opt-out via `PROXY_NOMINATIM` / `PROXY_COMMONS` / `PROXY_MANGROVE` (default on). Panoramax images have none: going direct would need a CSP naming derivative hosts nobody can list in advance. Opting one out routes the browser directly *and* adds its host to the generated CSP and to the generated privacy-page table — both follow the configuration, neither is hardcoded.

### Web app manifest (#939)

`/manifest.webmanifest` is generated per stack by the entrypoint, like `config.js`: `name` from `APP_NAME` (default `spieli`), a hub- or region-specific `description` in `DEFAULT_LOCALE`, icons from `app/public/icons/` (`any` + `maskable`). Every stack serves it from its own origin, so the hub and each backend install as separate apps. The container cannot use the region's display name — the browser fetches that from Nominatim after load, too late for a file read before installing. nginx gives it `application/manifest+json` and `no-cache`, and serves `/icons/` with a one-day cache via a `^~` prefix location: the stable icon names would otherwise fall into the `\.png$` block and be cached as immutable for a year. `app/public/manifest.webmanifest` is the `make dev` fallback. No service worker: Chromium no longer requires one to install, and offline caching is a separate decision.


**Link preview (#1113)** — messengers and social networks read only `index.html`, so the entrypoint writes `description` and Open Graph tags into it between the `<!-- link-preview` and `<!-- /link-preview -->` markers (the block in `app/index.html` holds the `make dev` values), from the manifest's name and description, before it writes the manifest. `og:image` (the 512 px pin) needs an absolute URL and comes from `SITE_URL`, so it is left out without it. No `og:url`: data nodes point `SITE_URL` at their hub. Per-playground previews would need a server-rendered page — the hash never reaches a crawler.

### Content Security Policy

Generated into `/etc/nginx/csp.conf` and included by `nginx.conf`; not a literal, because hub `connect-src` origins come from an operator-supplied `registry.json`, a remote `API_BASE_URL` is another origin, and a basemap opt-out adds a tile host. Written to a temp file and `mv`d, so it is never read half-written.

Two policies ship together for one release: the old wildcard one **enforced**, and the narrowed one **report-only**. A too-tight CSP fails silently, so the swap waits for a clean observation period. No `report-uri` — it would rebuild the per-visitor trail on the operator's disk. `CSP_CONNECT_EXTRA` / `CSP_IMG_EXTRA` cover origins the generator cannot discover.

**Hosts reach the policy as full origins, scheme and port intact.** There are deliberately two derivations of the same set: `host_of` / `style_asset_hosts` produce bare hosts for the privacy page's service table, and `origin_of` / `style_asset_origins` produce origins for the CSP. A CSP host-source with no port matches only the scheme's default port, and one with no scheme only the document's own scheme, so a policy built from the display list blanks the basemap of a tileserver on `:8443` or one reached over `http`. The `:` missing from one `grep` character class is all it took.

**Region metadata vs UI locale.** `defaultLocale` is the interface language; `regionLang` (default `'de'`) is the language the served OSM data is *named* in, and the two are configured independently. OSM-derived text carries `lang={regionLang}`; interface text inherits `document.documentElement.lang`, which `setupI18n()` writes from the resolved locale. `regionCountry` / `regionState` resolve public holidays in `opening_hours`; every call site takes the derived `openingHoursAddress` export rather than a literal. It is built by `lib/openingHoursAddress.js` (#878): the library matches states by full name, so a code (`he`, `DE-HE`) or a differently-cased name is resolved to the library's name via `holidayStates.generated.json`; an unknown value is dropped with a console warning. The entrypoint's `safe_name` keeps UTF-8 letters for `REGION_STATE` (`safe_code` stripped the umlauts). See [`docs/contributing/frontend-guide.md`](docs/contributing/frontend-guide.md#language-attributes).

## Key frontend architecture

### Stores (`app/src/stores/`)

| Store | Role |
|---|---|
| `selection.js` | Current selection — `{ feature, backendUrl, kind }`, `kind` `'playground'` or `'pitch'` (#934; hub too since #947). `hasSelection` = anything open; `selectedKind`; `selectedOsmId` is playground-only. Readers that only make sense for playgrounds must check `kind`. Opening pushes one history entry (`{spieliPanel: true}`), so back closes the panel (#997); while open, selections replace it, and `clear()` pops it via `history.back()`, so the hash clears asynchronously. AppShell registers its "back to map" via `setBackHandler` |
| `filters.js` | Active filter state (playground filters + `standalonePitches` layer toggle). Two access filters (#1002): `private` ("public only", hides private *and* customers-only) and `hidePrivate` (hides only `access=private/no`, server param `filter_hide_private`); by default every playground is shown, in every mode. Also exports `effectiveFilterStore` — the filters that actually apply, with the three mapping-detail states forced on while mapping detail is off. **Anything that fetches or draws reads `effectiveFilterStore`**; only the controls that edit filters read `filterStore`. |
| `mappingDetail.js` | Whether mapping detail is on (#924). Default `false` — the plain "finder" map. Persisted in `localStorage` (`spieli.mappingDetail`, every access in try/catch); `?detail=1\|0` overrides it for one page load without writing it, and a manual toggle rewrites that parameter in place. Read by Map (tier styles), AppShell (legend), PlaygroundPanel (share link carries `?detail=1` while on). |
| `overlayLayer.js` | Bridge between PlaygroundPanel and Map — carries `{ equipment[], trees[] }` |
| `map.js` | OL map instance reference |
| `playgroundSource.js` | Shared OL VectorSource for the polygon tier. Non-null while Map.svelte is mounted; reset to `null` on teardown. The AppShell deeplink restore hydrates features into it on demand at any zoom — there is no separate "cluster source" store; the cluster `VectorSource` is owned by `StandaloneApp.svelte` and never published, since no widget consumes it externally. |
| `tier.js` | Active zoom-tier — `null` \| `'cluster'` \| `'polygon'` \| `'macro'` (hub). Written by the orchestrators, read by Map for layer visibility |
| `location.js` | User's current GPS position — `{ lat, lon, accuracy } \| null`. Written by LocateButton (manual + auto-locate), read by Map (location marker) and PlaygroundPanel (navigation origin). |
| `basemapCoverage.js` | Whether the view has left the basemap's detailed coverage — `null` (no limit declared) \| `false` \| `true`. Written by `Map.svelte` on moveend, read by `BasemapCoverageNotice`. |
| `urlFraming.js` | Whether an explicit region-URL framing (e.g. `/Lauterbach`) was applied on load — `null` (undecided / no region path) \| `true` (override resolved & framed) \| `false` (region path present but did not resolve). Written by `StandaloneApp`, read by `LocateButton` so auto-locate only suppresses GPS centering when a region framing actually took effect. On `false`, StandaloneApp skips the configured-region fit and leaves the default extent so the current location (if available) takes over. |
| `macroFiltered.js` | Per-backend filtered aggregate for the hub macro tier — `Map<backendUrl, {count, complete, partial, missing}> \| null`. `null` = no filter active (macro stays zero-fetch, rings use cached `get_meta`). Written by `hubOrchestrator` when a filter is active (sums each backend's filtered `get_playground_clusters` buckets), read by `MacroView` to override ring props. |
| `modalOpen.js` | Whether a modal dialog is open (#758) — a counter behind a boolean, so nested dialogs work. Dialogs register with the `use:modal` action on their `role="dialog" aria-modal="true"` element (tied to the element's lifetime): it makes everything outside the dialog `inert`, moves focus in and restores it on close; nested dialogs stack. `modalOpen` lets handlers stand down behind a dialog (Map's Escape). **A new modal must add `use:modal`**, or Tab escapes it onto the page behind |
| `reportMissing.js` | "Missing a playground?" flow (#1000) — `reportStep` `null` \| `'place'` \| `'dupe'` \| `'form'` \| `'mapcomplete'` (only where no hints are offered) \| `'done'`, `reportPlacing` (place/dupe), `reportBusy` (sending: the flow cannot be closed), `startReport()`, `cancelReport(then?)`. An open report owns one history entry (`{spieliReport: true}`), so back closes it (#997 rule); `startReport` waits for an open panel's back to land before pushing, and `cancelReport(then)` runs `then` once the entry is gone. Every entry point only calls `startReport()`; ReportMissingFlow owns the steps. A hint about a known playground (#1073) uses `startHint(target)`: `reportTarget` set, opens at `'form'`, keeps the selection — its history entry sits on top of the panel's, so back returns to the panel. While placing, AppShell hides the top-right controls and Map's click does not select |
| `dataCoverage.js` | Where this map has data — `[{ url, bbox, slug?, name? }] \| null` (WGS84). Written by StandaloneApp (its backend's `get_meta` bbox) and HubApp (every backend with a bbox); read by ReportMissingFlow: outside it, no "no playgrounds here" hint and only MapComplete (no duplicate check is possible there). `null` fails open |
| `installPrompt.js` | The browser's install offer (#939) — the `beforeinstallprompt` event, kept so the Info dialog can show "Install as app"; `null` where the browser never fires it (Safari, Firefox, already installed). `promptInstall()` hands it back to the browser once. |
| `macroCoverage.js` | Macro-tier filter coverage — `{ answered, total, cantFilter[], settling } \| null`. `null` = no filter active. Written by `hubOrchestrator` (tracks how many in-scope backends actually applied the active filter; `cantFilter` lists those that couldn't — no bbox or 404; `settling` is true while the fan-out is still in flight so the banner doesn't flash mid-load). Read by `MacroView` (per-backend `_cantFilter` ring flag) and `MacroCoverageBanner` ("filter covers N of M regions" disclosure). |

### Components

#### Shared (`app/src/components/`)

| Component | Role |
|---|---|
| `Map.svelte` | OL map, all layers, click/hover handlers (incl. selecting pitches on layers marked `selectable`) |
| `AppShell.svelte` | Top-level shell used by both modes: mounts Map, manages deeplink restore. **No keyboard handling** — there is no shortcut infrastructure here to extend. Global `keydown` listeners live in the components that own the thing being dismissed: `LegalContentModal`, `DataContributionModal`, the `CommonsGallery` / `PanoramaxViewer` / `EquipmentList` photo dialogs and the `panel/DataAgeChip` popover (capture phase, so Esc does not also close the panel) and `Map` (Escape closes the hub backend popup — not while a dialog is open), plus `SearchBar`'s own combobox key handling |
| `PitchPanel.svelte` | Detail panel for a selected standalone pitch (#934), same zones and shared `panel/` parts as PlaygroundPanel, in the playground panel's slot (side panel / `embedded` on phones): sport chips with the pin glyphs, surface, lighting, access/fee/booking, opening hours, hoops, wheelchair, operator, photos, Take me there, share (`#P<id>`, in the hub `#<slug>/P<id>`), MapComplete. Shows the region name in the hub. Display rules in `lib/pitchInfo.js` — every fact only when tagged |
| `PlaygroundPanel.svelte` | Detail panel for a selected playground, ordered by the parent's question (#1077): zone A decide (header with access badge, photos, pills (baby, toddler, shade, wheelchair, fenced, dogs), "what kids can do" (highlights, then activities) — or `ContributeInvite` when nothing is known), zone B details ("good to know" list, nearest place per kind, all equipment and reviews collapsed), zone C background (operator, contact, data age, MapComplete). Mapping detail adds `MapperTools` under the header and never reorders. Fetches equipment/trees/POIs; writes `overlayFeaturesStore`. Anything filterable must be visible in it |
| `panel/` | Parts shared by both detail panels (#1077): `PanelHeader`, `PhotoStrip`, `PillRow`, `ActivityRow`, `HighlightsLine`, `MapperTools`, `ContributeInvite`, `ZoneBackground` (+ `DataAgeChip`). `PhotoStrip` renders `CommonsGallery`/`PanoramaxViewer` in their `strip` mode (thumbnails only; Panoramax still click-to-load). Activities and highlights come from `lib/activities.js`, which reads the `activity` / `highlight` fields every catalogue device must declare; shade pill from `lib/shade.js` |
| `EquipmentList.svelte` | Renders device/fitness/pitch/bench lists inside PlaygroundPanel. Who can use a device (`wheelchair`, `walking_disability`, `sitting_disability`, `blind`) comes from `lib/deviceAccessibility.js`, shared with `EquipmentTooltip`; merged rows show it with a count, so one adapted swing among ordinary ones stays visible (#1185). Display only, no filter or badge |
| `POIPanel.svelte` | Nearby POI list (cafés, toilets, etc.) shown inside PlaygroundPanel — the nearest place of each kind, one row each |
| `ReviewsPanel.svelte` | Community reviews for a selected playground (fetch + submit). Reads every Mangrove `q` label a playground may be filed under (spieli's old `osm_playground_<id>`, `playground`, its name) and merges by signature; writes under the shared label (#914). Subject rules in `lib/reviews.js` |
| `PanoramaxViewer.svelte` | Street-level photos for a playground. Shows the **thumbnail** on selection and creates the viewer `<iframe>` only when the visitor activates it (#852) — an iframe gets its own browsing context on the provider's origin, with cookies and its own analytics, so it must not load on plain map use. The iframe carries `referrerpolicy="no-referrer"` and `sandbox="allow-scripts allow-same-origin"`, which is the narrowest set the viewer actually works under (probed: `allow-scripts` alone renders nothing) |
| `PanoramaxPhotoDialog.svelte` | The one Panoramax photo dialog (#1098), opened from `PanoramaxViewer` and from a device photo in `EquipmentList`: the picture itself (`sd.jpg`) contained, dialog sized by the photo; a 2:1 photo (360°, `isPanoramaShape`) goes to the viewer iframe instead, still only after a click (#852) |
| `CommonsGallery.svelte` | Inline Wikimedia Commons photo gallery for a playground (from `wikimedia_commons` / `image` tags); thumbnails → fullscreen lightbox with CC attribution. Fetch + URL-safety logic in `app/src/lib/commons.js` |
| `HoverPreview.svelte` | Floating card on playground hover (desktop only) |
| `EquipmentTooltip.svelte` | Tooltip on equipment/pitch hover |
| `FilterPanel.svelte` | Filter dropdown; also contains "Ebenen" section for layer toggles. The mapping-detail states are **not** here — see `MappingDetailControl` |
| `MappingDetailControl.svelte` | Bar-chart button next to Info/Filter (phones and desktop): mapping-detail on/off switch plus the detailed/basic/no-details filters, whose swatches double as the legend |
| `FilterChips.svelte` | Active-filter chip bar shown below the search bar |
| `SearchBar.svelte` | Nominatim location search |
| `CompletenessLegend.svelte` | Map legend explaining the mapping-detail steps and the photo glyph. Mounted only while mapping detail is on |
| `DataContributionModal.svelte` | Modal prompting users to contribute data via MapComplete |
| `LegalContentModal.svelte` | Modal for imprint / legal content fetched from `get_legal()` |
| `LocateButton.svelte` | Button that pans map to user's GPS position; auto-locates on page load when geolocation permission is already granted |
| `ReportMissingFlow.svelte` | "Missing a playground?" (#1000) and, with `reportTarget`, "what is at this playground?" (#1073: form only, known items hidden, note with object link and area tags): crosshair placement (zoom ≥ 16), duplicate check (known playground within 50 m), then straight to the hint form (no choose step since #1151; MapComplete is one line in the form, or the only card where `hintsEnabled` is false), thanks. Also owns the empty-area hint and the OSM login on Send (popup, waiting state, logout; `lib/osmLogin.js`) — the form survives the login. The form says the note is public under the visitor's OSM user name. No session limit and no stored own hints any more; `dropLegacyNoteStorage()` deletes the old `spieli.ownNotes` / `spieli.notesSent`. Note text and sending live in `lib/osmNotes.js`; the note is written in `regionLang`, tags one per line so mappers can paste them into an editor, and ends in `#spieli` (the Matrix feed searches for it) |
| `MapCompleteLink.svelte` | Link to MapComplete for the selected playground; renders nothing when URL is falsy |
| `ui/` | Primitive UI components (Badge, Button, Card, Input) |

#### Standalone mode (`app/src/standalone/`)

| File | Role |
|---|---|
| `StandaloneApp.svelte` | Full standalone layout: search bar, filter controls, zoom/locate buttons, mobile bottom sheet, desktop side panel |

#### Hub mode (`app/src/hub/`)

| File | Role |
|---|---|
| `HubApp.svelte` | Hub layout: macro view, instance panel, fan-out loading indicator |
| `InstancePanel.svelte` | Sidebar listing all registered backends with health status and region details |
| `InstancePanelDrawer.svelte` | Slide-in drawer wrapping InstancePanel on mobile |
| `MacroView.svelte` | Country-level OL layer — one point per backend at its bbox centroid with stacked-ring style |
| `MacroCoverageBanner.svelte` | Non-alarming "filter covers N of M regions" banner shown at the macro tier when a filter applied to only some backends (reads `macroCoverage`) |
| `hubOrchestrator.js` | Hub-mode tiered orchestrator — fans every tier fetch out across backends via `fanOut`, filtered by viewport and health |
| `registry.js` | Loads `registry.json`, polls `get_meta` every 5 min, exposes `backends` readable store. Entry parsing lives in `registryEntry.js` (`url` normalised — the same ASCII-only rule as the jq in `poll-federation.sh`, since the health merge matches by exact URL, and `registryEntry.test.js` runs that jq to prove it; slug, `country`, empty/duplicate URLs skipped with a warning); `centroid` in `centroid.js` |
| `federationHealth.js` | Polls `/federation-status.json` and merges per-backend health into the registry store |
| `hubPitchLoader.js` | Pitch loader for the shared pitch layer (#947): `get_standalone_equipment` from every healthy backend whose bbox intersects the view, tagged with its backend; hub pitch links are `#<slug>/P<id>` |
| `metaPatch.js` | `metaPatch(meta, previous)` — the one rule for turning a `get_meta` response into a registry patch (used by `registry.js` `loadBackend`). While `importing` is true, `null` region fields (name, bbox, region geometry, count, completeness) keep the known values, because `get_meta` answers with them `null` during an import (#1095); a never-reported count is `null`, not `0` |
| `backendTag.js` | `tagWithBackend(feature, backend)` — the one rule for stamping `_backendUrl` / `_backendSlug` / `_backendName` on hub features (polygons, pitches, deeplink hydration) |
| `fanOut.js` | Invokes a fetcher against every selected backend in parallel; surfaces results progressively via `onResult` callback |
| `osmIdDedup.js` | Deduplicates polygon-tier features across backends by `osm_id` (keeps the feature with the largest area) |

### Layers in Map.svelte

The map manages the basemap plus the overlay layers below; one more sits outside this list — `macroLayer` (zIndex 14, one ring per backend at the hub macro tier). Tiered playground delivery uses two of them — the active one is driven by `activeTierStore`:

1. **basemap** (zIndex 0) — raster `XYZ` from `basemapUrl`, or a `VectorTileLayer` styled via `ol-mapbox-style` when `basemapStyleUrl` is set. The library is dynamically imported, so raster deployments do not carry it. **The default is vector and same-origin**: the container serves `/basemap/style.local.json`, whose tiles, sprites and glyphs all resolve under `/basemap/` on this instance. nginx serves the vendored files from disk and proxies the rest to `BASEMAP_UPSTREAM` through a persistent cache, so the visitor's browser never contacts the tile server. `BASEMAP_PROXY` is a separate, older raster-only mechanism: it derives the upstream origin and tile path from `BASEMAP_URL` and rewrites `basemapUrl` to the same-origin `/tiles/` path.
2. **macroOutlineLayer** (zIndex -1) — bundled Natural Earth world outline (`app/public/basemap/world-110m.json`), fetched lazily on the first macro tier and visible only there, so the area outside the basemap tileset's coverage is not silently blank. It sits *below* the basemap: at zIndex 1 it washed the basemap out everywhere the basemap does render.
3. **playgroundLayer** (zIndex 10) — polygon tier (zoom > `clusterMaxZoom`, default 13). Playground polygons styled by `playgroundStyleFn`, filtered by `filterStore`. Visible only when `$activeTierStore === 'polygon'`.
4. **clusterLayer** (zIndex 12) — cluster tier (zoom ≤ `clusterMaxZoom`). Server-bucketed cluster rings + single-child dots rendered via the canvas `stackedRingRenderer` in `app/src/lib/clusterStyle.js`. Visible only when `$activeTierStore === 'cluster'`.
5. **treeLayer** (zIndex 15) — natural=tree dots, shown when a playground is selected.
6. **equipmentLayer** (zIndex 20) — playground devices/pitches/benches, shown when a playground is selected.
7. **pitchLayer** (zIndex 9) — pitches outside any playground, in **both** modes (#947): `lib/pitchLayer.js` owns the layer (loads on `moveend` from `PITCH_MIN_ZOOM` = 12 and only while `filterStore.standalonePitches` is on, sport pins, selected-pitch outline); the app passes only a loader — standalone its own `get_standalone_equipment`, the hub `hub/hubPitchLoader.js` (every healthy backend in view, features tagged `_backendUrl`/`_backendSlug`/`_backendName`, duplicates across overlapping regions dropped).
8. **locationLayer** (zIndex 30) — user's GPS position. Pulsing blue dot (`#007aff`) inside a white ring at lower zoom levels; translucent accuracy circle at high zoom (top 3 levels). Driven by `location` store.

Equipment and tree layers are driven by `overlayFeaturesStore` (written by PlaygroundPanel, read by Map). Cluster vs polygon visibility is driven by `activeTierStore` (written by the orchestrator).

### Zoom-tier orchestrator (`app/src/lib/tieredOrchestrator.js`)

Standalone loads playgrounds through `attachTieredOrchestrator(...)`, which wires a debounced (300 ms) `moveend` handler that:

1. Computes the active tier from `view.getZoom()` against `clusterMaxZoom`.
2. Publishes the tier via `activeTierStore`.
3. Aborts any in-flight request via `AbortController`.
4. Fetches the tier's RPC (`fetchPlaygroundClusters` or `fetchPlaygroundsBbox`) and populates the corresponding source. Cluster buckets first go through `mergeOverlappingBuckets` (`lib/clusterMerge.js`, #941): the server's grid cell is about as wide as a marker, so neighbouring buckets are merged where their markers would overlap at the current resolution (counts summed, count-weighted position). The hub orchestrator runs the same merge over all backends' buckets — it replaced Supercluster.

Deeplinks at low zoom use the new `fetchPlaygroundByOsmId` (RPC `get_playground(osm_id)`) to hydrate the polygon source on demand without waiting for a polygon-tier moveend.

### Region URL resolution (`app/src/lib/regionUrl.js`)

`resolveRegionFromPath(pathname, { near })` parses a single-segment URL path (e.g. `/fulda`), geocodes it via Nominatim (`featureType=settlement`), and returns `{ name, extent, osmId }` or `null`. Skips reserved prefixes (`api`, `api2`, `ext`, `legal`, `metrics`) and segments containing a dot. Used by both StandaloneApp and HubApp on page load to support shareable region URLs like `spieli.app/fulda`. `near` (optional `[lon, lat]`) is the deployment's configured region centroid; when supplied it disambiguates same-named settlements by nearest bbox centroid (so a Fulda instance's `/Lauterbach` resolves to Lauterbach (Hessen), not the higher-importance Lauterbach in Czechia). StandaloneApp passes the configured region's centre; HubApp omits it.

Two helpers support auto-locate coordination: `isRegionPath(pathname)` is the synchronous structural predicate (single non-reserved, non-dotted segment) shared with LocateButton; `shouldAutoCenterOnLocate({ hasDeeplink, regionPath, framingApplied })` is the pure policy deciding whether auto-locate may pan to the GPS fix — a deeplink hash or a *resolved* region framing suppresses centering, but a failed region path (typo) does not. The framing outcome flows through the `urlFraming` store.

### API (`app/src/lib/api.js`)

All PostgREST calls. Key functions:

- `fetchPlaygroundClusters(zoom, extent, baseUrl, signal)` — cluster tier (zoom ≤ 13)
- `fetchPlaygroundsBbox(extent, baseUrl, signal)` — polygon tier (zoom > 13)
- `fetchPlaygroundByOsmId(osmId, baseUrl, signal)` — single-feature hydration; throws on non-OK, returns `null` on legitimate miss
- `fetchPitchByOsmId(osmId, baseUrl, signal)` — standalone pitch for `#P` links; like the above, but a 404 (pre-`get_pitch` backend) resolves to `null` with one warning
- `fetchPlaygroundCentroids(extent, baseUrl, signal)` — server-shipped, client unused in P1 (kept for federation)
- `fetchPlaygroundEquipment(extentEPSG3857, osmId, baseUrl)` — equipment within a playground's bbox
- `fetchStandaloneEquipment(extentEPSG3857, baseUrl)` — pitches + equipment NOT within any playground
- `fetchTrees`, `fetchNearbyPOIs`, `fetchMeta`

### Database API (`importer/api.sql`)

All PostgREST-exposed functions live in the `api` schema. See [`docs/reference/api.md`](docs/reference/api.md) for full request/response shapes.

- `get_playground_clusters(z, bbox)` — pre-aggregated cluster buckets with `{count, complete, partial, missing}` (no `restricted` since #626)
- `get_playgrounds_bbox(bbox)` — polygon tier; a GeoJSON FeatureCollection
- `get_playground(osm_id)` — single-feature lookup for deeplink hydration
- `get_playground_centroids(bbox)` — lightweight per-feature rows (federation-ready, client unused in P1)
- `get_meta()` — federation discovery; returns `{relation_id, name, playground_count, complete, partial, missing, bbox}`
- `get_equipment(bbox)` — equipment within a bounding box (used per selected playground)
- `get_standalone_equipment(bbox)` — pitches + equipment outside any playground polygon; properties carry every OSM tag plus the `access`/`operator` columns
- `get_pitch(osm_id)` — single standalone pitch (same shape, same not-in-a-playground rule) for `#P` links; `null` otherwise
- `get_trees(bbox)`, `get_pois(lat, lon, radius_m)`, `get_nearest_playgrounds(lat, lon)` (frontend no longer calls it, #949; kept so hubs on older releases keep working)
- `get_legal(type)` — imprint / legal text fetched from the `legal_content` table
- Helper (not an RPC, lives in `public`): `metres_to_3857(metres, lat)` — a ground distance in EPSG:3857 units. Every `ST_DWithin` on `way` with a metre value must go through it (#954); comparing metres to Web Mercator units directly shrinks the distance by cos(latitude)

The `playground_stats` materialised view is rebuilt with each `make db-apply` and carries the per-playground `completeness` (`'complete' | 'partial' | 'missing'`) plus its two inputs `has_equipment` / `has_info` and the separate `has_photo` signal — the rule mirrors `app/src/lib/completeness.js` exactly. The db-smoke workflow's "Assert JS/SQL rule parity" step guards the mirror: it reads `has_equipment` straight out of the live view definition and fails if it stops counting play infrastructure, starts counting street furniture again (#776), or if the classification CASE moves off `has_equipment AND has_info`. The job is path-filtered, so `app/src/lib/completeness.js` is listed as a trigger alongside `importer/api.sql`. The same job checks the second mirrored rule, `has_lit` (#1035): `public.lit_state()` against `litState()` in `pitchInfo.js`, both run over the one truth table `app/src/lib/litState.cases.json`.

**Mapping detail** (`completeness`) = `has_equipment AND has_info` → `complete`, either one → `partial`, neither → `missing`. `has_equipment` counts play infrastructure only — `playground=*` objects plus soccer/basketball/table-tennis pitches; when a playground has no separately mapped device, catalogue devices recorded on the area (`playground:<device>=yes|<n>`) count instead (#1074: `area_devices` merged into `equip_stats`; the key list `public.playground_device_keys()` mirrors `objDevices`, guarded by `deviceKeysParity.test.js`). Street furniture (bench, shelter, picnic table) and the derived flags (`is_water`, `for_baby`, `for_toddler`, `for_wheelchair`) are deliberately excluded: they let a lone bench carry an otherwise unmapped playground. A photo is **not** an input either; it is an additive marker — a camera glyph on the map, nothing in the panel (the panel already shows the photos). The three identifiers are wire values and deliberately differ from their user-facing labels — `complete` displays as "detailed", `partial` as "basic", `missing` as "no details yet" (`mappingDetail.*` in `locales/*.json`). Never rename the identifiers: mixed-version federation depends on them. See [`docs/reference/completeness.md`](docs/reference/completeness.md).

**Wheelchair signal** — `wheelchair_play` is a tri-state (`'yes' | 'no' | NULL`) derived from **play devices only**: `playground=*` objects tagged `wheelchair` ∈ `yes`/`limited`/`designated`, where a `playground=sandpit` counts only on `wheelchair=yes`. `'no'` means devices were surveyed and none qualified; `NULL` means nobody recorded it — unknown, not negative, and the panel must never present it as one. The playground area's own `wheelchair` tag is deliberately **not** an input: it describes site access, which barely separates playgrounds for an audience travelling with an adult, and admitting it qualified 59 of 731 Fulda playgrounds that have no suitable equipment at all. Street furniture and pitches cannot set it either — the same false-signal rule as `has_equipment`. `for_wheelchair` is kept as the boolean projection (`wheelchair_play = 'yes'`) so the `filterStore` key and mixed-version federation are unaffected. Hover icon, panel badge and filter all read the server value; nothing reads the raw tag. See [`docs/user-guide.md`](docs/user-guide.md#wheelchair-accessibility).

Run `make db-apply` after modifying `api.sql` to apply changes without a full re-import.

**After any change to `importer/api.sql` or `db/init.sql`, verify with a fresh-volume import:**
```bash
make down && docker volume rm spieli_pgdata spieli_pgdata2 && make up
```
This catches ordering bugs (e.g. a function referencing a table defined later in the file) that `make db-apply` on an existing volume silently passes.

### Finder view (`app/src/lib/finderStyle.js`)

With mapping detail off (the default, #924) `Map.svelte` swaps every tier's style: `finderClusterStyleFn` (emerald discs on the same `radiusForCount` scale; a cluster of one is a pin), `finderPlaygroundStyle(feature, selectedOsmId)` (a tip-anchored pin at each interior point — with an access badge by `accessKind` in `lib/access.js` (#1002): `private`/`no` → greyed pin with a lock, `customers` → green pin with an amber cup; the same rule drives the hover chip, the panel badge, the mapping-detail hatch (private only) and the "public only" filter. Cluster buckets carry no access, so a cluster-of-one pin never shows it — no polygon, plus the selected playground's outline — matched by `osm_id` because tier refetches replace the feature objects) and `finderMacroRingStyleFn` in `hub/macroRingStyle.js` (health variants unchanged). `pitchPinFor` gives standalone pitches an outlined pin with a per-sport glyph (`sportGlyphs.js`, Lucide paths where Lucide has the sport) — instead of the polygon in the finder view, on top of it with mapping detail on. Canvas renderers draw in CSS pixels via `hidpiStyleOptions` (`hidpiRenderer.js`): OL hands custom renderers device-pixel coordinates on an unscaled context, but hit-tests them 1:1, so the helper scales for drawing and supplies a separate `hitDetectionRenderer`. Colours are `FINDER` in `completenessPalette.js`; the emerald fill alone is only 2.2–2.5:1 on buildings and water, so a `#065f46` casing carries the edge and haloes the white count.

### Styles (`app/src/lib/vectorStyles.js`)

- `playgroundStyleFn` — playground polygon fill/stroke, colour-coded by mapping detail; appends a camera glyph when `hasPhotoSignal(props)` is true
- `equipmentLayerStyleFn` — equipment points/polygons (green for pitches, teal for fitness, grey for devices)
- `treeStyle` — small green dot for trees
- `locationDotStyleFn` — pulsing blue dot for user's GPS position (60 pre-computed styles, 2s cycle)
- `locationAccuracyStyle` — translucent blue circle showing GPS accuracy in real meters

## Website (`web/`, `oci/site/`, `deploy/site/`)

spieli.eu is a landing page; the hub (the map) is at **spieli.app**; the docs are self-hosted under spieli.eu/docs/. Both come from one nginx image, `spieli-site` (`oci/site/`), built by `.github/workflows/site.yml` (`:latest` on every merge to `main`, not versioned with spieli releases). `web/landing.html` and `web/docs-start.html` are built by `web/build.py`; the docs use the theme in `web/docs-theme/` (`custom_dir` in `mkdocs.yml`), and `docs-start.html` replaces MkDocs' own `index.html` in the image. Mermaid is fetched at image build, pinned by checksum, and loaded only on pages with a diagram, so readers never contact unpkg.com. The landing page's server row is built from the hub's `registry.json` and `federation-status.json` (#1112), which the site's nginx fetches from `HUB_URL` and caches under `/federation/`, so visitors' browsers talk to spieli.eu only; its config is a template (`oci/site/site.conf.template`) the nginx entrypoint renders into a tmpfs `conf.d`. Old spieli.eu map links are deliberately not forwarded to spieli.app. GitHub Pages (the old docs address `mfuhrmann.github.io/spieli/`) carries only redirect pages to spieli.eu/docs/, built by `tools/build-docs-redirects.py` in `docs.yml` (#1108). Details: [`docs/contributing/website.md`](docs/contributing/website.md).

## Ops scripts (`scripts/`)

| Script | Purpose |
|---|---|
| `upgrade-stacks.sh` | Sequential upgrade of all spieli stacks on a single VPS. Edit the `STACKS` array at the top. For data-node stacks the order is load-bearing (#800): **stop** the importer, `API_ONLY=1` with the new image as sole writer, `up -d --force-recreate importer`, then the app, then verify. A plain `up -d importer` restarts the old container, which then re-applies the *old* schema on startup and becomes the last writer — the v0.9.0 sweep left a stack running the new app against the old schema that way, with two filters silently wrong. `api.sql` also takes a session-level advisory lock, which covers the writers this script cannot order (Watchtower, `make db-apply`, a manual API_ONLY run) — but only the *apply*, not the osm2pgsql phase of a full import, so a `db-apply` racing an in-flight import is still unguarded. Verification polls rather than sleeping: the recreated daemon normally skips its startup apply (the `API_ONLY` run just recorded the same `api.sql`, see below), but if it does apply, the swap at the end of the rebuild briefly interrupts the API. After the app is restarted and verified it **waits for the importer to log `[importer] settled`** (or for a running import to end; `SETTLE_TIMEOUT_MIN`) before the next stack, the safety-net reimport runs in the foreground, and the daemon skips its startup apply when both the rendered `api.sql` hash and the live-schema fingerprint match the last completed apply (`public.spieli_schema_apply`, cleared before every import) — one heavy job at a time; overlapping rebuilds took the VPS into the OOM killer in the v0.12.0 sweep (#971). Pure hub stacks skip every importer step. |
| `setup-germany-backends.sh` | Bootstraps all 15 non-Hessen German Bundesland data-node stacks and wires them into a hub with Traefik. One-time setup script. |
| `migrate-hub-hessen.sh` | Splits a combined hub+Hessen stack into a pure hub (`DEPLOY_MODE=ui`) and a dedicated Hessen data-node. Two-phase: Phase 1 creates `~/spieli-hessen` and runs the first import; Phase 2 (`--convert`) updates `registry.json`, switches hub to ui-only, and removes orphaned volumes. |

## Hub metrics and dashboard (`deploy/monitoring/`)

The hub's `/metrics` is written by `oci/app/poll-federation.sh` (and once, as a placeholder, by `docker-entrypoint.sh`). `deploy/monitoring/` ships a Prometheus + Grafana stack whose provisioned **spieli federation** dashboard (`grafana/dashboards/federation.json`) reads it; usage in [`docs/ops/monitoring.md`](docs/ops/monitoring.md), every field and metric in [`docs/reference/hub-status.md`](docs/reference/hub-status.md).

**Touching the exported metrics means touching the dashboard in the same PR.** Adding, renaming or removing a `spielplatz_*` metric, or changing its labels or meaning, also updates: the dashboard panel(s) that query it, their descriptions, and the metric list and `federation-status.json` field table in `docs/reference/hub-status.md`. Every panel carries a `description` saying what it shows and what an unusual value means — write one for a new panel. `app/src/hub/metricsDashboard.test.js` (in `make test-unit`) fails when a HELP-declared metric has no panel or no docs entry, when a panel queries a metric the exporter no longer emits, or when a panel has no description; it cannot catch a changed meaning or label, so check those by hand. Panels select `job="spieli_hub"` — keep that job name in `prometheus.yml`. The mapping-detail rule is restated once, in the dashboard's *About this dashboard* text panel — a change to `completeness.js` updates it too. The dashboard is provisioned from the file: edit the JSON (or export from the UI and replace it), not the UI copy.

## Build tools (`tools/`)

Asset generators. Their output is committed, so a rebuild should be diffed
rather than trusted. Most run via `make basemap-assets`; the equipment-image
resolver has its own target because it talks to the MediaWiki APIs rather than
to a tile server.

| Script | Purpose |
|---|---|
| `build-basemap-style.py` | Rebuilds both style variants: `style.json` (upstream URLs, used by `make dev`) and `style.local.json` (all assets under `/basemap/`, used by the container). Built from an upstream MapLibre style (default OpenFreeMap Bright). Desaturates the green landcover fills and drops the `poi` symbol layers, because spieli draws playgrounds in green (emerald finder pins, the green-to-slate mapping-detail ramp) and a green basemap competes with its own data. `--asset-base` rewrites tile/glyph/sprite URLs to a local origin; without it the committed style still fetches tiles, fonts and sprites from the upstream host. |
| `build-basemap-fonts.py` | Vendors the @fontsource webfonts the style's `text-font` stacks need (`app/public/basemap/fonts/`), latin + latin-ext. `ol-mapbox-style` renders labels from a webfont CSS template, **not** from the style's `glyphs` endpoint, so a missing weight is invisible: labels fall back to a system font and every page load asks the upstream for a file it does not have. The build asserts coverage against the style and fails if a stack has no vendored file. |
| `build-equipment-images.py` | Resolves the equipment illustrations' `File:` names to real file URLs, writing `app/src/lib/equipmentImages.generated.json`. Run via `make equipment-images`, **not** `make basemap-assets`. Follows the `Special:FilePath` redirect chain once at build time, because that chain cannot be proxied without allowing `/w/index.php` through the cache. Resolves against Commons then the OSM wiki, and **fails on a name that resolves on neither**, so a wrong name is a build failure rather than a silently blank illustration (the pitch table carried 14 such names until #867). Also records author, licence and file-page URL, since serving the bytes through our own origin makes the CC attribution obligation ours. |
| `build-holiday-states.mjs` | Extracts the state codes and names `opening_hours` knows for state holidays into `app/src/lib/holidayStates.generated.json` (#878). The library keys those holidays on full names and exports no definitions, so `REGION_STATE` codes are resolved from this table. A unit test fails while the table's recorded library version differs from the installed one. Run via `make holiday-states`. |
| `build-app-icons.py` | Builds `app/public/icons/icon-maskable-{192,512}.png` from the 512 px pin (#939): the pin at two thirds of the canvas on the accent's soft tint, so a launcher's circle/squircle mask cannot crop it. The originals are declared `purpose: any`. Run via `make app-icons`. |
| `build-poster.py` | Renders `marketing/poster/poster.html` (designed on A5, one template, `?lang=de\|en\|sk`) via `a4.html` (one poster on A4) and `sheet.html` (two A5 posters turned on their side on A4 portrait, one cut across the middle, the OSM Fulda Aushang layout) to PDF in `marketing/poster/print/` with headless Chromium (#1004), plus a 150 dpi PNG for online use, then flattens each page with Ghostscript into one opaque 600 dpi image: a Brother inkjet's firmware PDF interpreter silently dropped every pin (images with an alpha soft mask) and the variable-font body text (Type 3). The PDFs are committed so people can print without building; rebuild and commit them only with a real template change (~5 MB per rebuild). Fonts come from Google Fonts and jsDelivr, so it needs network. Run via `make poster`. |
| `build-card.py` | Renders the info card `marketing/card/card.html` (business card 85 × 55 mm landscape, one template, `?side=front\|back&lang=de\|en\|sk`): front the poster's scene, back the docs start page's fence with the QR code on a signboard. First copies pixel art and fonts into `card.html` between `<!--poster:NAME-->…<!--/poster-->` markers (from `marketing/poster/poster.html`) and `<!--docs:NAME-->…<!--/docs-->` markers (sprites from `web/docs-start.html`), so card, poster and docs stay one design; edit the attributes in a marker, never what is between. Then renders `sheet.html` (ten cards on A4 portrait, cut marks, duplex long edge) to `marketing/card/print/card-<lang>-a4.pdf` (page 1 front, page 2 back) and a preview PNG, rendered and flattened as in `build-poster.py`. Needs network for the fonts. Run via `make card`. |
| `build-shirt.py` | Renders the shirt print (`marketing/shirt/`, light + dark shirt variant) for DTF: a transparent 300 dpi canvas of the shop's whole 350 × 396 mm print area, the motif 300 mm wide and 40 mm from the top, because the shop places an upload over its print area with no positioning of its own. The motif is the poster in shirt form; sun, bush, small tree and the `spieli.eu` word mark are read from `poster.html`, so the two stay one design. The big pin is `app/src/images/spieli_logo.png` placed as an image, alpha cut at 50 % (DTF has no half-transparent ink): it is soft pixel art off any grid, and every attempt to snap it to one moved it visibly away from the logo, while its soft edges are under a millimetre at print size. Checks the DTF limits on every build (ink ≥ 1 mm, gaps ≥ 0.5 mm). Needs fonttools, `rsvg-convert` and ImageMagick; Silkscreen is vendored in `marketing/shirt/fonts/`. Run via `make shirt` (`FRAME=1` adds uncommitted mock-up frames). |
| `build-docs-redirects.py` | Writes the GitHub Pages content that replaced the docs there (#1108): one page per MkDocs page, redirecting to the same page under spieli.eu/docs/ with its anchor and query, and a `404.html` mapping any other `/spieli/<path>`. Run by `.github/workflows/docs.yml` on every merge, not by hand. |
| `build-macro-outline.py` | Rebuilds `app/public/basemap/world-110m.json` from Natural Earth 1:110m — the world outline shown under the hub macro tier, so areas outside the federation's tileset are not blank. |

## Documentation

When adding or changing something covered by the `docs/` structure, update the relevant page (or create a new one and add it to `mkdocs.yml`). Also update this file when adding stores, components, API functions, make targets, or ops scripts. Relevant mappings:

- New API RPC → `docs/reference/api.md`
- New config env var → `docs/ops/configuration.md`
- New OSM tag / import rule → `docs/reference/osm-tags.md` (what the tag does) + `docs/contributing/import-pipeline.md` (how it is imported)
- New explanation of a concept (why something works as it does) → `docs/concepts/` (*How spieli works*)
- Lookup tables shared by several audiences (RPCs, env vars, tag rules, metrics, sizing) → *Reference*; the other menus link to them instead of repeating them
- New frontend store or component → `docs/contributing/frontend-guide.md`
- New accessibility invariant (ARIA pattern, keyboard contract, `lang` handling) → `docs/contributing/frontend-guide.md`, and say what a user can now *do* in `docs/user-guide.md` — an a11y feature nobody is told about helps nobody
- New make target or dev workflow step → `docs/contributing/local-dev.md`
- New troubleshooting scenario → `docs/ops/troubleshooting.md`
- New or changed hub metric (`poll-federation.sh`) → `deploy/monitoring/grafana/dashboards/federation.json` + `docs/reference/hub-status.md` (see *Hub metrics and dashboard*)

Run `make docs-build` before pushing to catch broken links.
