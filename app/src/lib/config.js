// Runtime configuration injected via window.APP_CONFIG (set by public/config.js or docker-entrypoint.app.sh).
// Fallback values are used for local development without a container.
import { parseCoverageBbox } from './basemapCoverage.js';
import { resolveOpeningHoursAddress } from './openingHoursAddress.js';

const c = (typeof window !== 'undefined' && window.APP_CONFIG) || {};

// 'standalone' | 'hub'
export const appMode = c.appMode ?? 'standalone';

// --- Standalone ---

// OSM relation ID of the region to display.
export const osmRelationId = c.osmRelationId ?? 62700;

// Optional: shown in the "Daten ergänzen" modal.
export const regionPlaygroundWikiUrl = c.regionPlaygroundWikiUrl ?? 'https://wiki.openstreetmap.org/wiki/Tag:leisure%3Dplayground';

// Optional: community chat link shown in the "Daten ergänzen" modal. null to hide.
export const regionChatUrl = c.regionChatUrl || null;

export const mapZoom = c.mapZoom ?? 12;
export const mapMinZoom = c.mapMinZoom ?? 10;
export const mapMaxZoom = c.mapMaxZoom ?? 21;

// Search radius in metres for nearby POIs.
export const poiRadiusM = c.poiRadiusM ?? 5000;

// --- Basemap ---------------------------------------------------------------
// Two configuration shapes. `basemapStyleUrl` points at a MapLibre style
// document and renders vector tiles via ol-mapbox-style; `basemapUrl` is an
// OpenLayers XYZ raster template. OL substitutes {z}/{x}/{y} and {a-d} by name,
// so a provider using a reversed {z}/{y}/{x} axis order needs no code branch.
//
// Style wins when both are set — it is the more specific of the two, and an
// operator who adds a style URL to an existing raster config means to switch.
// The default basemap is the vendored vector style, served by this instance.
// There is no raster default: no keyless raster provider covers the
// federation's area (basemap.de is Germany-only and answers 200 with a blank
// tile outside it), so a raster default would have to be a keyed commercial
// one — which is what this change exists to remove.
const DEFAULT_BASEMAP_STYLE_URL = '/basemap/style.json';
// The floor. OSM-derived vector tiles always warrant at least this, so a tile
// server that declares no attribution of its own leaves a credit rather than
// an empty control. Deliberately minimal: it states only what is true of ANY
// OSM-derived tileset. A tileset with stricter terms (OpenMapTiles output is
// CC-BY, for instance) needs BASEMAP_ATTRIBUTION set, and the map warns when
// it falls back to this.
export const FALLBACK_OSM_ATTRIBUTION =
    '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors';

const DEFAULT_BASEMAP_ATTRIBUTION =
    '&copy; <a href="https://openfreemap.org/">OpenFreeMap</a> ' +
    '&copy; <a href="https://www.openmaptiles.org/">OpenMapTiles</a> | ' +
    'Data from <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>';

// Precedence, in order:
//   1. an explicitly configured style   → vector
//   2. an explicitly configured raster  → raster (the style default steps aside,
//      otherwise setting BASEMAP_URL alone would silently still render vector)
//   3. neither                          → the vendored vector style
const _styleConfigured = !!c.basemapStyleUrl;
const _rasterConfigured = !!c.basemapUrl;

export const basemapStyleUrl = _styleConfigured
    ? c.basemapStyleUrl
    : (_rasterConfigured ? '' : DEFAULT_BASEMAP_STYLE_URL);
// No default: raster is opt-in, and doubles as the fallback when a configured
// style fails to load (see basemapUrlIsExplicit below).
export const basemapUrl = c.basemapUrl || '';
export const basemapAttribution = c.basemapAttribution || DEFAULT_BASEMAP_ATTRIBUTION;

// Whether the OPERATOR named a credit, as opposed to falling back to the
// default above. A vector source declares its own attribution in its TileJSON
// and that is authoritative — tiles.openfreemap.org and a self-hosted
// tileserver return different, individually correct values. Overriding that
// with a compiled-in constant credits whoever the constant happens to name,
// which is how a map built from our own Planetiler tiles ended up crediting
// OpenFreeMap. So the default is a LAST RESORT for the raster path, which has
// no TileJSON to ask, and the vector path only overrides on an explicit value.
export const basemapAttributionIsExplicit = !!c.basemapAttribution;

// Where the basemap has DETAILED data, as "minLon,minLat,maxLon,maxLat".
// Opt-in, and unset is the right default: a planet tileset has no limit, and
// a tileset cannot describe this itself — its declared bounds cover the wide
// low-zoom context layer, not the extract that carries the detail.
// Parsing and the outside-coverage rule live in lib/basemapCoverage.js so they
// can be tested without a browser.
export const basemapCoverageBbox = parseCoverageBbox(c.basemapCoverageBbox);

// Whether the operator configured a raster source at all. There is no raster
// default, so this is the only way a raster basemap exists — and it is what
// the vector path falls back to when a style fails to load. With nothing
// configured there is nothing to fall back to, and the map renders without a
// basemap rather than reaching for some third party the operator never chose.
export const basemapUrlIsExplicit = !!c.basemapUrl;

// The "a configured source carries its own attribution" rule is enforced by the
// container entrypoint, which refuses to start without it. That guard does not
// exist in `make dev` or when app/public/config.js is edited by hand, where the
// same mistake silently renders the default credit over another provider's tiles.
// Warn rather than throw: a dev server should not be bricked by a licence
// nit, but the mistake must not be invisible either.
// A same-origin style is spieli's own bundled default, which ships with a
// matching credit — the rule is about an operator pointing at a provider whose
// attribution we cannot know. Without this the warning fires on every default
// deployment, and its own text ("the entrypoint refuses to start on this")
// would be false, since the entrypoint deliberately exempts the default.
// `//host/style.json` starts with '/' but is a scheme-relative THIRD-PARTY URL,
// not a same-origin path — treating it as bundled suppresses the warning for
// exactly the case it exists to catch. The entrypoint's host_of() makes the
// same distinction server-side.
const _isSameOriginPath = (u) => u.startsWith('/') && !u.startsWith('//');
const _operatorConfiguredSource =
    !!c.basemapUrl || (!!c.basemapStyleUrl && !_isSameOriginPath(c.basemapStyleUrl));
if (_operatorConfiguredSource && !c.basemapAttribution && typeof console !== 'undefined') {
    console.warn(
        '[spieli] A basemap source is configured but basemapAttribution is empty. ' +
        'A raster source has no attribution of its own, so the built-in default ' +
        'credit is shown over it; a vector source falls back to whatever its ' +
        'TileJSON declares, or to a bare OpenStreetMap credit if it declares none. ' +
        'Either way the credit will not describe this provider. ' +
        'Attribution is a licence obligation — set basemapAttribution to match ' +
        'the configured provider. (The container entrypoint refuses to start on this.)',
    );
}

// True when a vector style is configured. Map.svelte builds a VectorTileLayer
// in that case and a raster TileLayer otherwise.
export const basemapIsVector = !!basemapStyleUrl;

// Base URL for the PostgREST API (e.g. "/api" in Docker, empty string for local dev).
// When empty, no playground data is loaded (there is no Overpass fallback).
export const apiBaseUrl = c.apiBaseUrl || '';

// Default locale for the UI. When empty, falls back to navigator.language → 'en'.
export const defaultLocale = c.defaultLocale || '';

// --- Region metadata ---
//
// These describe the region whose OSM data this deployment serves, which is a
// different question from `defaultLocale` ("what language is the interface
// in"). A Fulda instance serving an English-speaking audience runs
// defaultLocale=en and keeps regionLang=de — its playgrounds are still called
// what they are called.

// BCP 47 language of the OSM data (playground names). Drives the `lang`
// attribute on OSM-derived text and, through it, CSS hyphenation.
export const regionLang = c.regionLang || 'de';

// ISO 3166-1 alpha-2 country used to resolve public holidays in
// `opening_hours` values.
export const regionCountry = c.regionCountry || 'de';

// Optional state for holiday calendars that vary by state: a code ('he',
// 'DE-HE') or the full name ('Hessen'). Empty means "pass no state", which is
// what the app did before this option existed — see docs/ops/configuration.md.
export const regionState = c.regionState || '';

// `address` for the `opening_hours` constructor, shared by every call site so
// they cannot drift apart. Rules in openingHoursAddress.js (#878); a value it
// cannot resolve is ignored, with a warning instead of the old silence.
const resolvedHolidayAddress = resolveOpeningHoursAddress(regionCountry, regionState);
if (resolvedHolidayAddress.warning) console.warn(`[config] ${resolvedHolidayAddress.warning}`);
export const openingHoursAddress = resolvedHolidayAddress.address;

// Legal pages — null hides the LegalButton entirely.
export const impressumUrl = c.impressumUrl || null;
export const privacyUrl   = c.privacyUrl   || null;

// --- Hub ---

// URL of the registry JSON file listing backends.
export const registryUrl = c.registryUrl ?? './registry.json';

// How often (seconds) to re-fetch playground data from all backends.
export const hubPollInterval = c.hubPollInterval ?? 300;

// --- Tiered playground delivery (P1) ---

// Zoom threshold for the two-tier client orchestrator:
//   zoom ≤ clusterMaxZoom → cluster layer (get_playground_clusters)
//   zoom >  clusterMaxZoom → polygon layer (get_playgrounds_bbox)
export const clusterMaxZoom = c.clusterMaxZoom ?? 13;

// --- Federated clustering (P2, hub mode only) ---

// Below this zoom the hub renders a country-level macro view (one ring per
// backend at its bbox centroid, sized by playground_count) and the
// orchestrator skips per-tier fetches entirely.
//   zoom ≤ macroMaxZoom              → macro view (no fan-out)
//   macroMaxZoom < zoom ≤ clusterMaxZoom → cluster tier fan-out
//   zoom >  clusterMaxZoom            → polygon tier fan-out
export const macroMaxZoom = c.macroMaxZoom ?? 7;

// --- External-service delivery (#853) ---
//
// Each of these is either a third-party origin the visitor's browser contacts
// directly, or a same-origin /ext/ path this instance proxies and caches. The
// container defaults to the proxied form; the checked-in defaults below are the
// DIRECT hosts, because `make dev` has no nginx to proxy through — the same
// split as basemap style.json vs style.local.json.
//
// Whoever adds a service here: the privacy page and
// docs/reference/external-services.md both describe this list, and
// tools/check-privacy-disclosure.py fails the build if a host appears in the
// frontend and not on the page.
export const nominatimBaseUrl = c.nominatimBaseUrl || 'https://nominatim.openstreetmap.org';
export const commonsApiUrl    = c.commonsApiUrl    || 'https://commons.wikimedia.org/w/api.php';
// Same-origin prefix for Wikimedia *file* bytes, or '' to fetch them directly.
// Proxying the API alone is not enough: it answers with absolute file URLs, so
// the browser would still go to Wikimedia for every image. commons.js rewrites
// those onto this base, keeping the original host as the first path segment —
// see proxiedImageUrl for why the host cannot be assumed.
export const commonsFileBase = c.commonsFileBase || '';
export const mangroveApiUrl   = c.mangroveApiUrl   || 'https://api.mangrove.reviews';
// OSM notes API for hints (#1000, #1073). The browser posts to it directly,
// and only when the visitor presses Send. Empty disables the hint; the
// MapComplete link stays. `??`, not `||`: an explicit '' is the opt-out.
export const osmNotesUrl      = c.osmNotesUrl ?? 'https://api.openstreetmap.org';
// Client ID of the OAuth 2 application registered on the notes server
// (#1151). Hints are sent with the visitor's own OSM account, so without it
// there is no hint, only MapComplete. A client ID is bound to the redirect
// URIs registered with it, so there is no built-in default.
export const osmOauthClientId = c.osmOauthClientId || '';
// Whether the hint form is offered at all: notes server and login both set.
export const hintsEnabled     = !!(osmNotesUrl && osmOauthClientId);
// Base for Panoramax thumbnails and photos: '/ext/panoramax' in the
// container, which follows the endpoint's redirect server-side (#863), or the
// public API for `make dev`. Not the viewer: it is an iframe and stays on the
// provider's origin — see app/src/lib/panoramax.js.
export const panoramaxImageBase = c.panoramaxImageBase || 'https://api.panoramax.xyz';
