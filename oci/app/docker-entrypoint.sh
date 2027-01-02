#!/bin/sh
set -e

# App entrypoint — generates /usr/share/nginx/html/config.js from env vars,
# then starts nginx. Supports APP_MODE=standalone (default) and APP_MODE=hub.

APP_MODE="${APP_MODE:-standalone}"
WEBROOT="/usr/share/nginx/html"

# Sanitize string values interpolated into JS string literals.
# Strip anything that isn't safe for the expected value type to prevent
# single-quote breakout / code injection.
#
# safe_url keeps full URL syntax including query strings and fragments —
# Matrix links (https://matrix.to/#/#room:server) and wiki links with
# anchors are otherwise silently mangled. Quotes, backslashes, angle
# brackets and whitespace stay stripped, which is what makes the value
# safe inside a single-quoted JS string literal.
safe_url() { printf '%s' "$1" | tr -cd 'A-Za-z0-9:/.+_%~?#&=@,;-'; }

SAFE_API_BASE_URL=$(safe_url  "${API_BASE_URL:-}")
SAFE_REGISTRY_URL=$(safe_url  "${REGISTRY_URL:-}")
SAFE_WIKI_URL=$(safe_url      "${REGION_PLAYGROUND_WIKI_URL:-}")
SAFE_CHAT_URL=$(safe_url      "${REGION_CHAT_URL:-}")

# Language, country and state codes — letters, digits and hyphen cover BCP 47
# language tags, ISO 3166-1 alpha-2 and the opening_hours state identifiers.
safe_code() { printf '%s' "$1" | tr -cd 'A-Za-z0-9-'; }

SAFE_DEFAULT_LOCALE=$(safe_code "${DEFAULT_LOCALE:-}")
SAFE_REGION_LANG=$(safe_code    "${REGION_LANG:-de}")
SAFE_REGION_COUNTRY=$(safe_code "${REGION_COUNTRY:-de}")
# REGION_STATE is a code ('he', 'DE-HE') or a full state name — the
# opening_hours library keys holidays on names like "Thüringen" or
# "Baden-Württemberg", and other countries' names contain spaces and accents.
# safe_code stripped the umlauts, so two German states were unconfigurable
# (#878). Still an allow-list: ASCII letters, digits, space, dot, hyphen, and
# every non-ASCII byte (UTF-8 letters of any script; tr works on bytes). No
# quote, backslash, backtick, angle bracket or control character gets through.
safe_name() { printf '%s' "$1" | tr -cd 'A-Za-z0-9 .\200-\377-'; }
SAFE_REGION_STATE=$(safe_name   "${REGION_STATE:-}")

# Legal URLs — IMPRESSUM_URL / PRIVACY_URL override env vars take priority.
# If unset, construct from SITE_URL + path (assuming nginx serves the
# generated files at /legal/impressum and /legal/datenschutz).
SAFE_SITE_URL=$(safe_url "${SITE_URL:-}")
if [ -n "${IMPRESSUM_URL:-}" ]; then
    SAFE_IMPRESSUM_URL=$(safe_url "${IMPRESSUM_URL}")
elif [ -n "$SAFE_SITE_URL" ]; then
    SAFE_IMPRESSUM_URL="${SAFE_SITE_URL}/legal/impressum"
else
    SAFE_IMPRESSUM_URL="/legal/impressum"
fi
if [ -n "${PRIVACY_URL:-}" ]; then
    SAFE_PRIVACY_URL=$(safe_url "${PRIVACY_URL}")
elif [ -n "$SAFE_SITE_URL" ]; then
    SAFE_PRIVACY_URL="${SAFE_SITE_URL}/legal/datenschutz"
else
    SAFE_PRIVACY_URL="/legal/datenschutz"
fi


# ── Basemap ───────────────────────────────────────────────────────────────────
# Sanitisers. safe_tile_url keeps everything safe_url keeps plus braces, because
# an XYZ template is "{z}/{x}/{y}" and often carries a "{a-d}" subdomain group;
# stripping braces would silently turn a valid template into a broken literal.
safe_tile_url() { printf '%s' "$1" | tr -cd 'A-Za-z0-9:/.+_%~?#&=@,{}-'; }

# The proxy origin is never a template and is interpolated into generated nginx
# config, so it gets a much tighter set than a tile URL: no braces, no
# semicolons, nothing that could close a directive or open a block.
safe_origin() { printf '%s' "$1" | tr -cd 'A-Za-z0-9:/._-'; }

# require_origin <name> <value> — reject rather than strip. Everything else in
# this feature fails closed, and stripping fails quietly-wrong: userinfo
# (https://user:pw@host -> https://userpw) and IPv6 literals
# (http://[::1]:8080 -> http://::18080) both survive as a DIFFERENT origin that
# nginx then proxies to, with nothing in the logs saying so.
require_origin() {
    _name=$1 _val=$2
    [ "$(safe_origin "$_val")" = "$_val" ] || \
        die "$_name contains characters that are not valid in an origin (scheme://host[:port]), got: $_val"
}

# Attribution is operator-supplied HTML (it must carry <a href> links), so it
# cannot be reduced to an alphanumeric set. Single quotes and backslashes are
# stripped because the value is emitted inside a single-quoted JS literal, and
# newlines because they would break that literal across lines. The value is
# TRUSTED INPUT: it reaches the DOM via OpenLayers' attribution control.
safe_attribution() { printf '%s' "$1" | tr -d "'\\\\" | tr -d '\n\r'; }

die() { printf '[spieli] FATAL: %s\n' "$1" >&2; exit 1; }

# nginx size/time values: digits with an optional unit suffix. Validated rather
# than stripped, because stripping turns 4.5g into 45g — a tenfold cache
# ceiling the operator never asked for, with no error.
# Digits, then at most one unit letter. Written as "strip one optional trailing
# suffix, then require all digits" so multi-suffix values like 4gg or 90dd are
# rejected here with a clear message instead of surviving to a generic nginx
# parse error after the config has already been written.
check_nginx_unit() {
    _name=$1 _val=$2 _units=$3 _desc=$4
    case "$_val" in
        '') die "$_name must not be empty ($_desc)" ;;
    esac
    _digits=$_val
    case "$_val" in
        *[!0-9]) _digits=${_val%?}                    # drop a single trailing unit
                 _last=${_val#"$_digits"}
                 case "$_units" in *"$_last"*) ;; *) die "$_name has an unknown unit '$_last' ($_desc, got: $_val)" ;; esac ;;
    esac
    case "$_digits" in
        ''|*[!0-9]*) die "$_name must be digits with at most one unit suffix ($_desc, got: $_val)" ;;
    esac
}
check_nginx_size() { check_nginx_unit "$1" "$2" 'kKmMgG' 'k/m/g'; }
check_nginx_time() { check_nginx_unit "$1" "$2" 'smhdwMy' 's/m/h/d/w/M/y'; }

# Where the bundled style's tiles and sprites are fetched from. Today a public
# server; point it at your own tileserver later to stop using a public one.
# That is a TWO-step swap, not one: the style document carries the provider's
# own asset paths, so a differently-shaped tileserver also needs the style
# rebuilt against it (tools/build-basemap-style.py --source ... --asset-base
# /basemap). See docs/ops/basemap-and-services.md#basemap.
SAFE_BASEMAP_UPSTREAM="${BASEMAP_UPSTREAM:-https://tiles.openfreemap.org}"
require_origin BASEMAP_UPSTREAM "$SAFE_BASEMAP_UPSTREAM"
# Scheme first, THEN trim: trimming trailing slashes first eats the "//" out of
# a bare "https://" and reports it as a missing scheme, which sends the operator
# looking in the wrong place.
case "$SAFE_BASEMAP_UPSTREAM" in
    http://*|https://*) ;;
    *) die "BASEMAP_UPSTREAM must start with http:// or https:// (got: $SAFE_BASEMAP_UPSTREAM)" ;;
esac
_bm_scheme="${SAFE_BASEMAP_UPSTREAM%%://*}://"
_bm_hostport="${SAFE_BASEMAP_UPSTREAM#*://}"
while :; do case "$_bm_hostport" in */) _bm_hostport=${_bm_hostport%/} ;; *) break ;; esac; done
# An empty host parses as a URL prefix but proxies nowhere: nginx accepts the
# config and every asset 500s at request time.
case "$_bm_hostport" in
    ''|:*) die "BASEMAP_UPSTREAM has no host (got: $SAFE_BASEMAP_UPSTREAM)" ;;
esac
SAFE_BASEMAP_UPSTREAM="${_bm_scheme}${_bm_hostport}"
# Origin only — scheme://host[:port], no path. proxy_pass with a variable that
# carries a URI part REPLACES the request URI instead of appending to it, so a
# path here silently collapses every asset onto that one path: /basemap/planet
# and /basemap/sprites/... both arrive upstream as the path and nothing renders.
# Rejected rather than trimmed, because a path is a sign the operator expected
# prefixing and the result would not be what they asked for either way.
case "${SAFE_BASEMAP_UPSTREAM#*://}" in
    */*) die "BASEMAP_UPSTREAM must be an origin with no path (scheme://host[:port]), got: $SAFE_BASEMAP_UPSTREAM. The bundled style already carries the provider's own paths; to target a differently-shaped tileserver, rebuild the style against it: tools/build-basemap-style.py --source <its style URL> --asset-base /basemap" ;;
esac

# OSM notes API for hints (#1000, #1073). Not proxied: the browser posts to
# it directly, and only when the visitor presses Send, so opening the map
# never contacts it. Notes are sent with the visitor's own OSM account since
# #1151, so a proxy would gain nothing and would put every visitor's token
# through this server. Empty means the public API; false/off turns the hint
# off (the MapComplete link stays). Origin only, like BASEMAP_UPSTREAM: the client
# appends /api/0.6/notes itself.
# Case-insensitive like ext_enabled for the PROXY_* switches: False and OFF
# turn it off, True and ON mean the default, rather than dying as a bad URL.
case "$(printf '%s' "${OSM_NOTES_URL:-}" | tr '[:upper:]' '[:lower:]')" in
    false|off|0|no)     SAFE_OSM_NOTES_URL="" ;;
    ''|true|on|1|yes)   SAFE_OSM_NOTES_URL="https://api.openstreetmap.org" ;;
    *)                  SAFE_OSM_NOTES_URL="${OSM_NOTES_URL%/}" ;;
esac
if [ -n "$SAFE_OSM_NOTES_URL" ]; then
    require_origin OSM_NOTES_URL "$SAFE_OSM_NOTES_URL"
    case "$SAFE_OSM_NOTES_URL" in
        https://*) ;;
        *) die "OSM_NOTES_URL must start with https:// (got: $SAFE_OSM_NOTES_URL)" ;;
    esac
    case "${SAFE_OSM_NOTES_URL#https://}" in
        ''|:*|*/*) die "OSM_NOTES_URL must be an origin with no path (https://host[:port]), got: $SAFE_OSM_NOTES_URL" ;;
    esac
fi

# OAuth 2 client for hints (#1151): the client ID of a public (not
# confidential) application with scope write_notes, registered on the notes
# server with https://<this origin>/osm-login.html as a redirect URI. Without
# it no hint is offered, only MapComplete. No default: a client ID only works
# on the origins registered with it, so a built-in one would fail on every
# other instance at OSM's authorize step.
SAFE_OSM_OAUTH_CLIENT_ID="${OSM_OAUTH_CLIENT_ID:-}"
if [ -n "$SAFE_OSM_OAUTH_CLIENT_ID" ]; then
    case "$SAFE_OSM_OAUTH_CLIENT_ID" in
        *[!A-Za-z0-9_-]*) die "OSM_OAUTH_CLIENT_ID may contain only letters, digits, _ and - (got: $SAFE_OSM_OAUTH_CLIENT_ID)" ;;
    esac
    if [ "${#SAFE_OSM_OAUTH_CLIENT_ID}" -lt 20 ] || [ "${#SAFE_OSM_OAUTH_CLIENT_ID}" -gt 128 ]; then
        die "OSM_OAUTH_CLIENT_ID must be 20 to 128 characters long (got ${#SAFE_OSM_OAUTH_CLIENT_ID})"
    fi
fi
# Where the login and the token exchange run. The public API lives on its own
# host while OAuth runs on the website's; every other server (the dev sandbox,
# a self-hosted one) serves both from one origin. Same rule as osmWebOrigin in
# app/src/lib/osmNotes.js. Empty unless hints are on, which needs both values.
SAFE_OSM_AUTH_ORIGIN=""
if [ -n "$SAFE_OSM_NOTES_URL" ] && [ -n "$SAFE_OSM_OAUTH_CLIENT_ID" ]; then
    case "$SAFE_OSM_NOTES_URL" in
        https://api.openstreetmap.org) SAFE_OSM_AUTH_ORIGIN="https://www.openstreetmap.org" ;;
        *)                             SAFE_OSM_AUTH_ORIGIN="$SAFE_OSM_NOTES_URL" ;;
    esac
fi

SAFE_BASEMAP_URL=$(safe_tile_url "${BASEMAP_URL:-}")
SAFE_BASEMAP_STYLE_URL=$(safe_tile_url "${BASEMAP_STYLE_URL:-}")

# Did the OPERATOR configure a source? Recorded before the default below is
# injected, because the attribution rule is about an operator pointing at a
# provider whose credit we cannot know — not about spieli's own bundled style,
# which ships with a matching default credit.
# Written as an `if` rather than `A || B && C`: that form is the canonical
# mixed-||/&& trap (it groups as (A||B)&&C, but reads as A||(B&&C)), and under
# `set -e` its exit status when nothing is configured depends on how the shell
# scopes AND-OR lists.
BASEMAP_SOURCE_CONFIGURED=""
if [ -n "$SAFE_BASEMAP_URL" ] || [ -n "$SAFE_BASEMAP_STYLE_URL" ]; then
    BASEMAP_SOURCE_CONFIGURED=1
fi

# Unless the operator names a style, serve the same-origin variant: its assets
# all resolve under /basemap/, so the browser never contacts the upstream and
# the cache absorbs the load. style.json (public URLs) exists for `make dev`,
# which has no nginx to proxy through.
if [ -z "$SAFE_BASEMAP_STYLE_URL" ] && [ -z "$SAFE_BASEMAP_URL" ]; then
    if [ -f "$WEBROOT/basemap/style.local.json" ]; then
        SAFE_BASEMAP_STYLE_URL="/basemap/style.local.json"
    else
        # Everything else in this feature fails closed. Silently dropping back
        # to style.json would send every visitor to the upstream directly while
        # the docs promise the opposite, with nothing in the logs.
        die "app/public/basemap/style.local.json is missing from the image. It is a build artefact — run 'make basemap-style'. Refusing to fall back to the upstream-pointing style, which would send every visitor to a third party."
    fi
fi
SAFE_BASEMAP_ATTRIBUTION=$(safe_attribution "${BASEMAP_ATTRIBUTION:-}")
# Four comma-separated numbers, nothing else. Validated rather than trusted
# because the value is emitted into a JS literal; the frontend ignores a
# malformed bbox, so a typo costs the notice rather than the map.
SAFE_BASEMAP_COVERAGE_BBOX=$(printf '%s' "${BASEMAP_COVERAGE_BBOX:-}" | tr -cd '0-9.,+-')

# host_of <url> — the host a browser would contact, or empty for a same-origin
# path. Handles scheme-relative URLs, ports, userinfo and {a-d} subdomain groups.
host_of() {
    case "$1" in
        # //host must be tested BEFORE /path: a case statement takes the first
        # match, so with /* first the //* branch is unreachable and a
        # scheme-relative third-party URL is reported as same-origin.
        //*) _h=${1#//} ;;
        /*) printf '' ; return ;;
        *://*) _h=${1#*://} ;;
        *) _h=$1 ;;
    esac
    _h=${_h%%/*}          # strip path
    _h=${_h##*@}          # strip userinfo
    _h=${_h%%\?*}         # strip query
    case "$_h" in \{*\}.*) _h=${_h#*\}.} ;; esac   # strip {a-d}. subdomain group
    _h=${_h%%:*}          # strip port
    printf '%s' "$_h"
}

# origin_of <url> — "scheme://host[:port]" for an absolute URL, "host[:port]"
# for a scheme-relative one, empty for a same-origin path.
#
# Deliberately NOT host_of(), whose consumer is the human-readable privacy page
# and which drops both scheme and port. Both matter here and in opposite
# directions: a CSP host-source with no port matches only the scheme's default
# port, and one with no scheme matches only the document's own scheme. So
# reducing http://lab.internal:3000 to lab.internal yields a policy that blocks
# the backend it was added for twice over — wrong port, and no http on an
# https-served page.
origin_of() {
    case "$1" in
        # //host must be tested BEFORE /path. A `case` takes the first match, so
        # with /* first the //* branch is unreachable and a scheme-relative URL
        # is misread as same-origin — the same trap host_of() documents, and one
        # this function reintroduced on its first draft.
        //*) _o=${1#//}; _o=${_o%%/*}; _o=${_o##*@}; printf '%s' "$_o" ;;
        ''|/*) ;;                       # same-origin: 'self' already covers it
        *://*) _o=${1#*://}; _o=${_o%%/*}; _o=${_o##*@}
               printf '%s://%s' "${1%%://*}" "$_o" ;;
        *) _o=${1%%/*}; _o=${_o##*@}; printf '%s' "$_o" ;;
    esac
}

# style_asset_hosts <style-url> — third-party hosts referenced INSIDE a style
# document (sources[*].url/tiles, sprite, glyphs), for a style this instance
# serves itself. A same-origin style URL says nothing about where the style then
# sends the browser: the bundled style.json is served from /basemap/ but points
# its tiles, glyphs and sprites at the upstream host. Checking only the URL's
# own host therefore misses the bypass entirely.
style_asset_hosts() {
    case "$1" in
        /*) _f="${WEBROOT}$1" ;;
        *) return ;;                 # remote style: its own host already counts
    esac
    [ -f "$_f" ] || return
    # Deliberately a text scan rather than a JSON parse: there is no jq in the
    # runtime image, and any http(s) URL in a style document is an asset the
    # browser will fetch, whichever key it hangs off.
    grep -o 'https\?://[A-Za-z0-9._-]*' "$_f" 2>/dev/null \
        | sed -e 's#^https\?://##' | sort -u | tr '\n' ' '
}

# style_asset_origins <style-url> — the same scan as style_asset_hosts, but
# emitting full ORIGINS (scheme, host and port) instead of bare hosts.
#
# Two functions rather than one, because their consumers want opposite things.
# style_asset_hosts feeds the privacy page's service table, which reads better
# as "tiles.openfreemap.org" than as "https://tiles.openfreemap.org". A CSP
# host-source is not so forgiving: with no port it matches only the scheme's
# default port, and with no scheme only the document's own scheme. So a
# tileserver on :8080, or one reached over http from an https-served page, is
# BLOCKED by a policy built from bare hosts — the map goes blank on a
# deployment whose configuration we understood perfectly.
#
# Note the character class here includes ':' where the other one does not.
# That single omission is what dropped the port before anything else saw it.
style_asset_origins() {
    case "$1" in
        /*) _f="${WEBROOT}$1" ;;
        *) return ;;                 # remote style: its own origin already counts
    esac
    [ -f "$_f" ] || return
    grep -o 'https\?://[A-Za-z0-9._:-]*' "$_f" 2>/dev/null \
        | sed -e 's#/*$##' | sort -u | tr '\n' ' '
}

# Attribution is a licence obligation, not decoration. Showing the built-in
# default credit over another provider's tiles is exactly the failure the spec
# forbids, so a configured source without a matching attribution is a
# configuration error rather than something to paper over with a default.
if [ -n "$BASEMAP_SOURCE_CONFIGURED" ]; then
    [ -n "$SAFE_BASEMAP_ATTRIBUTION" ] || \
        die "BASEMAP_ATTRIBUTION must be set when BASEMAP_URL or BASEMAP_STYLE_URL is configured. Attribution is a licence obligation; refusing to display one provider's attribution over another's tiles."
fi

# BASEMAP_PROXY: serve tiles from this instance instead of sending the visitor
# to the provider. The upstream origin and the tile path are both DERIVED from
# BASEMAP_URL rather than configured separately — two variables that must agree
# about one provider is a defect generator, and the mismatch is what made the
# previously documented example unusable.
BASEMAP_PROXY_ENABLED=""
case "$(printf '%s' "${BASEMAP_PROXY:-}" | tr 'A-Z' 'a-z')" in
    1|true|yes|on) BASEMAP_PROXY_ENABLED=1 ;;
    ''|0|false|no|off) ;;
    *) die "BASEMAP_PROXY must be true or false (got: ${BASEMAP_PROXY})" ;;
esac

BASEMAP_PROXY_ORIGIN=""
BASEMAP_TILE_PATH=""
if [ -n "$BASEMAP_PROXY_ENABLED" ]; then
    [ -n "$SAFE_BASEMAP_URL" ] || \
        die "BASEMAP_PROXY is enabled but BASEMAP_URL is not set. The proxy derives both its upstream and its tile path from BASEMAP_URL."

    case "$SAFE_BASEMAP_URL" in
        http://*|https://*) ;;
        *) die "BASEMAP_URL must start with http:// or https:// to be proxied (got: $SAFE_BASEMAP_URL)" ;;
    esac

    # Split scheme://host/path. The {a-d} subdomain group is dropped: the proxy
    # is a single client, so sharding across CDN aliases buys nothing.
    _scheme=${SAFE_BASEMAP_URL%%://*}
    _rest=${SAFE_BASEMAP_URL#*://}
    _hostport=${_rest%%/*}
    _path=${_rest#*/}
    [ "$_path" = "$_rest" ] && _path=""
    case "$_hostport" in \{*\}.*) _hostport=${_hostport#*\}.} ;; esac

    BASEMAP_PROXY_ORIGIN=$(safe_origin "${_scheme}://${_hostport}")
    BASEMAP_PROXY_ORIGIN=${BASEMAP_PROXY_ORIGIN%/}
    BASEMAP_TILE_PATH="$_path"

    [ -n "$BASEMAP_TILE_PATH" ] || \
        die "BASEMAP_URL has no path to proxy (got: $SAFE_BASEMAP_URL)"

    # Split any query string off the path. It stays server-side and is
    # re-attached by nginx, so a provider key in BASEMAP_URL never reaches the
    # browser — which is the one thing proxying can do for a keyed provider
    # that direct delivery cannot.
    BASEMAP_TILE_QUERY=""
    case "$BASEMAP_TILE_PATH" in
        *\?*) BASEMAP_TILE_QUERY=${BASEMAP_TILE_PATH#*\?}
              BASEMAP_TILE_PATH=${BASEMAP_TILE_PATH%%\?*} ;;
    esac

    # The frontend now asks this instance for tiles, preserving the provider's
    # own path shape — so a {z}/{y}/{x} provider keeps its axis order and a
    # non-.png extension still works.
    SAFE_BASEMAP_URL="/tiles/${BASEMAP_TILE_PATH}"

    # A remote style would bypass the proxy entirely: the frontend prefers the
    # style, fetches it and its tiles, glyphs and sprites straight from the
    # third party, and the privacy page would then claim nobody was contacted.
    # Fail closed. A same-origin style is fine and is the supported way to run
    # vector tiles without a third party.
    if [ -n "$SAFE_BASEMAP_STYLE_URL" ]; then
        _style_host=$(host_of "$SAFE_BASEMAP_STYLE_URL")
        if [ -n "$_style_host" ]; then
            die "BASEMAP_PROXY is enabled but BASEMAP_STYLE_URL points at a third party ($_style_host). The style takes precedence over the proxy, so tiles, glyphs and sprites would be fetched directly and the proxy would sit unused. Vendor the style locally (tools/build-basemap-style.py --asset-base) or unset BASEMAP_PROXY."
        fi
        # A same-origin style URL is not enough: the document's own asset hosts
        # decide where the browser actually goes.
        _asset_hosts=$(style_asset_hosts "$SAFE_BASEMAP_STYLE_URL")
        if [ -n "$_asset_hosts" ]; then
            die "BASEMAP_PROXY is enabled but the style at $SAFE_BASEMAP_STYLE_URL still points its tiles, glyphs or sprites at: ${_asset_hosts}. The style takes precedence over the proxy, so every visitor would fetch those directly and the proxy would sit unused. Rebuild the style same-origin with: tools/build-basemap-style.py --asset-base /basemap --out app/public/basemap/style.local.json"
        fi
    fi
fi

# The host(s) the visitor's browser actually contacts, for the privacy page.
# The style wins over the raster URL, matching app/src/lib/config.js.
#
# NOTE for whoever consumes this (the privacy-page work in #826): read
# BASEMAP_TILE_PROVIDER_STATE first, never the host list alone. An empty list
# means two opposite things, and the common case is now the good one:
#
#   none     nobody is contacted — the browser only ever talks to this origin.
#            This is the DEFAULT deployment (bundled same-origin style) and
#            proxied delivery. Say so plainly; do not hedge it as "unknown".
#   hosts    BASEMAP_TILE_PROVIDER_HOST is a SPACE-SEPARATED LIST of hosts the
#            browser contacts — not a single host, because a style document can
#            reference several. Render it as a list.
#   unknown  a style is configured but its document could not be read, so where
#            it sends the browser cannot be determined. Never render this as
#            "no third party contacted".
BASEMAP_TILE_PROVIDER_HOST=""
BASEMAP_TILE_PROVIDER_STATE="none"
# The same set of places, expressed as CSP sources: full origins, scheme and
# port intact. Computed here rather than derived from
# BASEMAP_TILE_PROVIDER_HOST, because that value has already lost both.
BASEMAP_CSP_SOURCES=""
if [ -z "$BASEMAP_PROXY_ENABLED" ]; then
    # SAFE_BASEMAP_STYLE_URL is always set by this point (operator-set, or
    # defaulted to the bundled style above, or the entrypoint has already died),
    # so there is no "nothing configured" case left to handle here.
    _basemap_effective="${SAFE_BASEMAP_STYLE_URL:-$SAFE_BASEMAP_URL}"
    BASEMAP_TILE_PROVIDER_HOST=$(host_of "$_basemap_effective")
    # An XYZ template can carry a {a-d} subdomain group, which origin_of does
    # not strip because it is not a URL feature. host_of does strip it, so the
    # group is removed before the origin is taken.
    BASEMAP_CSP_SOURCES=$(origin_of "$(printf '%s' "$_basemap_effective" | sed -e 's#\({[a-z0-9-]*}\)\.##')")
    if [ -n "$BASEMAP_TILE_PROVIDER_HOST" ]; then
        BASEMAP_TILE_PROVIDER_STATE="hosts"
    elif [ -n "$SAFE_BASEMAP_STYLE_URL" ]; then
        # A same-origin style still sends the browser wherever its assets live,
        # so reporting "no third party" from an empty host would put a false
        # statement on the privacy page. Read the document's own hosts.
        _style_file="${WEBROOT}${SAFE_BASEMAP_STYLE_URL%%\?*}"
        if [ -f "$_style_file" ]; then
            BASEMAP_TILE_PROVIDER_HOST=$(style_asset_hosts "$SAFE_BASEMAP_STYLE_URL" | sed 's/ *$//')
            BASEMAP_CSP_SOURCES=$(style_asset_origins "$SAFE_BASEMAP_STYLE_URL" | sed 's/ *$//')
            if [ -n "$BASEMAP_TILE_PROVIDER_HOST" ]; then
                BASEMAP_TILE_PROVIDER_STATE="hosts"
            fi
        else
            BASEMAP_TILE_PROVIDER_STATE="unknown"
        fi
    fi
fi

BASEMAP_CACHE_MAX_SIZE="${BASEMAP_CACHE_MAX_SIZE:-4g}"
# keys_zone holds roughly 8000 keys per MB and binds before disk does: a large
# max_size behind a small keys_zone yields a cache that stays almost empty.
BASEMAP_CACHE_KEYS_ZONE="${BASEMAP_CACHE_KEYS_ZONE:-64m}"
BASEMAP_CACHE_INACTIVE="${BASEMAP_CACHE_INACTIVE:-90d}"
check_nginx_size BASEMAP_CACHE_MAX_SIZE   "$BASEMAP_CACHE_MAX_SIZE"
check_nginx_size BASEMAP_CACHE_KEYS_ZONE  "$BASEMAP_CACHE_KEYS_ZONE"
check_nginx_time BASEMAP_CACHE_INACTIVE   "$BASEMAP_CACHE_INACTIVE"

# The upstream sees one client per stack. Naming only the project would make 16
# federated backends indistinguishable and their operators uncontactable, which
# is the opposite of the "be a good citizen" intent — so include SITE_URL when
# it is set. Quotes and backslashes are already stripped by safe_url, and the
# value is interpolated into a double-quoted nginx string.
BASEMAP_CACHE_UA="spieli/basemap-cache (+https://github.com/mfuhrmann/spieli)"
if [ -n "$SAFE_SITE_URL" ]; then
    BASEMAP_CACHE_UA="spieli/basemap-cache (+https://github.com/mfuhrmann/spieli; ${SAFE_SITE_URL})"
fi

# ── Bundled-style asset cache (/basemap/) ─────────────────────────────────────
# Everything the bundled style references lives under /basemap/, so the visitor
# only ever talks to this origin. Vendored files (the style itself, the fonts)
# are served from disk; tiles and sprites fall through to the upstream and are
# cached — which is as much about not hammering a donation-funded public server
# as it is about the visitor's privacy.
#
# The upstream half only exists when the effective style actually routes the
# browser through /basemap/. An operator running a third-party style has the
# browser fetching assets from that provider directly, so a live proxy and a
# 4 GB cache zone pointed at tiles.openfreemap.org would sit there unused,
# reachable, and contradicting what the deployment actually does.
BASEMAP_ASSETS_LOCAL=""
case "$SAFE_BASEMAP_STYLE_URL" in
    /basemap/*) BASEMAP_ASSETS_LOCAL=1 ;;
esac

# Header block shared by both variants of the /basemap/ prefix location. ^~ is
# load-bearing: nginx evaluates regex locations before plain prefixes, so
# without it the static-asset block (~* \.(js|css|png|...)$) claims every .png
# under /basemap/ and answers try_files ... =404. That silently breaks the
# sprite sheet and the whole ne2_shaded source while the map still renders,
# because most icon layers are dropped from the tuned style.
#
# That same short-circuit means the static block no longer sets cache headers
# on the files vendored here, so they are set below instead. The style document
# gets a deliberately SHORT ttl: its URL is stable across image rebuilds but its
# content is not, so a long cache would pin a stale style — and with it a stale
# upstream build id — in returning visitors' browsers.
_bm_disk_block=$(cat <<'BMDISK'
location ^~ /basemap/ {
    add_header Cache-Control "public, max-age=300" always;
BMDISK
)
_bm_disk_immutable=$(cat <<'BMIMM'

    # Vendored content that only ever changes together with its filename. Kept
    # =404 rather than falling through: nothing under /basemap/ with these
    # extensions comes from the tile server, so a miss here is a missing build
    # artefact, and relaying it upstream would turn every page load into a
    # request the upstream can only answer with a 404 of its own.
    location ~* ^/basemap/.+\.(?:woff2?|css|svg)$ {
        add_header Cache-Control "public, max-age=31536000, immutable" always;
        try_files $uri =404;
    }
}
BMIMM
)

if [ -n "$BASEMAP_ASSETS_LOCAL" ]; then
cat > /etc/nginx/basemap-location.conf <<BMEOF
# Generated by docker-entrypoint.sh.
${_bm_disk_block}
    # Vendored files (the style document, the UI webfonts) are served from
    # disk; everything else falls through to the cached upstream.
    try_files \$uri @basemap_upstream;
${_bm_disk_immutable}

location @basemap_upstream {
    # A character class is not a shape constraint. Filtering only the
    # CHARACTERS made this a general caching relay for the whole upstream
    # origin — GET /basemap/styles/bright returned 200 with 48 KB, a path the
    # style never asks for — so anyone could pull and cache arbitrary upstream
    # paths through this instance, evicting real tiles and doing it under our
    # own truthful User-Agent. Constrain the SHAPE the way the sibling /tiles/
    # block does: an asset extension, or a single extension-less segment for
    # the TileJSON pointer.
    #
    # Spaces are in the class because MapLibre glyph fontstacks contain them
    # ("Noto Sans Regular") and nginx percent-DECODES \$uri before this runs, so
    # a class without a space rejects every glyph range.
    if (\$uri !~ "^/basemap/(?:[A-Za-z0-9 /_.@,+%~-]+\.(?:pbf|mvt|png|jpg|jpeg|webp|avif|json)|[A-Za-z0-9_.@~-]+)\$") { return 404; }
    # No basemap asset carries a query string, but args DO enter the default
    # proxy_cache_key — so ?1, ?2, ?3 … is an unbounded cache-fill vector that
    # evicts real tiles while every request looks individually legitimate.
    if (\$is_args) { return 404; }
    limit_except GET { deny all; }
    # Same reasoning as /tiles/: the z/x/y stream is a per-visitor record of
    # what they looked at, so it is not written to disk here. Note this covers
    # access_log only — error_log still records the proxied URI when an
    # upstream request fails.
    access_log off;

    set \$bm_upstream ${SAFE_BASEMAP_UPSTREAM};
    # /basemap/<path> maps 1:1 onto <upstream>/<path>; the style build strips
    # only the origin, so no mapping has to be reversed here.
    #
    # proxy_pass with a variable and NO URI part forwards the rewritten URI:
    # the "break" ends rewrite processing but keeps the new \$uri, which is what
    # proxy_pass then uses. (Verified against a stub upstream: it receives
    # /planet, not /basemap/planet.)
    rewrite ^/basemap/(.*)\$ /\$1 break;
    proxy_pass \$bm_upstream;

    proxy_http_version 1.1;
    proxy_ssl_server_name on;
    proxy_ssl_name \$proxy_host;

    # Identifies the project AND this instance, so the upstream can tell the
    # federation's backends apart and reach the operator rather than seeing
    # anonymous load from N indistinguishable caches.
    proxy_set_header User-Agent      "${BASEMAP_CACHE_UA}";
    proxy_set_header Host            \$proxy_host;
    proxy_set_header Referer         "";
    proxy_set_header Cookie          "";
    proxy_set_header Accept-Language "";
    proxy_set_header X-Forwarded-For "";
    # sub_filter cannot operate on a compressed body, but that is only needed
    # for the TileJSON document. Clearing it for everything would send and store
    # every vector tile uncompressed — measured at roughly a third more bytes,
    # paid twice: on the upstream fetch this feature exists to be polite about,
    # and again on delivery. \$bm_accept_encoding is empty only for the
    # TileJSON shapes.
    proxy_set_header Accept-Encoding \$bm_accept_encoding;
    proxy_hide_header Set-Cookie;

    # The openmaptiles source is a TileJSON endpoint whose response carries
    # ABSOLUTE upstream tile URLs. Proxying the document is not enough — without
    # this the browser reads those URLs and goes straight to the upstream,
    # defeating both the cache and the same-origin property.
    #
    # text/plain is in the type list because a self-hosted tileserver may serve
    # TileJSON with a laxer Content-Type, and a sub_filter that silently does
    # not run looks exactly like one that did.
    sub_filter_types application/json text/plain;
    sub_filter_once off;
    sub_filter "${SAFE_BASEMAP_UPSTREAM}/" "/basemap/";
    # Same origin written protocol-relative.
    sub_filter "//${SAFE_BASEMAP_UPSTREAM#*://}/" "/basemap/";

    proxy_cache basemap;
    # NOTE: these are a FLOOR, not a policy. A response's own Cache-Control or
    # Expires takes priority over proxy_cache_valid in nginx, and the default
    # upstream sends one on everything (86400 on the TileJSON pointer,
    # 315360000 on tiles), so in the default deployment these values are only
    # reached by an upstream that sends no freshness headers at all. That is
    # deliberate: the upstream knows which of its own documents rotate, and
    # second-guessing it is how the pointer ends up outliving its build.
    proxy_cache_valid 200 30d;
    proxy_cache_valid 404 5m;
    proxy_cache_revalidate on;
    # A Set-Cookie or Vary from the upstream would otherwise make the response
    # uncacheable outright — a silently useless cache in front of the server
    # this exists to spare. Neither is meaningful for a tile: the request
    # carries no cookie (cleared above) and Accept-Encoding is a pure function
    # of the path, so nothing varies per visitor.
    proxy_ignore_headers Set-Cookie Vary;
    # Collapse duplicate misses into one upstream request, and keep serving
    # from cache through an upstream outage rather than amplifying it. The
    # background update is what makes "stale while updating" refresh out of
    # band instead of making one unlucky visitor wait for the upstream.
    proxy_cache_lock on;
    proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
    proxy_cache_background_update on;

    proxy_connect_timeout 5s;
    proxy_read_timeout   20s;

    proxy_hide_header X-Content-Type-Options;
    proxy_hide_header Referrer-Policy;
    proxy_hide_header Permissions-Policy;
    proxy_hide_header Content-Security-Policy;
    proxy_hide_header Cache-Control;
    add_header X-Content-Type-Options  "nosniff"                          always;
    add_header Referrer-Policy         "strict-origin-when-cross-origin"  always;
    add_header Permissions-Policy      "geolocation=(self)"               always;
    add_header Content-Security-Policy "default-src 'none'; img-src 'self' data:; sandbox" always;
    # Long-lived for content-addressed tiles, short for the mutable TileJSON
    # pointer, no-store for failures. See the maps in 09-basemap-cache.conf for
    # why this is keyed on \$status and \$request_uri and not on \$upstream_*.
    add_header Cache-Control \$bm_cache_control always;

    # A redirect would hand the browser an absolute upstream URL, undoing both
    # the cache and the same-origin property.
    proxy_redirect ~^https?://[^/]+/(.*)\$ /basemap/\$1;
}
BMEOF

cat > /etc/nginx/conf.d/09-basemap-cache.conf <<BMCEOF
# Generated by docker-entrypoint.sh. http-context directives for the style cache.
proxy_cache_path /var/cache/nginx/basemap levels=2:2 keys_zone=basemap:${BASEMAP_CACHE_KEYS_ZONE}
                 max_size=${BASEMAP_CACHE_MAX_SIZE} inactive=${BASEMAP_CACHE_INACTIVE} use_temp_path=off;

# Compression is disabled only for the TileJSON document, where sub_filter has
# to read the body. Tiles keep their gzip.
# Keyed on \$request_uri, not \$uri: the location rewrites \$uri to strip the
# /basemap/ prefix before this is read, so a \$uri pattern silently never
# matches — the TileJSON then arrives gzipped, sub_filter cannot run on it, and
# the browser is handed absolute upstream tile URLs while everything still
# looks fine.
# Two shapes, because "the TileJSON pointer" is not one shape across servers:
# OpenFreeMap serves it extension-less (/planet), tileserver-gl serves it as
# /data/<id>.json.
map \$request_uri \$bm_accept_encoding {
    default                   "gzip";
    "~^/basemap/[^.?]+\$"      "";
    "~^/basemap/[^?]+\.json\$" "";
}

# What the VISITOR's browser is told to do. Keyed on \$request_uri and \$status,
# never on \$upstream_status or \$upstream_http_*: those are EMPTY on a cache
# hit, so a status-keyed map falls to its default on every hit — which served
# cached 404s with a 30-day max-age, the exact opposite of the intent.
map \$request_uri \$bm_cache_control_ttl {
    # Tiles and sprites are content-addressed: the path carries the build id.
    default                   "public, max-age=2592000";
    # The TileJSON pointer NAMES that build id and rotates when it does.
    # Pinning it past the rotation leaves the browser asking for tile paths
    # that no longer exist, and the map goes blank with nothing in the logs.
    "~^/basemap/[^.?]+\$"      "public, max-age=86400";
    "~^/basemap/[^?]+\.json\$" "public, max-age=86400";
}
map \$status \$bm_cache_control {
    default  \$bm_cache_control_ttl;
    "~^[45]" "no-store";
}
BMCEOF
mkdir -p /var/cache/nginx/basemap
else
# No same-origin style: /basemap/ still serves what is vendored in the image
# (the macro-tier world outline, the style documents themselves), but nothing
# is proxied and no cache zone is allocated.
cat > /etc/nginx/basemap-location.conf <<BMEOF
# Generated by docker-entrypoint.sh — disk only. The configured style does not
# route the browser through /basemap/, so there is nothing to proxy or cache.
${_bm_disk_block}
    try_files \$uri =404;
${_bm_disk_immutable}
BMEOF
: > /etc/nginx/conf.d/09-basemap-cache.conf
fi

# ── Basemap proxy nginx config ────────────────────────────────────────────────
# Both files are always written so the include in nginx.conf never fails.

if [ -n "$BASEMAP_PROXY_ENABLED" ]; then
    # NOTE: this lives on the container's writable layer, so it is discarded on
    # every image rebuild. Mount a volume at /var/cache/nginx/tiles to persist.
    # The same applies to /var/cache/nginx/basemap above — and matters more
    # there, since that cache is on by default and an upgrade sweep across
    # stacks otherwise sends every one of them cold at the upstream.
    mkdir -p /var/cache/nginx/tiles
    cat > /etc/nginx/conf.d/10-tiles-cache.conf <<CACHEEOF
# Generated by docker-entrypoint.sh. http-context directives for the tile cache.
proxy_cache_path /var/cache/nginx/tiles levels=2:2 keys_zone=tiles:${BASEMAP_CACHE_KEYS_ZONE}
                 max_size=${BASEMAP_CACHE_MAX_SIZE} inactive=${BASEMAP_CACHE_INACTIVE} use_temp_path=off;
CACHEEOF

    cat > /etc/nginx/tiles-location.conf <<TILEEOF
# Generated by docker-entrypoint.sh — proxied basemap delivery.
# The capture is deliberately shaped like a tile path rather than a catch-all:
# an unconstrained (.*) would let anyone fetch and cache arbitrary paths from
# the upstream origin through this instance, evicting real tiles.
location ~ ^/tiles/(?<tile_path>[A-Za-z0-9/_.@,+%~-]+\.(?:png|jpg|jpeg|webp|avif|pbf|mvt))\$ {
    # Access logging is OFF deliberately, and this is a correctness property
    # rather than a tuning choice. Proxying moves the visitor's tile stream
    # onto this server; at high zoom that z/x/y sequence is not metadata about
    # what they viewed, it IS what they viewed. Logging it would build a
    # per-visitor location trail on the operator's disk, which is worse than
    # the third-party delivery proxying replaces. Errors are still logged.
    access_log off;

    limit_except GET { deny all; }

    # The upstream URI is built explicitly here because this location has to
    # re-attach the provider's query string and reorder nothing else.
    #
    # The rule, since the sibling /basemap/ block relies on the other half of
    # it: when proxy_pass carries a variable and NO URI part, nginx forwards
    # the CURRENT \$uri — which includes the location prefix, so a bare
    # proxy_pass here would send /tiles/... upstream and get a 404 with nothing
    # in the error log. A "rewrite ... break" does change \$uri and therefore
    # does take effect; that is how @basemap_upstream strips its own prefix.
    # (A URI part on the variable is different again: it REPLACES the request
    # URI, which is why BASEMAP_UPSTREAM is rejected if it carries a path.)
    set \$tiles_upstream ${BASEMAP_PROXY_ORIGIN};
    proxy_pass \$tiles_upstream/\$tile_path${BASEMAP_TILE_QUERY:+?${BASEMAP_TILE_QUERY}};

    # A variable in proxy_pass defers DNS to the resolver above, and nginx then
    # omits SNI unless told otherwise. Tile providers are CDN-hosted and
    # virtual-hosted, so without these the handshake lands on a default vhost.
    proxy_http_version 1.1;
    proxy_ssl_server_name on;
    proxy_ssl_name \$proxy_host;

    # The operator's server is the client here, not a browser, so it identifies
    # itself and forwards nothing that identifies the visitor. Cookie must be
    # cleared with proxy_set_header: proxy_hide_header only filters RESPONSE
    # headers, so it would leave the visitor's cookies going upstream.
    proxy_set_header User-Agent      "spieli/basemap-proxy (+https://github.com/mfuhrmann/spieli)";
    proxy_set_header Host            \$proxy_host;
    proxy_set_header Referer         "";
    proxy_set_header Cookie          "";
    proxy_set_header Accept-Language "";
    proxy_set_header X-Forwarded-For "";
    proxy_hide_header Set-Cookie;

    proxy_cache tiles;
    proxy_cache_valid 200 30d;
    proxy_cache_valid 404 1h;
    proxy_cache_revalidate on;
    proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
    proxy_cache_lock on;

    # No fallback to direct delivery exists anywhere: if the upstream is
    # unreachable the tile fails and the map renders without a basemap. A
    # fallback would leak exactly the addresses proxying was enabled to
    # protect, at the moment something is already wrong.
    proxy_connect_timeout 5s;
    proxy_read_timeout   20s;

    # Upstreams set their own copies of these, which would otherwise be passed
    # through and appear alongside ours as duplicate response headers.
    proxy_hide_header X-Content-Type-Options;
    proxy_hide_header Referrer-Policy;
    proxy_hide_header Permissions-Policy;
    proxy_hide_header Content-Security-Policy;
    proxy_hide_header Cache-Control;

    # add_header does not inherit into a level that declares its own, so the
    # server-level security headers are repeated here rather than silently
    # dropped for tile responses. Cache-Control is set once (no 'expires').
    add_header X-Content-Type-Options    "nosniff"                          always;
    add_header Referrer-Policy           "strict-origin-when-cross-origin"  always;
    add_header Permissions-Policy        "geolocation=(self)"               always;
    add_header Content-Security-Policy    "default-src 'none'; img-src 'self' data:; sandbox" always;
    add_header Cache-Control             "public, max-age=2592000"          always;
}
TILEEOF
else
    printf '# Basemap proxying disabled (BASEMAP_PROXY unset or false).\n' \
        > /etc/nginx/tiles-location.conf
    rm -f /etc/nginx/conf.d/10-tiles-cache.conf
fi


# ── External-service proxies (/ext/) ──────────────────────────────────────────
# The remaining third parties the visitor's browser used to contact directly are
# fetched server-side instead, through one cache, so the browser only ever talks
# to this origin. Same mechanism as /basemap/, and the traps below were all
# found there first.
#
# One cache zone for all of them rather than five: sizing five zones is five
# chances to starve one, and the default proxy_cache_key already includes
# $proxy_host, so two upstreams sharing a path cannot collide. Freshness still
# differs per location via proxy_cache_valid.
#
# Each service can be turned off individually. Reasons to opt out are
# per-service — egress cost, cache disk, or an operator who already runs a
# local Nominatim — and when one is off the browser contacts it directly and
# the generated CSP names it (see the block after this one).

# ext_enabled <VAR> — a proxy is on unless explicitly disabled. Rejects a
# value that is neither, rather than quietly treating "flase" as false.
ext_enabled() {
    # Quoted: an unquoted eval word-splits a value like "true " (which an
    # operator can produce with a quoted .env line) and tries to run the second
    # word, so the container dies with "not found" instead of the intended
    # FATAL message naming the variable.
    eval "_ev=\${$1:-}"
    case "$(printf '%s' "$_ev" | tr 'A-Z' 'a-z')" in
        ''|1|true|yes|on) printf '1' ;;
        0|false|no|off) ;;
        *) die "$1 must be true or false (got: $_ev)" ;;
    esac
}
EXT_NOMINATIM=$(ext_enabled PROXY_NOMINATIM)
EXT_COMMONS=$(ext_enabled PROXY_COMMONS)
EXT_MANGROVE=$(ext_enabled PROXY_MANGROVE)

EXT_CACHE_MAX_SIZE="${EXT_CACHE_MAX_SIZE:-2g}"
EXT_CACHE_KEYS_ZONE="${EXT_CACHE_KEYS_ZONE:-16m}"
EXT_CACHE_INACTIVE="${EXT_CACHE_INACTIVE:-30d}"
check_nginx_size EXT_CACHE_MAX_SIZE  "$EXT_CACHE_MAX_SIZE"
check_nginx_size EXT_CACHE_KEYS_ZONE "$EXT_CACHE_KEYS_ZONE"
check_nginx_time EXT_CACHE_INACTIVE  "$EXT_CACHE_INACTIVE"

# Identifies the project and the instance. Not decoration: the OSMF usage
# policy requires a real identifying User-Agent, and anonymous concentrated
# traffic from N indistinguishable caches is what gets an IP blocked.
EXT_PROXY_UA="spieli/ext-cache (+https://github.com/mfuhrmann/spieli)"
if [ -n "$SAFE_SITE_URL" ]; then
    EXT_PROXY_UA="spieli/ext-cache (+https://github.com/mfuhrmann/spieli; ${SAFE_SITE_URL})"
fi

# Directives shared by every /ext/ location. Extracted rather than repeated
# per service: these are the lines that are easy to get wrong, and five copies
# is five places to forget one. What each location supplies for itself is what
# genuinely differs — the upstream, the permitted path shape, whether a query
# string is allowed, which methods, and freshness.
#
# Deliberately NOT a parameterised whole-location generator as the plan first
# had it: the shapes diverge more than they share. /basemap/ forbids query
# strings outright and rewrites a TileJSON body; Nominatim is nothing but query
# string; Mangrove needs PUT. A function taking all of that would have more
# parameters than lines.
_ext_base=$(cat <<EXTCOMMON
    # Access logging is OFF, and this is a correctness property rather than a
    # tuning choice. Proxying moves the visitor's request stream onto this
    # server; logging it would rebuild, on the operator's disk, the per-visitor
    # trail this whole change exists to remove — leaving the operator as the
    # controller of something worse than what was replaced. Errors still log.
    access_log off;

    proxy_http_version 1.1;
    # A variable in proxy_pass defers DNS to the resolver, and nginx then omits
    # SNI unless told otherwise. These upstreams are all virtual-hosted, so
    # without this the handshake lands on someone else's default vhost.
    proxy_ssl_server_name on;
    proxy_ssl_name \$proxy_host;
    # The visitor's browser checked these certificates before the services were
    # proxied; nginx does not unless told to (#1181).
    proxy_ssl_verify on;
    proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
    proxy_ssl_verify_depth 3;
    proxy_set_header Host            \$proxy_host;

    # This server is the client now, not a browser. It identifies itself and
    # forwards nothing that identifies the visitor. Cookie MUST be cleared with
    # proxy_set_header: proxy_hide_header only filters RESPONSE headers, so it
    # would leave the visitor's cookies going upstream.
    proxy_set_header User-Agent      "${EXT_PROXY_UA}";
    proxy_set_header Referer         "";
    proxy_set_header Cookie          "";
    proxy_set_header Accept-Language "";
    proxy_set_header X-Forwarded-For "";
    proxy_set_header X-Real-IP       "";
    proxy_hide_header Set-Cookie;

    # Pinned so the cache key does not depend on what the first requester
    # happened to negotiate. Vary is ignored below to keep these responses
    # cacheable at all, and without pinning this that combination serves one
    # client's encoding to everyone.
    proxy_set_header Accept-Encoding "gzip";

    proxy_cache ext;
    proxy_cache_revalidate on;
    # Cache-Control and Expires are ignored deliberately, and this is the
    # difference between a cache and a decoration. A response's own freshness
    # headers take PRIORITY over proxy_cache_valid in nginx, and the MediaWiki
    # action API answers anonymous queries with
    # "Cache-Control: private, must-revalidate, max-age=0" — so without this
    # the Commons cache stores nothing and every playground selection is a
    # fresh upstream request, while the config looks correct.
    #
    # We are not a shared cache in the HTTP sense here: these are public,
    # unauthenticated documents fetched with all visitor identity stripped, and
    # the per-location proxy_cache_valid below is the policy.
    # A Set-Cookie or Vary would otherwise make the response uncacheable — a
    # silently useless cache in front of the servers this exists to spare.
    # Nothing varies per visitor here: the request carries no cookie, no
    # Referer and no Accept-Language, because they were all cleared above.
    # The X-Accel-* ones are commands to nginx, not information: an upstream
    # could answer with X-Accel-Redirect and have this server run any local
    # path instead, past the allowlist of the location (#1182).
    proxy_ignore_headers Set-Cookie Vary Cache-Control Expires X-Accel-Expires
                         X-Accel-Redirect X-Accel-Limit-Rate X-Accel-Buffering X-Accel-Charset;
    # Collapse duplicate misses into one upstream request.
    proxy_cache_lock on;

    proxy_connect_timeout 5s;
    proxy_read_timeout   20s;

    # Upstreams set their own copies of these, which would otherwise pass
    # through and appear as duplicate response headers alongside ours.
    proxy_hide_header X-Content-Type-Options;
    proxy_hide_header Referrer-Policy;
    proxy_hide_header Permissions-Policy;
    proxy_hide_header Content-Security-Policy;
    proxy_hide_header Cache-Control;
    # CORS from the upstream is meaningless once this is same-origin, and a
    # wildcard passed through would let any page read these responses.
    proxy_hide_header Access-Control-Allow-Origin;
    # These act on the whole origin, or send the browser to another host, and
    # the browser would take them as coming from this site: HSTS with
    # includeSubDomains breaks the operator's HTTP-only subdomains for a year,
    # Clear-Site-Data wipes the visitor's localStorage (#1178).
    proxy_hide_header Strict-Transport-Security;
    proxy_hide_header Clear-Site-Data;
    proxy_hide_header Alt-Svc;
    proxy_hide_header NEL;
    proxy_hide_header Report-To;
    proxy_hide_header Reporting-Endpoints;
    proxy_hide_header Link;
    proxy_hide_header Refresh;

    # add_header does not inherit into a level that declares its own, so the
    # server-level security headers are repeated rather than silently dropped.
    add_header X-Content-Type-Options  "nosniff"                          always;
    add_header Referrer-Policy         "strict-origin-when-cross-origin"  always;
    add_header Permissions-Policy      "geolocation=(self)"               always;
    add_header Content-Security-Policy "default-src 'none'; img-src 'self' data:; sandbox" always;

    # \$ext_cache_control is \$ext_cc on success and "no-store" on a redirect or error —
    # see the map in 11-ext-cache.conf. Each location sets \$ext_cc to its own
    # TTL. 'always' is required so the header survives an error response, and
    # that is exactly why the status has to be consulted: without the map, a
    # transient upstream 404 (or one of our own allowlist rejections) is handed
    # to the browser with a 30-day max-age, pinning a broken image for a month.
    # The basemap block hit this and fixed it the same way.
    add_header Cache-Control \$ext_cache_control always;
EXTCOMMON
)

# What the /ext/ locations use, except Panoramax: keep serving through an outage
# instead of amplifying it. http_429 is in the stale list deliberately: being
# rate limited is exactly when a stale answer beats no answer. Panoramax takes
# _ext_base alone, because a stale copy there can be a photo somebody had
# removed (#1179).
_ext_common=$(cat <<EXTSTALE
${_ext_base}
    proxy_cache_use_stale error timeout updating http_429 http_500 http_502 http_503 http_504;
    proxy_cache_background_update on;
EXTSTALE
)

# Always written, so the include in nginx.conf cannot fail.
: > /etc/nginx/ext-locations.conf.new
: > /etc/nginx/conf.d/11-ext-cache.conf.new

# Unconditional since #863: the Panoramax thumbnail proxy has no opt-out (see
# its location below), so there is always at least one /ext/ location using
# this zone.
mkdir -p /var/cache/nginx/ext
cat > /etc/nginx/conf.d/11-ext-cache.conf.new <<EXTCACHEEOF
# Generated by docker-entrypoint.sh. http-context directives for the /ext/ cache.
proxy_cache_path /var/cache/nginx/ext levels=2:2 keys_zone=ext:${EXT_CACHE_KEYS_ZONE}
                 max_size=${EXT_CACHE_MAX_SIZE} inactive=${EXT_CACHE_INACTIVE} use_temp_path=off;

# What the VISITOR's browser is told to cache. Each /ext/ location sets
# \$ext_cc to its own TTL; this turns any 4xx/5xx into no-store, and any
# redirect: browsers cache a 301 or 308 too, and would keep a photo broken for
# the whole TTL after the upstream is repaired (#1180). 304 is not a redirect
# and keeps the TTL.
#
# Keyed on \$status, never on \$upstream_status: that is empty on a cache hit,
# so a map keyed on it falls to its default on every hit — the bug that once
# served cached 404s with a 30-day max-age on the basemap path.
map \$status \$ext_cache_control {
    default             \$ext_cc;
    "~^(30[1278]|303)\$" "no-store";
    "~^[45]"            "no-store";
}

EXTCACHEEOF

if [ -n "$EXT_NOMINATIM" ]; then
    cat >> /etc/nginx/conf.d/11-ext-cache.conf.new <<EXTNOMCACHEEOF
# Nominatim's usage policy is an ABSOLUTE 1 req/s. Proxying concentrates onto
# this one IP the queries that used to spread across every visitor's, so the
# limit has to be respected by construction rather than by hope.
#
# Keyed on a CONSTANT, not on \$binary_remote_addr: a per-visitor limit would
# let 100 visitors send 100 req/s between them, which is exactly what the
# policy forbids. This caps the whole instance.
limit_req_zone \$server_name zone=ext_nominatim:1m rate=1r/s;

# The limiter lives on an internal loopback server, NOT on the visitor-facing
# location, and that placement is the whole point.
#
# limit_req runs in the preaccess phase, which is BEFORE the cache lookup in
# the content phase. On the visitor-facing location it therefore sheds requests
# the upstream would never have seen: measured, a query already in the cache
# got a 503 while the limiter was busy with unrelated misses. Two ordinary
# visitors are enough to exhaust a 1r/s burst, so that arrangement would have
# made search and region framing fail under trivial load — worse availability
# than before proxying, and it would have falsified the argument that a high
# hit rate is what keeps us inside the policy.
#
# Here only a cache MISS reaches the limiter, because a hit is answered before
# the outer location ever proxies. And when the limiter does shed, the outer
# location's proxy_cache_use_stale list includes http_503, so a stale answer is
# served instead of an error wherever one is held.
server {
    listen 127.0.0.1:8091;
    # server_name is NOT decoration here. The limiter is keyed on
    # \$server_name, and nginx silently skips limit_req when the key evaluates
    # to an empty string — so without this the limiter is present, parses,
    # and enforces nothing. Measured: 20 concurrent misses all returned 200.
    server_name ext-nominatim-internal;
    # Loopback only, and nothing else in the image talks to it.
    access_log off;
    resolver 127.0.0.11 ipv6=off valid=30s;

    location / {
        limit_req zone=ext_nominatim burst=10 nodelay;

        set \$nominatim_upstream "https://nominatim.openstreetmap.org";
        proxy_pass \$nominatim_upstream;

        proxy_http_version 1.1;
        proxy_ssl_server_name on;
        proxy_ssl_name \$proxy_host;
        # Repeated from _ext_base: the /ext/nominatim/ location only talks to
        # this server over loopback, so the checks have to happen here.
        proxy_ssl_verify on;
        proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
        proxy_ssl_verify_depth 3;
        proxy_ignore_headers X-Accel-Redirect X-Accel-Limit-Rate X-Accel-Buffering X-Accel-Charset;
        proxy_set_header Host            \$proxy_host;
        # The OSMF usage policy requires a real identifying User-Agent. This is
        # the hop that actually talks to them, so it is set here.
        proxy_set_header User-Agent      "${EXT_PROXY_UA}";
        proxy_set_header Referer         "";
        proxy_set_header Cookie          "";
        proxy_set_header Accept-Language "";
        proxy_set_header X-Forwarded-For "";
        proxy_set_header X-Real-IP       "";
        proxy_connect_timeout 5s;
        proxy_read_timeout   20s;
    }
}
EXTNOMCACHEEOF
fi

if [ -n "$EXT_NOMINATIM" ]; then
    cat >> /etc/nginx/ext-locations.conf.new <<'EXTNOMEOF'
# ── /ext/nominatim/ → nominatim.openstreetmap.org ────────────────────────────
# ^~ is load-bearing. nginx matches regex locations BEFORE plain prefixes, so
# without it a proxied path ending .json or .png is claimed by the static-asset
# block and answered try_files =404.
location ^~ /ext/nominatim/ {
EXTNOMEOF
    cat >> /etc/nginx/ext-locations.conf.new <<EXTNOM2EOF
    # Only the two endpoints the frontend calls. A catch-all would make this a
    # general caching relay for the whole upstream origin, under our own
    # truthful User-Agent — the mistake the /basemap/ block documents.
    if (\$uri !~ "^/ext/nominatim/(?:search|lookup|reverse)\$") { return 404; }
    limit_except GET { deny all; }

    # Proxied to the loopback server in 11-ext-cache.conf, which carries the
    # rate limiter, rather than straight to Nominatim. The limiter must see
    # only cache misses — see the long comment there for why putting it on this
    # location instead breaks search for two simultaneous visitors.
    #
    # A literal address, so no resolver is involved and no variable is needed.
    # Set BEFORE the rewrite below: 'break' stops the rewrite module, and
    # 'set' is one of its directives, so a set placed after it never runs —
    # the header then renders empty and no Cache-Control is sent at all.
    set \$ext_cc "public, max-age=86400";
    rewrite ^/ext/nominatim/(.*)\$ /\$1 break;
    proxy_pass http://127.0.0.1:8091;
${_ext_common}
    # Settlement geocoding does not change on a timescale that matters, and the
    # dominant query — region-URL resolution such as /fulda — is identical for
    # every visitor of this instance. So the hit rate is what keeps the
    # instance inside the policy, and the TTL is long on purpose.
    proxy_cache_valid 200 30d;
    proxy_cache_valid 404 1h;
}

EXTNOM2EOF
fi

if [ -n "$EXT_COMMONS" ]; then
    cat >> /etc/nginx/ext-locations.conf.new <<EXTCOMEOF
# ── /ext/commons/ → commons.wikimedia.org (the API) ──────────────────────────
location ^~ /ext/commons/ {
    if (\$uri !~ "^/ext/commons/w/api\.php\$") { return 404; }
    limit_except GET { deny all; }

    set \$ext_commons "https://commons.wikimedia.org";
    # Set BEFORE the rewrite below: 'break' stops the rewrite module, and
    # 'set' is one of its directives, so a set placed after it never runs —
    # the header then renders empty and no Cache-Control is sent at all.
    set \$ext_cc "public, max-age=3600";
    rewrite ^/ext/commons/(.*)\$ /\$1 break;
    proxy_pass \$ext_commons;
${_ext_common}
    # Category listings and file metadata change when someone edits Commons.
    # A day is long enough to matter for load and short enough that a new photo
    # appears the same day.
    proxy_cache_valid 200 1d;
    proxy_cache_valid 404 10m;
}

# ── /ext/wikimedia/<host>/<path> → Wikimedia file hosts (the image bytes) ────
# A separate location because it is a separate upstream. Proxying only the API
# would leave the browser fetching every image from Wikimedia anyway, since the
# API answers with ABSOLUTE file URLs — the same trap the basemap TileJSON
# needed a sub_filter for. Here the rewrite happens in the frontend instead
# (proxiedImageUrl in app/src/lib/commons.js), which is unit-testable and beats
# rewriting a JSON body in nginx.
#
# The host is carried IN THE PATH rather than fixed to one upstream, because
# which host serves a file is Wikimedia's business and it changes: the
# imageinfo API returns thumbnails on thumb.wikimedia.org and originals on
# upload.wikimedia.org today, and a proxy hard-wired to one of them silently
# sends every thumbnail straight to Wikimedia while looking like it works.
# Constrained to *.wikimedia.org, so this cannot relay for anywhere else.
#
# A regex location, matching the sibling /tiles/ block. Note the ordering
# dependency that comes with it: regex locations are tried in the order they
# appear in the configuration, so this include must stay ABOVE the
# ~* \.(js|css|png|...)$ static block in nginx.conf, or that block claims every
# proxied image and answers try_files =404.
location ~* ^/ext/wikimedia/(?<wm_host>[a-z0-9-]+\.(?:wikimedia|wikipedia)\.org|wiki\.openstreetmap\.org)/ {
    limit_except GET { deny all; }

    # wiki.openstreetmap.org is in the host allowlist despite the /ext/wikimedia/
    # prefix, and the prefix is now a slight misnomer. 14 of the equipment
    # illustrations exist only on the OSM wiki, and before #862 the browser
    # reached them through an onerror fallback that no disclosure named and no
    # CSP allowed. They are ordinary image bytes on an ordinary MediaWiki file
    # host, so they belong here rather than in a location of their own.
    #
    # Case-INSENSITIVE (~*) and covering wikipedia.org as well as wikimedia.org,
    # because this has to accept everything proxiedImageUrl rewrites. That set
    # is isSafeImageUrl's hosts PLUS wiki.openstreetmap.org (see above), not
    # isSafeImageUrl's alone. A narrower pattern here does not fail
    # safe: the request falls through to the /ext/ catch-all and 404s, so images
    # that render today would silently break. Commons preserves filename case,
    # so ".JPG" is common, and 'image' tags legitimately point at
    # *.wikipedia.org.
    if (\$uri !~* "\.(?:png|jpe?g|gif|webp|svg|tiff?)\$") { return 404; }

    set \$ext_wm "https://\$wm_host";
    # The prefix is stripped with 'rewrite ... break' and proxy_pass carries NO
    # URI part, so nginx forwards the rewritten \$uri and re-encodes it itself,
    # appending \$args. Building the path as "proxy_pass \$var/\$captured" instead
    # sends the PERCENT-DECODED capture: a filename like
    # Spielplatz_N%C3%BCrnberg.jpg then arrives as raw UTF-8 in the request
    # line and Wikimedia answers 400. Non-ASCII filenames are the norm in a
    # German-region deployment, so this is the common case, not an edge one.
    # Set BEFORE the rewrite below: 'break' stops the rewrite module, and
    # 'set' is one of its directives, so a set placed after it never runs —
    # the header then renders empty and no Cache-Control is sent at all.
    set \$ext_cc "public, max-age=2592000";
    rewrite ^/ext/wikimedia/[^/]+/(.*)\$ /\$1 break;
    proxy_pass \$ext_wm;
${_ext_common}
    # Content-addressed: a thumb URL names its width and its source revision.
    proxy_cache_valid 200 30d;
    proxy_cache_valid 404 1h;
}

EXTCOMEOF
fi

if [ -n "$EXT_MANGROVE" ]; then
    cat >> /etc/nginx/ext-locations.conf.new <<EXTMGEOF
# ── /ext/mangrove/ → api.mangrove.reviews ────────────────────────────────────
location ^~ /ext/mangrove/ {
    # Two shapes: the read path, and submission — which is a PUT carrying the
    # signed JWT in the path, not a body. The signature covers the JWT's own
    # claims, so a reverse proxy is transparent to verification.
    if (\$uri !~ "^/ext/mangrove/(?:reviews|submit/[A-Za-z0-9._-]+)\$") { return 404; }
    # Proxying the submit path is what lets connect-src drop this host
    # entirely. The cost is that this instance can relay a submission, so the
    # method list is exact and the body is capped. nginx caches only GET and
    # HEAD by default, so the PUT is never stored.
    limit_except GET PUT { deny all; }
    client_max_body_size 8k;

    set \$ext_mangrove "https://api.mangrove.reviews";
    # Set BEFORE the rewrite below: 'break' stops the rewrite module, and
    # 'set' is one of its directives, so a set placed after it never runs —
    # the header then renders empty and no Cache-Control is sent at all.
    set \$ext_cc "public, max-age=60";
    rewrite ^/ext/mangrove/(.*)\$ /\$1 break;
    proxy_pass \$ext_mangrove;
${_ext_common}
    # Short: a review posted by one visitor should show up for the next one
    # without a long wait. ReviewsPanel invalidates its own session cache on
    # submit, and this is the server-side half of that.
    proxy_cache_valid 200 5m;
    proxy_cache_valid 404 1m;
}

EXTMGEOF
fi

# ── /ext/panoramax/api/pictures/<uuid>/{thumb,sd}.jpg → Panoramax images ────
# No opt-out, unlike the services above. An opt-out would put the browser back
# on api.panoramax.xyz, which answers 308 to a per-instance derivative host
# (panoramax.openstreetmap.fr for the flagship). That host is a federation's
# choice, so a CSP for the direct path could only be correct with an https:
# wildcard — the thing #861 removes. Thumbnails are small and only fetched for
# playgrounds that carry a panoramax tag, so there is no egress argument for
# one either. Since #1119 the photo dialog shows sd.jpg (about 200 KB), which
# redirects the same way and goes through the same locations.
#
# The thumbnail endpoint REDIRECTS, and following that redirect is the whole
# trick (#863). nginx's proxy module does not follow redirects itself, but it
# can intercept one: proxy_intercept_errors hands a 3xx to error_page, which
# re-enters @ext_panoramax_follow, and that location proxies to the Location
# header. Relaying the 308 instead — what the first attempt in #853 did — sends
# the browser to a host the privacy page does not name.
#
# Three things here were measured, not assumed:
#
#   * The 308 must NOT be cached. On a cache hit $upstream_http_location is
#     empty (same trap as $upstream_status, see 11-ext-cache.conf), so a cached
#     redirect is intercepted with nothing to follow and every later request
#     fails with 502. proxy_cache_valid lists no 3xx, and Cache-Control is
#     ignored by _ext_base, so nothing else can make it cacheable.
#   * All three locations share ONE cache key, which is what makes the cache work
#     at all. The image is stored by a follow location under the visitor's
#     request URI; the outer location looks up the same key, finds the image
#     and answers without contacting api.panoramax.xyz. With nginx's default
#     key (which includes $proxy_host) every view would still cost one
#     upstream round trip for the redirect.
#   * The last follow location must not relay a redirect of its own: that would
#     hand the browser an undisclosed host again. Its Location header is
#     hidden, so the browser gets a 3xx with nowhere to go and shows the photo
#     as missing. The map in 11-ext-cache.conf makes that answer no-store.
#
# One day, on the server and in the browser, and never stale: the URL names the
# photo, not its revision, so a photo that was removed or blurred again stays
# visible here until the cached copy expires (#1179). That is also why these
# locations use _ext_base without the stale directives: nginx would hand
# out the old image once more, possibly weeks later, before it asks upstream.
#
# A regex location, like /ext/wikimedia/, so the same ordering applies: this
# include must stay above the static-asset block in nginx.conf, which would
# otherwise claim every .jpg. Quoted, because nginx reads the braces of {36}
# as a block.
cat >> /etc/nginx/ext-locations.conf.new <<EXTPXEOF
location ~ "^/ext/panoramax/api/pictures/[0-9a-f-]{36}/(thumb|sd)\.jpg\$" {
    limit_except GET { deny all; }
    # No query string reaches the upstream or the cache key. The frontend
    # never sends one, and accepting one would let any caller mint unlimited
    # cache entries for a single photo.
    if (\$args != "") { return 404; }

    set \$ext_panoramax "https://api.panoramax.xyz";
    # Set BEFORE the rewrite below: 'break' stops the rewrite module, and
    # 'set' is one of its directives, so a set placed after it never runs —
    # the header then renders empty and no Cache-Control is sent at all.
    set \$ext_cc "public, max-age=86400";
    rewrite ^/ext/panoramax/(.*)\$ /\$1 break;
    proxy_pass \$ext_panoramax;
${_ext_base}
    proxy_cache_key "panoramax-img\$request_uri";
    proxy_cache_valid 200 1d;
    proxy_cache_valid 403 404 410 1h;

    proxy_intercept_errors on;
    error_page 301 302 303 307 308 = @ext_panoramax_follow;
    # For the second hop, but it has to be HERE: nginx decides when it takes
    # the first error_page whether the request may take another one.
    recursive_error_pages on;
}
EXTPXEOF

# The follow location exists twice, because some instances redirect once more:
# panoramax.ign.fr answers 302 to its object storage, so with one hop every IGN
# photo was missing. Two written-out hops rather than one location that points
# at itself: a redirect loop ends here after two requests. The last hop has no
# error_page, so a third redirect reaches the browser, without its Location.
#   $1 = location name, $2 = where its own redirects go (empty = nowhere)
_panoramax_follow() {
    _pf_next=""
    if [ -n "$2" ]; then
        _pf_next="
    proxy_intercept_errors on;
    error_page 301 302 303 307 308 = $2;"
    fi
    cat <<EXTPXFOLLOWEOF
location $1 {
    # Copied out first: proxy_pass below starts a new upstream request, which
    # replaces the one \$upstream_http_location belongs to.
    set \$ext_panoramax_target \$upstream_http_location;
    # The upstream decides where this server goes next, so the target is held
    # to the shape of a derivative image: https, a DNS name with an alphabetic
    # TLD (no IP literal, no port, no userinfo), a plain path ending in .jpg.
    # An upstream that answered anything else would have this server fetch a
    # URL nobody chose; it gets a 502 instead.
    #
    # The shape does NOT keep the target out of private networks: a DNS name can
    # resolve to any address, and nginx cannot check which. What stops that is
    # proxy_ssl_verify in _ext_base: no request is sent unless the host proves a
    # publicly trusted certificate for exactly this name (#1183).
    if (\$ext_panoramax_target !~ "^https://[a-z0-9.-]+\.[a-z]{2,}/[A-Za-z0-9/._-]+\.jpe?g\$") {
        return 502;
    }
    set \$ext_cc "public, max-age=86400";
    proxy_pass \$ext_panoramax_target;
${_ext_base}
    proxy_cache_key "panoramax-img\$request_uri";
    proxy_cache_valid 200 1d;
    # Stored so that it REPLACES the image: the derivative host may be the only
    # one that knows the photo is gone.
    proxy_cache_valid 403 404 410 1h;
    proxy_hide_header Location;${_pf_next}
}

EXTPXFOLLOWEOF
}
_panoramax_follow @ext_panoramax_follow  @ext_panoramax_follow2 >> /etc/nginx/ext-locations.conf.new
_panoramax_follow @ext_panoramax_follow2 ""                     >> /etc/nginx/ext-locations.conf.new

# The Panoramax VIEWER stays cross-origin, and that one is not a limitation of
# nginx: it is an interactive application in an <iframe>, and serving it from
# this origin would grant it same-origin privileges here. It is gated behind an
# explicit click instead (#852), named in frame-src, and keeps its row on the
# privacy page.

# Anything under /ext/ that no proxy above claimed is refused here. Without it
# such a path falls through to the SPA fallback and answers 200 with index.html
# — harmless, since nothing is proxied, but it makes the proxy surface look
# larger than it is and hides a typo behind a page that renders.
#
# Placement and form both matter. It is a REGEX location, tried after the
# /ext/wikimedia/ regex above, so it cannot shadow it. As a '^~' prefix it
# would beat every regex location and break that proxy outright. The four
# prefix proxies are unaffected either way: nginx picks the longest matching
# prefix first, and a matched '^~' stops the search before regexes are tried.
cat >> /etc/nginx/ext-locations.conf.new <<'EXTCATCHEOF'
location ~ ^/ext/ {
    access_log off;
    return 404;
}
EXTCATCHEOF

# Same atomic move as csp.conf: never visible half-written.
mv /etc/nginx/ext-locations.conf.new /etc/nginx/ext-locations.conf
mv /etc/nginx/conf.d/11-ext-cache.conf.new /etc/nginx/conf.d/11-ext-cache.conf

# What the frontend should call. A disabled proxy means the browser goes
# direct, and the CSP below has to name that host.
EXT_NOMINATIM_URL="https://nominatim.openstreetmap.org"
EXT_COMMONS_API_URL="https://commons.wikimedia.org/w/api.php"
EXT_COMMONS_FILE_BASE=""   # empty = fetch Wikimedia file bytes directly
EXT_MANGROVE_URL="https://api.mangrove.reviews"
# Written as `if` blocks rather than `[ -n x ] && assign`, matching the note
# further up this file: that form survives `set -e` here, but it is one shell
# quirk away from a silent early exit and reads as a conditional either way.
if [ -n "$EXT_NOMINATIM" ]; then
    EXT_NOMINATIM_URL="/ext/nominatim"
fi
if [ -n "$EXT_COMMONS" ]; then
    EXT_COMMONS_API_URL="/ext/commons/w/api.php"
    EXT_COMMONS_FILE_BASE="/ext/wikimedia"
fi
if [ -n "$EXT_MANGROVE" ]; then
    EXT_MANGROVE_URL="/ext/mangrove"
fi


# ── Content Security Policy ───────────────────────────────────────────────────
# The policy used to be a literal in nginx.conf with `img-src ... https:` and
# `connect-src 'self' https:` — effectively "any host". It is generated here
# instead, because two parts of the correct answer are only knowable at runtime:
# hub mode connects to backends listed in an operator-supplied registry, and a
# basemap opt-out puts a third-party tile host back in the browser. A literal
# wide enough for every deployment is a literal that protects none of them.
#
# The narrowed policy ships as REPORT-ONLY alongside the still-enforced old one.
# A too-tight CSP fails silently — photos simply do not appear, with nothing but
# a console message — so the class of bug this would otherwise introduce is "a
# rarely-taken path breaks in production". One release of observation first.

# _csp_append <list> <token> — appends once, so a host that arrives from two
# sources (a basemap host that is also a registry host) is not listed twice.
_csp_append() {
    case " $1 " in
        *" $2 "*) printf '%s' "$1" ;;
        *) if [ -n "$1" ]; then printf '%s %s' "$1" "$2"; else printf '%s' "$2"; fi ;;
    esac
}

# registry_hosts — the backend origins hub mode connects to. The registry is
# operator-supplied and not known at build time, so it is read here.
#
# Only the "url" values are taken, NOT every URL in the document. A text scan
# for any http(s) URL is right for a style document, where every URL really is
# an asset the browser fetches, but a registry is not: an operator adding a
# per-instance "website" or a docs link would silently re-widen the very
# directive this change exists to narrow.
#
# Still a text scan rather than a JSON parse: there is no jq in the runtime
# image.
registry_hosts() {
    case "$1" in
        //*|*://*) origin_of "$1"; return ;;   # remote registry: its own origin
                                               # counts, contents unreadable here
    esac
    _rf="${WEBROOT}${1%%\?*}"
    [ -f "$_rf" ] || return
    grep -o '"url"[^"]*"[^"]*"' "$_rf" 2>/dev/null \
        | sed -e 's/.*"\([^"]*\)"$/\1/' \
        | while IFS= read -r _ru; do origin_of "$_ru"; printf '\n'; done \
        | grep -v '^$' | sort -u | tr '\n' ' '
}

# img-src. The Wikimedia entries are wildcards on purpose: app/src/lib/commons.js
# accepts an OSM `image` tag on ANY *.wikimedia.org or *.wikipedia.org host
# (isSafeImageUrl -> isWikimediaHost), so pinning this to upload. and commons.
# as #854 proposed would silently stop rendering valid tags on the other hosts.
# The apex domains are listed separately because `*.example.org` does not match
# `example.org` in CSP. Narrowing the code's accepted host set is a separate
# decision; the policy matches what the code permits today.
#
# Each entry is present only when its service is NOT proxied, which is what
# makes the default deployment's lists nearly empty: with every proxy on, the
# browser fetches all of this from this origin and 'self' covers it.
#
# The Wikimedia sources are conditional again as of #862. They were
# unconditional for one release because equipment illustrations still fetched
# from commons.wikimedia.org directly; those now resolve to real file URLs at
# build time and go through /ext/wikimedia/ like the photo gallery, so with the
# Commons proxy on nothing image-shaped reaches Wikimedia.
#
# wiki.openstreetmap.org is in this list, not just the Wikimedia hosts: 14
# equipment illustrations exist only on the OSM wiki, and before #862 the
# browser reached them through an onerror fallback that appeared in neither the
# CSP nor the privacy page.
_csp_img=""
if [ -z "$EXT_COMMONS" ]; then
    _csp_img=$(_csp_append "$_csp_img" "https://*.wikimedia.org")
    _csp_img=$(_csp_append "$_csp_img" "https://wikimedia.org")
    _csp_img=$(_csp_append "$_csp_img" "https://*.wikipedia.org")
    _csp_img=$(_csp_append "$_csp_img" "https://wikipedia.org")
    _csp_img=$(_csp_append "$_csp_img" "https://wiki.openstreetmap.org")
fi
# Panoramax is absent since #863: its thumbnails and photos (thumb.jpg,
# sd.jpg) always go through /ext/panoramax/, which follows the redirect to the
# derivative host server-side. Its viewer iframe is covered by frame-src.

# connect-src. Nominatim (search and region URLs), the Commons API, and the
# Mangrove read and submit paths — each only while it is fetched by the browser.
_csp_connect=""
if [ -z "$EXT_NOMINATIM" ]; then
    _csp_connect=$(_csp_append "$_csp_connect" "https://nominatim.openstreetmap.org")
fi
if [ -z "$EXT_COMMONS" ]; then
    _csp_connect=$(_csp_append "$_csp_connect" "https://commons.wikimedia.org")
fi
if [ -z "$EXT_MANGROVE" ]; then
    _csp_connect=$(_csp_append "$_csp_connect" "https://api.mangrove.reviews")
fi
# Only while hints are on: without a client ID the browser never sends a note.
if [ -n "$SAFE_OSM_AUTH_ORIGIN" ]; then
    _csp_connect=$(_csp_append "$_csp_connect" "$SAFE_OSM_NOTES_URL")
    if [ "$SAFE_OSM_AUTH_ORIGIN" != "$SAFE_OSM_NOTES_URL" ]; then
        _csp_connect=$(_csp_append "$_csp_connect" "$SAFE_OSM_AUTH_ORIGIN")
    fi
fi

# Basemap hosts belong in BOTH directives, which is easy to get wrong: raster
# tiles and a vector style's sprite sheet are images, while the style document
# and its vector tiles are fetches. Getting only one of the two produces a map
# that half-renders.
case "$BASEMAP_TILE_PROVIDER_STATE" in
    hosts)
        # BASEMAP_CSP_SOURCES, not BASEMAP_TILE_PROVIDER_HOST: these carry the
        # scheme and the port, which a CSP host-source needs and the
        # privacy-page host list has already discarded. See style_asset_origins.
        for _bmh in $BASEMAP_CSP_SOURCES; do
            [ -n "$_bmh" ] || continue
            _csp_img=$(_csp_append     "$_csp_img"     "$_bmh")
            _csp_connect=$(_csp_append "$_csp_connect" "$_bmh")
        done
        ;;
    unknown)
        # A style is configured but its document could not be read, so where it
        # sends the browser is genuinely unknown. Emitting a narrow list here
        # would blank the basemap of a deployment whose config we failed to
        # understand, so this one state stays wide and says so. It is also why
        # BASEMAP_TILE_PROVIDER_STATE must be read before the host list — an
        # empty list means "nobody" in the 'none' state and "unreadable" here.
        _csp_img=$(_csp_append     "$_csp_img"     "https:")
        _csp_connect=$(_csp_append "$_csp_connect" "https:")
        ;;
    # none: default and proxied delivery. The browser only talks to this
    # origin for the basemap, so 'self' already covers it.
esac

# The PostgREST API. Same-origin /api by default, but DEPLOY_MODE=ui points it
# at another host entirely, and every data call in app/src/lib/api.js goes to
# "${baseUrl}/rpc/...". Missing this is not a cosmetic gap: a ui-mode stack
# would lose every playground the moment the narrowed policy is enforced, which
# is the most severe way this generator can be wrong.
_api_origin=$(origin_of "$SAFE_API_BASE_URL")
if [ -n "$_api_origin" ]; then
    _csp_connect=$(_csp_append "$_csp_connect" "$_api_origin")
fi

# Hub backends.
if [ "$APP_MODE" = "hub" ]; then
    for _rh in $(registry_hosts "$SAFE_REGISTRY_URL"); do
        [ -n "$_rh" ] || continue
        _csp_connect=$(_csp_append "$_csp_connect" "$_rh")
    done
fi

# CSP_CONNECT_EXTRA / CSP_IMG_EXTRA — the documented escape hatches. The
# connect one is also the answer for a hub whose registry is fetched at runtime
# rather than baked into the image, where the file above does not exist to be
# read. Both take space-separated hosts or origins, and both exist because a
# third party can be either fetched from or rendered from: a tileserver on a
# non-default port needs to appear in BOTH directives, so one variable would
# have been an escape hatch that only half works.
#
# Validated, not stripped: a mangled host silently produces a policy that
# blocks the very origin it was added for.
# Validated in the loop rather than in a helper called through $( ): `die` runs
# `exit 1`, which inside a command substitution ends only the subshell, and
# `set -e` does not reliably abort on a failed substitution in a `for` word
# list. The check would have looked present and validated nothing.
for _ce in ${CSP_CONNECT_EXTRA:-}; do
    case "$_ce" in
        *[!A-Za-z0-9.:/*_-]*) die "CSP_CONNECT_EXTRA contains characters that are not valid in a host or origin, got: $_ce" ;;
    esac
    _csp_connect=$(_csp_append "$_csp_connect" "$_ce")
done
for _ce in ${CSP_IMG_EXTRA:-}; do
    case "$_ce" in
        *[!A-Za-z0-9.:/*_-]*) die "CSP_IMG_EXTRA contains characters that are not valid in a host or origin, got: $_ce" ;;
    esac
    _csp_img=$(_csp_append "$_csp_img" "$_ce")
done

# frame-ancestors keeps its https: wildcard: it governs who may embed spieli,
# not what spieli discloses, and the hub embeds standalone instances. Narrowing
# it is a separate decision about embedding (see #855).
_csp_common="default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; frame-src https://panoramax.xyz https://api.panoramax.xyz; frame-ancestors 'self' https:"

# Assembled here rather than inside the heredoc so that a fully proxied
# deployment yields exactly "img-src 'self' data:" and "connect-src 'self'",
# with no dangling separator. Those two strings are the visible proof that
# nothing third-party is fetched, so they are worth getting exactly right.
_csp_img_dir="img-src 'self' data:"
if [ -n "$_csp_img" ]; then
    _csp_img_dir="${_csp_img_dir} ${_csp_img}"
fi
_csp_connect_dir="connect-src 'self'"
if [ -n "$_csp_connect" ]; then
    _csp_connect_dir="${_csp_connect_dir} ${_csp_connect}"
fi

# Written to a temp file and moved into place, so the file never exists in a
# half-written state. `cat > file` creates it empty and then fills it, and a
# reader that catches that window (nginx -t in CI, an operator inspecting it
# during a restart) sees a truncated policy or an invalid config — a failure
# that looks exactly like a real regression. rename(2) within one filesystem is
# atomic, so a reader sees either the old file or the complete new one.
cat > /etc/nginx/csp.conf.new <<CSPEOF
# Generated by docker-entrypoint.sh — rewritten on every start, do not edit.
#
# TWO policies ship together on purpose. The first is the long-standing
# wildcard policy and is ENFORCED. The second is the narrowed host list and is
# REPORT-ONLY: violations appear in the visitor's browser console but nothing is
# blocked. Note what that does and does not give us: CI asserts on the GENERATED
# POLICY (the "CSP must follow the configuration" job greps this file), not on
# violations. Nothing in the repo observes securitypolicyviolation events, and
# there is deliberately no report-uri, so the observation period depends on
# operators reporting console messages. When the report set has been confirmed
# empty across both app modes and both basemap postures, the report-only header
# becomes the enforced one and the wildcard policy is deleted.
# See docs/ops/security.md.
#
# There is deliberately no report-uri: it would collect a per-visitor record of
# what the visitor's browser tried to load, on the operator's disk, which is
# the exact shape of trail #855 exists to remove.
add_header Content-Security-Policy
    "${_csp_common}; img-src 'self' data: https:; connect-src 'self' https:"
    always;
add_header Content-Security-Policy-Report-Only
    "${_csp_common}; ${_csp_img_dir}; ${_csp_connect_dir}"
    always;
CSPEOF
mv /etc/nginx/csp.conf.new /etc/nginx/csp.conf


# js_or_null <value> — emits a JS string literal or null.
js_or_null() { [ -n "$1" ] && printf "'%s'" "$1" || printf 'null'; }

if [ "$APP_MODE" = "hub" ]; then
    cat > "$WEBROOT/config.js" << JSEOF
window.APP_CONFIG = {
  appMode:           'hub',
  registryUrl:       '${SAFE_REGISTRY_URL}',
  hubPollInterval:   ${HUB_POLL_INTERVAL:-300},
  mapZoom:           ${MAP_ZOOM:-6},
  mapMinZoom:        ${MAP_MIN_ZOOM:-4},
  clusterMaxZoom:    ${CLUSTER_MAX_ZOOM:-13},
  macroMaxZoom:      ${MACRO_MAX_ZOOM:-7},
  basemapStyleUrl:   '${SAFE_BASEMAP_STYLE_URL}',
  basemapCoverageBbox: '${SAFE_BASEMAP_COVERAGE_BBOX}',
  basemapUrl:        '${SAFE_BASEMAP_URL}',
  basemapAttribution:'${SAFE_BASEMAP_ATTRIBUTION}',
  nominatimBaseUrl:  '${EXT_NOMINATIM_URL}',
  commonsApiUrl:     '${EXT_COMMONS_API_URL}',
  commonsFileBase:   '${EXT_COMMONS_FILE_BASE}',
  panoramaxImageBase: '/ext/panoramax',
  mangroveApiUrl:    '${EXT_MANGROVE_URL}',
  osmNotesUrl:       '${SAFE_OSM_NOTES_URL}',
  osmOauthClientId:  '${SAFE_OSM_OAUTH_CLIENT_ID}',
  defaultLocale:     '${SAFE_DEFAULT_LOCALE}',
  regionLang:        '${SAFE_REGION_LANG}',
  regionCountry:     '${SAFE_REGION_COUNTRY}',
  regionState:       '${SAFE_REGION_STATE}',
  regionChatUrl:     $(js_or_null "$SAFE_CHAT_URL"),
  impressumUrl:      $(js_or_null "$SAFE_IMPRESSUM_URL"),
  privacyUrl:        $(js_or_null "$SAFE_PRIVACY_URL")
};
JSEOF
else
    cat > "$WEBROOT/config.js" << JSEOF
window.APP_CONFIG = {
  appMode:                    'standalone',
  osmRelationId:              ${OSM_RELATION_ID:-62700},
  regionPlaygroundWikiUrl:    '${SAFE_WIKI_URL:-https://wiki.openstreetmap.org/wiki/Tag:leisure%3Dplayground}',
  regionChatUrl:              $(js_or_null "$SAFE_CHAT_URL"),
  mapZoom:                    ${MAP_ZOOM:-12},
  mapMinZoom:                 ${MAP_MIN_ZOOM:-7},
  poiRadiusM:                 ${POI_RADIUS_M:-5000},
  apiBaseUrl:                 '${SAFE_API_BASE_URL}',
  clusterMaxZoom:             ${CLUSTER_MAX_ZOOM:-13},
  basemapStyleUrl:            '${SAFE_BASEMAP_STYLE_URL}',
  basemapCoverageBbox:        '${SAFE_BASEMAP_COVERAGE_BBOX}',
  basemapUrl:                 '${SAFE_BASEMAP_URL}',
  basemapAttribution:         '${SAFE_BASEMAP_ATTRIBUTION}',
  nominatimBaseUrl:           '${EXT_NOMINATIM_URL}',
  commonsApiUrl:              '${EXT_COMMONS_API_URL}',
  commonsFileBase:            '${EXT_COMMONS_FILE_BASE}',
  panoramaxImageBase:         '/ext/panoramax',
  mangroveApiUrl:             '${EXT_MANGROVE_URL}',
  osmNotesUrl:                '${SAFE_OSM_NOTES_URL}',
  osmOauthClientId:           '${SAFE_OSM_OAUTH_CLIENT_ID}',
  defaultLocale:              '${SAFE_DEFAULT_LOCALE}',
  regionLang:                 '${SAFE_REGION_LANG}',
  regionCountry:              '${SAFE_REGION_COUNTRY}',
  regionState:                '${SAFE_REGION_STATE}',
  impressumUrl:               $(js_or_null "$SAFE_IMPRESSUM_URL"),
  privacyUrl:                 $(js_or_null "$SAFE_PRIVACY_URL")
};
JSEOF
fi

# ── Web app manifest (#939) ──────────────────────────────────────────────────
# Written per stack so every deployment installs as its own app: the browser
# scopes the manifest `id` to the origin, and `name` is what the Dock, start
# menu and home screen show. The container does not know the region's display
# name — the browser fetches it from Nominatim after load, too late for a file
# read before installing — so it comes from APP_NAME; without it, "spieli".
# The static app/public/manifest.webmanifest stays as the `make dev` fallback.

# json_str <value> — a JSON string literal: control characters dropped,
# backslash and double quote escaped.
json_str() { printf '"%s"' "$(printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')"; }

MANIFEST_NAME="${APP_NAME:-spieli}"
MANIFEST_LANG="${SAFE_DEFAULT_LOCALE:-${SAFE_REGION_LANG:-de}}"
if [ "$APP_MODE" = "hub" ]; then
    case "$MANIFEST_LANG" in
        de*) MANIFEST_DESC="Spielplätze aus allen spieli-Regionen auf einer Karte" ;;
        *)   MANIFEST_DESC="Playgrounds from every spieli region on one map" ;;
    esac
else
    case "$MANIFEST_LANG" in
        de*) MANIFEST_DESC="Spielplätze auf einer Karte finden" ;;
        *)   MANIFEST_DESC="Find playgrounds on a map" ;;
    esac
fi

# ── Link preview (#1113) ─────────────────────────────────────────────────────
# What a messenger or social network shows for a shared link: the crawlers read
# index.html only and never run the app, so the tags are written into it here,
# between the link-preview markers, from the manifest's name and description.
# og:image must be absolute, so it needs SITE_URL; without it the preview falls
# back to the apple-touch-icon. No og:url: data nodes point SITE_URL at their hub
# (for the legal pages), and the shared link is the right URL anyway.
# Written before the manifest, so a generated manifest means this is done.
html_escape() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
LP_NAME=$(html_escape "$MANIFEST_NAME")
LP_DESC=$(html_escape "$MANIFEST_DESC")
{
    echo '  <!-- link-preview: generated by docker-entrypoint.sh (#1113) -->'
    echo "  <meta name=\"description\" content=\"${LP_DESC}\" />"
    echo '  <meta property="og:type" content="website" />'
    echo "  <meta property=\"og:site_name\" content=\"${LP_NAME}\" />"
    echo "  <meta property=\"og:title\" content=\"${LP_NAME}\" />"
    echo "  <meta property=\"og:description\" content=\"${LP_DESC}\" />"
    if [ -n "$SAFE_SITE_URL" ]; then
        echo "  <meta property=\"og:image\" content=\"$(html_escape "${SAFE_SITE_URL%/}/icons/icon-512.png")\" />"
        echo '  <meta property="og:image:width" content="512" />'
        echo '  <meta property="og:image:height" content="512" />'
        echo '  <meta property="og:image:alt" content="spieli: a map pin with a playground inside" />'
    fi
    echo '  <meta name="twitter:card" content="summary" />'
} > "$WEBROOT/.link-preview"
if grep -q '<!-- link-preview' "$WEBROOT/index.html" && grep -q '<!-- /link-preview -->' "$WEBROOT/index.html"; then
    # Everything from the opening marker (whose comment may span lines, as the
    # make-dev one does) up to the closing one is replaced; the closing marker
    # stays, so a restarted container finds both again.
    awk -v block="$WEBROOT/.link-preview" '
        /<!-- link-preview/ { skip = 1; while ((getline l < block) > 0) print l; next }
        /<!-- \/link-preview -->/ { skip = 0; print; next }
        !skip { print }
    ' "$WEBROOT/index.html" > "$WEBROOT/index.html.new"
    mv "$WEBROOT/index.html.new" "$WEBROOT/index.html"
else
    echo "[entrypoint] index.html has no link-preview markers; link previews left as built" >&2
fi
rm -f "$WEBROOT/.link-preview"

cat > "$WEBROOT/manifest.webmanifest.new" << MANIFESTEOF
{
  "id": "/",
  "name": $(json_str "$MANIFEST_NAME"),
  "short_name": "spieli",
  "description": $(json_str "$MANIFEST_DESC"),
  "lang": $(json_str "$MANIFEST_LANG"),
  "start_url": "/",
  "scope": "/",
  "display": "standalone",
  "theme_color": "#047857",
  "background_color": "#f8f4f0",
  "categories": ["maps", "lifestyle"],
  "icons": [
    { "src": "icons/icon-192.png", "sizes": "192x192", "type": "image/png", "purpose": "any" },
    { "src": "icons/icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "any" },
    { "src": "icons/icon-maskable-192.png", "sizes": "192x192", "type": "image/png", "purpose": "maskable" },
    { "src": "icons/icon-maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable" }
  ]
}
MANIFESTEOF
mv "$WEBROOT/manifest.webmanifest.new" "$WEBROOT/manifest.webmanifest"

# ── Generate legal pages ───────────────────────────────────────────────────────
# Sanitize legal contact vars for HTML interpolation (html_escape is defined
# above, with the link preview).

SAFE_IMP_NAME=$(html_escape "${IMPRESSUM_NAME:-}")
SAFE_IMP_ORG=$(html_escape "${IMPRESSUM_ORG:-}")
SAFE_IMP_ADDRESS=$(html_escape "${IMPRESSUM_ADDRESS:-}")
SAFE_IMP_EMAIL=$(html_escape "${IMPRESSUM_EMAIL:-}")
SAFE_IMP_PHONE=$(html_escape "${IMPRESSUM_PHONE:-}")

if [ -z "${IMPRESSUM_URL:-}" ]; then
    if [ -n "$SAFE_IMP_NAME" ] && [ -n "$SAFE_IMP_ADDRESS" ]; then
        {
            printf '<!DOCTYPE html>\n<html lang="de">\n<head>\n'
            printf '  <meta charset="utf-8">\n  <meta name="viewport" content="width=device-width, initial-scale=1">\n'
            printf '  <title>Impressum</title>\n'
            printf '  <style>body{font-family:sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;line-height:1.6;color:#222}h1{font-size:1.6rem}a{color:#1a6b3a}</style>\n'
            printf '</head>\n<body>\n  <h1>Impressum</h1>\n'
            printf '  <p>%s</p>\n' "$SAFE_IMP_NAME"
            [ -n "$SAFE_IMP_ORG" ]     && printf '  <p>%s</p>\n' "$SAFE_IMP_ORG"
            printf '  <p>%s</p>\n' "$SAFE_IMP_ADDRESS"
            [ -n "$SAFE_IMP_EMAIL" ]   && printf '  <p>E-Mail: <a href="mailto:%s">%s</a></p>\n' "$SAFE_IMP_EMAIL" "$SAFE_IMP_EMAIL"
            [ -n "$SAFE_IMP_PHONE" ]   && printf '  <p>Tel: %s</p>\n' "$SAFE_IMP_PHONE"
            printf '</body>\n</html>\n'
        } > "$WEBROOT/impressum.html"
    else
        {
            printf '<!DOCTYPE html>\n<html lang="de">\n<head>\n'
            printf '  <meta charset="utf-8">\n  <meta name="viewport" content="width=device-width, initial-scale=1">\n'
            printf '  <title>Impressum</title>\n'
            printf '  <style>body{font-family:sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;line-height:1.6;color:#222}h1{font-size:1.6rem}</style>\n'
            printf '</head>\n<body>\n  <h1>Impressum</h1>\n'
            printf '  <p>Kontaktdaten des Betreibers wurden noch nicht konfiguriert.</p>\n'
            printf '</body>\n</html>\n'
        } > "$WEBROOT/impressum.html"
    fi
fi

if [ -z "${PRIVACY_URL:-}" ]; then
    if [ -n "$SAFE_IMP_NAME" ] && [ -n "$SAFE_IMP_EMAIL" ] && [ -f /datenschutz.template.html ]; then
        # Build hub privacy section into a temp file; awk inlines it at
        # {{HUB_PRIVACY_SECTION}} — avoids sed multiline / & escaping issues.
        HUB_SECTION_FILE=$(mktemp)
        # The basemap disclosure follows the actual delivery mode rather than
        # being written once and going stale. BASEMAP_TILE_PROVIDER_STATE is
        # produced further up; read it, never the host list alone, because an
        # empty list means two opposite things.
        BM_ROW_FILE=$(mktemp)
        BM_SECTION_FILE=$(mktemp)
        # The Grundsatz paragraph is about what third parties receive, so its
        # tile-coordinate clause has to follow the delivery mode too. Left
        # unconditional it contradicts the Hintergrundkarte section below in
        # the default same-origin mode, which is the one claim on this page a
        # visitor is most likely to check.
        BM_INTRO_FILE=$(mktemp)
        # The service table follows the proxy configuration, the same way the
        # basemap row does. With every proxy on, the only rows left are the
        # OSM notes API (posted to only on Send) and the Panoramax viewer
        # iframe — which is not proxied by design, because
        # serving a whole third-party application from this origin would give
        # it same-origin privileges here.
        #
        # This is a legal document, so a row that stays on the page after the
        # service stopped being contacted is a false statement about a data
        # transfer, not a stale sentence.
        EXT_ROWS_FILE=$(mktemp)
        if [ -z "$EXT_NOMINATIM" ]; then
            cat >> "$EXT_ROWS_FILE" <<'EXTROW_NOM'
      <tr>
        <td><a href="https://nominatim.openstreetmap.org/" target="_blank" rel="noopener">Nominatim</a> (OpenStreetMap Foundation)<br><code>nominatim.openstreetmap.org</code></td>
        <td>Ortssuche und Auflösung von Regions-Adressen wie <code>/fulda</code></td>
        <td>Bei einer Suchanfrage sowie beim Aufruf einer Regions-Adresse</td>
        <td>IP-Adresse, User-Agent, Referer, eingegebener Suchbegriff</td>
      </tr>
EXTROW_NOM
        fi
        if [ -z "$EXT_COMMONS" ]; then
            cat >> "$EXT_ROWS_FILE" <<'EXTROW_COM'
      <tr>
        <td><a href="https://commons.wikimedia.org/" target="_blank" rel="noopener">Wikimedia Commons</a><br><code>commons.wikimedia.org</code>, <code>upload.wikimedia.org</code>, <code>thumb.wikimedia.org</code></td>
        <td>Spielplatzfotos aus den OSM-Tags <code>wikimedia_commons</code> und <code>image</code></td>
        <td>Beim Auswählen eines Spielplatzes, für den solche Tags hinterlegt sind</td>
        <td>IP-Adresse, User-Agent, Referer, Name der abgerufenen Bilddatei</td>
      </tr>
EXTROW_COM
            # The OSM wiki hosts 14 of the equipment illustrations, so it is a
            # browser-contacted image host too whenever the Commons proxy is
            # off. It used to be reached through an onerror fallback that this
            # table never mentioned.
            cat >> "$EXT_ROWS_FILE" <<'EXTROW_OSMWIKI'
      <tr>
        <td><a href="https://wiki.openstreetmap.org/" target="_blank" rel="noopener">OpenStreetMap-Wiki</a><br><code>wiki.openstreetmap.org</code></td>
        <td>Abbildungen einzelner Ausstattungsmerkmale, die nicht bei Wikimedia Commons liegen</td>
        <td>Beim Auswählen eines Spielplatzes, für dessen Ausstattung solche Abbildungen vorliegen</td>
        <td>IP-Adresse, User-Agent, Name der abgerufenen Bilddatei. Ein Referer wird nicht übertragen (<code>referrerpolicy="no-referrer"</code>)</td>
      </tr>
EXTROW_OSMWIKI
        fi
        if [ -z "$EXT_MANGROVE" ]; then
            cat >> "$EXT_ROWS_FILE" <<'EXTROW_MG'
      <tr>
        <td><a href="https://mangrove.reviews/" target="_blank" rel="noopener">Mangrove Reviews</a><br><code>api.mangrove.reviews</code></td>
        <td>Abruf und Abgabe von Bewertungen</td>
        <td>Erst wenn Sie den Abschnitt „Bewertungen“ ausklappen; danach einmal je weiterem Spielplatz, den Sie bei ausgeklapptem Abschnitt auswählen. Nicht beim bloßen Auswählen eines Spielplatzes. Zusätzlich beim Absenden einer Bewertung</td>
        <td>IP-Adresse, User-Agent, Referer, Koordinaten des Spielplatzes. Beim Absenden zusätzlich Ihre Bewertung, ein optionaler Kommentar und Ihr öffentlicher Schlüssel (siehe „Lokale Speicherung“)</td>
      </tr>
EXTROW_MG
        fi
        if [ -n "$SAFE_OSM_AUTH_ORIGIN" ]; then
            # The default hosts are written out literally rather than through
            # the variables, so tools/check-privacy-disclosure.py can see them.
            if [ "$SAFE_OSM_NOTES_URL" = "https://api.openstreetmap.org" ]; then
                _notes_code='<code>www.openstreetmap.org</code>, <code>api.openstreetmap.org</code>'
            else
                _notes_code="<code>$(printf '%s' "${SAFE_OSM_NOTES_URL#https://}" | tr -cd 'A-Za-z0-9._:-')</code>"
            fi
            cat >> "$EXT_ROWS_FILE" <<EXTROW_NOTES
      <tr>
        <td><a href="https://www.openstreetmap.org/" target="_blank" rel="noopener">OpenStreetMap</a> – Anmeldung und Notizen<br>${_notes_code}</td>
        <td>Anmeldung mit Ihrem OpenStreetMap-Konto und Senden eines Hinweises zu einem Spielplatz als OSM-Notiz</td>
        <td>Nur wenn Sie einen Hinweis absenden: Anmeldung in einem Fenster von openstreetmap.org (beim ersten Hinweis in einem Tab), Abruf des Zugangsschlüssels, Senden der Notiz. Außerdem beim Abmelden im Hinweisformular. Nicht beim bloßen Aufrufen oder Bewegen der Karte</td>
        <td>IP-Adresse, User-Agent, Ihr OpenStreetMap-Konto, Koordinaten der markierten Stelle und der eingegebene Hinweistext. Die Anmeldung selbst findet auf openstreetmap.org statt; spieli erhält dabei nur einen Zugangsschlüssel, der ausschließlich Notizen anlegen darf, nie Ihr Passwort. Bei den Anfragen von spieli werden kein Referer und keine Cookies übertragen. Die Notiz erscheint auf openstreetmap.org dauerhaft öffentlich unter Ihrem Benutzernamen und kann nicht durch Sie selbst gelöscht werden, nur durch die Moderation von OpenStreetMap. Die OpenStreetMap Foundation (Vereinigtes Königreich; Daten in Großbritannien und den Niederlanden) ist dafür eigenständig verantwortlich. Siehe die <a href="https://osmfoundation.org/wiki/Privacy_Policy" target="_blank" rel="noopener">Datenschutzerklärung der OpenStreetMap Foundation</a></td>
      </tr>
EXTROW_NOTES
        fi
        # One Panoramax row, unconditional: the viewer iframe, which must not
        # be served from this origin and is contacted only when a 360-degree
        # photo is opened (#852, #1098). Thumbnails and photos have no row
        # since #863 -- this instance fetches them, so the browser never
        # contacts Panoramax for them.
        cat >> "$EXT_ROWS_FILE" <<'EXTROW_PXVIEWER'
      <tr>
        <td><a href="https://panoramax.xyz/" target="_blank" rel="noopener">Panoramax</a> — Betrachter<br><code>api.panoramax.xyz</code></td>
        <td>Anzeige von 360°-Fotos</td>
        <td>Erst wenn Sie ein 360°-Foto öffnen. Vorschaubilder und andere Fotos ruft diese Instanz selbst ab und liefert sie aus; dabei wird Panoramax von Ihrem Browser nicht kontaktiert</td>
        <td>IP-Adresse, User-Agent, Kennung des abgerufenen Fotos. Ein Referer wird nicht übertragen (<code>referrerpolicy="no-referrer"</code>). Der Betrachter wird als <code>&lt;iframe&gt;</code> eingebettet, Panoramax erhält damit einen eigenen Browser-Kontext auf dieser Seite und kann dort eigene Daten speichern. Dieser Betrachter wird bewusst nicht über diese Instanz ausgeliefert: eine vollständige fremde Anwendung von dieser Herkunft auszuliefern würde ihr Zugriff auf die Daten dieser Website geben</td>
      </tr>
EXTROW_PXVIEWER

        case "$BASEMAP_TILE_PROVIDER_STATE" in
            hosts)
                # The operator opted out to a third party. Name it: this is the
                # one service contacted on every map movement, and the tile
                # coordinates say what the visitor was looking at.
                _bm_hosts_html=$(printf '%s' "$BASEMAP_TILE_PROVIDER_HOST" \
                    | tr -cd 'A-Za-z0-9 ._:-' | sed 's/ /<\/code>, <code>/g')
                cat > "$BM_ROW_FILE" <<BMROW
      <tr>
        <td>Kartenanbieter<br><code>${_bm_hosts_html}</code></td>
        <td>Hintergrundkarte (Kartenkacheln)</td>
        <td>Bei jedem Laden der Karte und bei jeder Bewegung des Kartenausschnitts</td>
        <td>IP-Adresse, User-Agent, Referer, Kachelkoordinaten (Zoomstufe, X, Y). Aus den Kachelkoordinaten l&auml;sst sich ableiten, welchen Kartenausschnitt Sie betrachtet haben</td>
      </tr>
BMROW
                cat > "$BM_SECTION_FILE" <<'BMSEC'
  <h2>Hintergrundkarte</h2>
  <p>Diese Instanz ist so konfiguriert, dass die Hintergrundkarte direkt von einem externen Anbieter geladen wird. Ihr Browser nimmt dabei bei jeder Kartenbewegung selbst Verbindung zu diesem Anbieter auf; der Anbieter ist in der Tabelle oben aufgef&uuml;hrt.</p>

BMSEC
                cat > "$BM_INTRO_FILE" <<'BMINTRO'
  Bei Kartenkacheln kommen die angefragten Kachelkoordinaten hinzu, aus denen sich ableiten l&auml;sst, welchen Kartenausschnitt Sie betrachten.
BMINTRO
                ;;
            unknown)
                cat > "$BM_ROW_FILE" <<'BMROW'
      <tr>
        <td>Kartenanbieter<br><code>nicht ermittelbar</code></td>
        <td>Hintergrundkarte (Kartenkacheln)</td>
        <td>Bei jedem Laden der Karte und bei jeder Bewegung des Kartenausschnitts</td>
        <td>IP-Adresse, User-Agent, Referer, Kachelkoordinaten (Zoomstufe, X, Y)</td>
      </tr>
BMROW
                cat > "$BM_SECTION_FILE" <<'BMSEC'
  <h2>Hintergrundkarte</h2>
  <p>Diese Instanz verwendet ein eigens konfiguriertes Kartenstil-Dokument, dessen Inhalt hier nicht ausgewertet werden konnte. Es ist daher nicht sichergestellt, dass keine Verbindung zu Dritten aufgebaut wird. Der Betreiber sollte diesen Abschnitt pr&uuml;fen und erg&auml;nzen.</p>

BMSEC
                # Cannot rule out a third-party tile fetch, so keep the clause:
                # over-disclosing here is the safe direction.
                cat > "$BM_INTRO_FILE" <<'BMINTRO'
  Bei Kartenkacheln kommen unter Umst&auml;nden die angefragten Kachelkoordinaten hinzu, aus denen sich ableiten l&auml;sst, welchen Kartenausschnitt Sie betrachten.
BMINTRO
                ;;
            *)
                # none: the browser only ever talks to this instance. Say so
                # plainly rather than hedging it, because it is the strongest
                # statement on this page and it is true.
                : > "$BM_ROW_FILE"
                # No third party receives tile coordinates, so the Grundsatz
                # clause saying otherwise is dropped entirely.
                : > "$BM_INTRO_FILE"
                cat > "$BM_SECTION_FILE" <<'BMSEC'
  <h2>Hintergrundkarte</h2>
  <p>Die Hintergrundkarte wird vollst&auml;ndig von dieser Instanz ausgeliefert. Kartenkacheln, Symbole und Schriften holt der Server selbst und speichert sie zwischen; Ihr Browser nimmt daf&uuml;r zu keinem Dritten Verbindung auf. Es wird deshalb auch nicht protokolliert, welchen Kartenausschnitt Sie betrachten.</p>

BMSEC
                ;;
        esac
        if [ "$APP_MODE" = "hub" ]; then
            cat > "$HUB_SECTION_FILE" <<'HUB_HTML'
  <h2>Hub-Modus: Mehrere Instanzen</h2>
  <p>Diese Instanz betreibt einen Hub, der Daten von mehreren unabhängigen Backends lädt. Die jeweiligen Betreiber der eingebundenen Instanzen sowie die Dienste <a href="https://www.openstreetmap.org/" target="_blank" rel="noopener">OpenStreetMap</a> und <a href="https://panoramax.xyz/" target="_blank" rel="noopener">Panoramax</a> können dabei Zugriffsdaten protokollieren. Die Datenschutzerklärungen der jeweiligen Betreiber sind maßgeblich.</p>

HUB_HTML
        fi
        # Escape & and / so they are literal in the sed replacement position.
        SAFE_IMP_NAME_FOR_SED=$(printf '%s'  "$SAFE_IMP_NAME"  | sed 's/[\/&]/\\&/g')
        SAFE_IMP_EMAIL_FOR_SED=$(printf '%s' "$SAFE_IMP_EMAIL" | sed 's/[\/&]/\\&/g')
        sed \
            -e "s/{{IMPRESSUM_NAME}}/$SAFE_IMP_NAME_FOR_SED/g" \
            -e "s/{{IMPRESSUM_EMAIL}}/$SAFE_IMP_EMAIL_FOR_SED/g" \
            /datenschutz.template.html | \
        awk -v hubfile="$HUB_SECTION_FILE" \
            -v bmrowfile="$BM_ROW_FILE" -v bmsecfile="$BM_SECTION_FILE" \
            -v bmintrofile="$BM_INTRO_FILE" -v extrowsfile="$EXT_ROWS_FILE" '
            function inline(f) {
                while ((getline line < f) > 0) print line
                close(f)
            }
            /\{\{HUB_PRIVACY_SECTION\}\}/    { inline(hubfile);   next }
            /\{\{BASEMAP_SERVICE_ROW\}\}/    { inline(bmrowfile); next }
            /\{\{BASEMAP_PRIVACY_SECTION\}\}/ { inline(bmsecfile); next }
            /\{\{BASEMAP_INTRO_CLAUSE\}\}/   { inline(bmintrofile); next }
            /\{\{EXT_SERVICE_ROWS\}\}/      { inline(extrowsfile); next }
            { print }
        ' > "$WEBROOT/datenschutz.html"
        rm -f "$HUB_SECTION_FILE" "$BM_ROW_FILE" "$BM_SECTION_FILE" "$BM_INTRO_FILE" "$EXT_ROWS_FILE"
    else
        {
            printf '<!DOCTYPE html>\n<html lang="de">\n<head>\n'
            printf '  <meta charset="utf-8">\n  <meta name="viewport" content="width=device-width, initial-scale=1">\n'
            printf '  <title>Datenschutzerkl\303\244rung</title>\n'
            printf '  <style>body{font-family:sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;line-height:1.6;color:#222}h1{font-size:1.6rem}</style>\n'
            printf '</head>\n<body>\n'
            printf '  <h1>Datenschutzerkl\303\244rung</h1>\n'
            printf '  <p>Die Datenschutzerkl\303\244rung des Betreibers wurde noch nicht konfiguriert.</p>\n'
            printf '</body>\n</html>\n'
        } > "$WEBROOT/datenschutz.html"
    fi
fi

# Write placeholder federation-status.json and metrics so nginx can serve
# the endpoints immediately before the first cron tick (60 s).
#
# The placeholder /metrics MUST emit a valid `spielplatz_poll_generated_timestamp`
# gauge — operators alerting on `time() - spielplatz_poll_generated_timestamp > N`
# need a real value during the boot window, otherwise a crashed cron during
# startup cannot be distinguished from a healthy hub before its first tick.
INIT_TS_ISO=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
INIT_TS_UNIX=$(date -u +%s)
if [ ! -f "$WEBROOT/federation-status.json" ]; then
    printf '{"generated_at":"%s","poll_interval_seconds":60,"backends":{}}\n' \
        "$INIT_TS_ISO" > "$WEBROOT/federation-status.json"
fi
if [ ! -f "$WEBROOT/metrics" ]; then
    {
        printf '# HELP spielplatz_poll_generated_timestamp Unix timestamp when this scrape was generated.\n'
        printf '# TYPE spielplatz_poll_generated_timestamp gauge\n'
        printf 'spielplatz_poll_generated_timestamp %s\n' "$INIT_TS_UNIX"
    } > "$WEBROOT/metrics"
fi

# Start crond in background, but only when the hub is actually polling (in
# standalone mode there's nothing to poll and the placeholder above stands
# in as a "polling not configured" sentinel — the placeholder's
# `spielplatz_poll_generated_timestamp` will quickly age past any sensible
# stale-observation threshold, which is the right signal for an operator
# scraping a non-hub container by mistake). Logs go to stderr so Docker
# picks them up; foreground supervision is not used (single-process
# container with a daemonised cron is the established pattern here).
if [ "$APP_MODE" = "hub" ]; then
    crond -b -L /dev/stderr
fi

exec nginx -g 'daemon off;'
