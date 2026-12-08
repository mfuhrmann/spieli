#!/bin/sh
# Full re-import of OSM data into PostGIS.
# Run via: docker compose run --rm importer
#
# Environment variables:
#   PBF_URL                Geofabrik .osm.pbf download URL
#                          Default: Hessen extract (≈ 300 MB, covers Fulda)
#   OSM_RELATION_ID        OSM relation ID of the target region (used for Nominatim bbox lookup)
#   OSM_BBOX               Optional bbox override: west,south,east,north (skips Nominatim).
#                          Padded like the Nominatim bbox.
#   OSM_BBOX_PADDING       Degrees to pad the bbox on each side (default: 0.20, at least 0.10).
#                          The outer 0.05° are cut off again after osm2pgsql (#1129).
#   OSM_PREFILTER_MIN_MB   Skip bbox pre-filter if source PBF is smaller than this (default: 20)
#   POSTGRES_HOST          Default: db
#   POSTGRES_PORT          Default: 5432
#   POSTGRES_DB            Default: osm
#   POSTGRES_USER          Default: osm
#   POSTGRES_PASSWORD      Required
#   OSM2PGSQL_THREADS      Default: 4
#   REIMPORT_INTERVAL_MIN_DAYS   Minimum days between automatic re-imports (daemon mode).
#                                Both MIN and MAX must be set to enable daemon mode.
#   REIMPORT_INTERVAL_MAX_DAYS   Maximum days between automatic re-imports (daemon mode).
#                                A uniformly random interval in [MIN, MAX] is chosen each cycle.
#   REIMPORT_JITTER_HOURS        Default: 6. A random 0–N h added to every scheduled wait
#                                (and before an overdue import at startup), so stacks that
#                                once imported together drift apart instead of keeping a
#                                shared slot forever (#882). 0 disables it.
#   API_ONLY                     When non-empty, skip PBF download and osm2pgsql import.
#                                Only re-apply api.sql and reload PostgREST. Use to update
#                                API functions (e.g. after a version bump) without a full
#                                re-import: docker compose run --rm -e API_ONLY=true importer

# `-e` aborts on any unchecked non-zero exit. The script's shebang is
# `#!/bin/sh` and the importer image's /bin/sh is busybox / dash, neither of
# which supports `set -o pipefail` (bash extension). The `envsubst | psql`
# pipeline that applies api.sql is therefore restructured to write to a
# tempfile via `> "$TMP_API_SQL"` so `set -e` catches envsubst failures,
# and psql is invoked with `-f "$TMP_API_SQL" -v ON_ERROR_STOP=1` so a SQL
# error inside api.sql aborts before the api.import_status UPSERT runs —
# matching the scheduled-importer spec scenario "Failed run does not
# update timestamp" without depending on `pipefail`.
set -e

PBF_URL="${PBF_URL:-https://download.geofabrik.de/europe/germany/hessen-latest.osm.pbf}"
PBF_FILE="/data/$(basename "$PBF_URL")"
PBF_BASENAME=$(basename "$PBF_FILE" .pbf)

OSM_BBOX="${OSM_BBOX:-}"
OSM_BBOX_PADDING="${OSM_BBOX_PADDING:-0.20}"
# The strip at the edge of the extract that is deleted again after osm2pgsql,
# in degrees (#1129). Not configurable: it is what makes the cheap
# `--strategy=simple` extract safe, see the trim step below.
OSM_BBOX_TRIM=0.05
OSM_BBOX_PADDING_MIN=0.10
OSM_PREFILTER_MIN_MB="${OSM_PREFILTER_MIN_MB:-20}"

POSTGRES_HOST="${POSTGRES_HOST:-db}"
POSTGRES_PORT="${POSTGRES_PORT:-5432}"
POSTGRES_DB="${POSTGRES_DB:-osm}"
POSTGRES_USER="${POSTGRES_USER:-osm}"
OSM2PGSQL_THREADS="${OSM2PGSQL_THREADS:-4}"

PG_MAX_PARALLEL_WORKERS="${PG_MAX_PARALLEL_WORKERS:-2}"
PG_MAX_PARALLEL_WORKERS_PER_GATHER="${PG_MAX_PARALLEL_WORKERS_PER_GATHER:-2}"
PG_MAX_PARALLEL_MAINTENANCE_WORKERS="${PG_MAX_PARALLEL_MAINTENANCE_WORKERS:-2}"
PG_MAINTENANCE_WORK_MEM="${PG_MAINTENANCE_WORK_MEM:-256MB}"
PG_WORK_MEM="${PG_WORK_MEM:-32MB}"

REIMPORT_INTERVAL_MIN_DAYS="${REIMPORT_INTERVAL_MIN_DAYS:-}"
REIMPORT_INTERVAL_MAX_DAYS="${REIMPORT_INTERVAL_MAX_DAYS:-}"
REIMPORT_STARTUP_JITTER_MAX_HOURS="${REIMPORT_STARTUP_JITTER_MAX_HOURS:-0}"
REIMPORT_JITTER_HOURS="${REIMPORT_JITTER_HOURS:-6}"
API_ONLY="${API_ONLY:-}"

# Validate PG_* before they reach envsubst → SQL. Strict regexes prevent
# both injection (the values flow into raw SQL via `SET … = '${VAR}';`) and
# silent kB-vs-MB confusion (PostgreSQL parses bare integers in memory GUCs
# as kilobytes — `PG_WORK_MEM=128` means 128 kB, not 128 MB).
for var in PG_MAX_PARALLEL_WORKERS PG_MAX_PARALLEL_WORKERS_PER_GATHER PG_MAX_PARALLEL_MAINTENANCE_WORKERS; do
    eval "value=\${$var}"
    case "$value" in
        ''|*[!0-9]*)
            echo "[importer] $var must be a positive integer (got: '$value')" >&2
            exit 1
            ;;
    esac
done
for var in PG_MAINTENANCE_WORK_MEM PG_WORK_MEM; do
    eval "value=\${$var}"
    # Only digits and a decimal point in front of the unit: the value also
    # lands in osm2pgsql's PGOPTIONS, where a space would start another option.
    case "$value" in
        *kB|*MB|*GB|*TB) number="${value%??}" ;;
        *) number='' ;;
    esac
    case "$number" in
        ''|[!0-9]*|*[!0-9.]*)
            echo "[importer] $var must be a number followed by a unit (kB|MB|GB|TB) (got: '$value')" >&2
            exit 1
            ;;
    esac
done
case "$OSM_BBOX_PADDING" in
    ''|*[!0-9.]*|*.*.*|.)
        echo "[importer] OSM_BBOX_PADDING must be a number of degrees, e.g. 0.20 (got: '$OSM_BBOX_PADDING')" >&2
        exit 1
        ;;
esac
# Below the minimum the trimmed strip would reach into the region itself.
if awk -v p="$OSM_BBOX_PADDING" -v m="$OSM_BBOX_PADDING_MIN" 'BEGIN { exit !(p < m) }'; then
    echo "[importer] WARNING: OSM_BBOX_PADDING=${OSM_BBOX_PADDING} is below the minimum, using ${OSM_BBOX_PADDING_MIN}" >&2
    OSM_BBOX_PADDING="$OSM_BBOX_PADDING_MIN"
fi
OSM_BBOX=$(printf '%s' "$OSM_BBOX" | tr -d ' ')
if [ -n "$OSM_BBOX" ] && ! printf '%s' "$OSM_BBOX" | grep -Eq '^-?[0-9]+(\.[0-9]+)?(,-?[0-9]+(\.[0-9]+)?){3}$'; then
    echo "[importer] OSM_BBOX must be west,south,east,north in degrees (got: '$OSM_BBOX')" >&2
    exit 1
fi

if [ "$PG_MAX_PARALLEL_WORKERS_PER_GATHER" -gt "$PG_MAX_PARALLEL_WORKERS" ] \
    || [ "$PG_MAX_PARALLEL_MAINTENANCE_WORKERS" -gt "$PG_MAX_PARALLEL_WORKERS" ]; then
    echo "[importer] PG_MAX_PARALLEL_WORKERS_PER_GATHER and PG_MAX_PARALLEL_MAINTENANCE_WORKERS must each be ≤ PG_MAX_PARALLEL_WORKERS ($PG_MAX_PARALLEL_WORKERS); PostgreSQL silently caps the excess otherwise" >&2
    exit 1
fi

export PGPASSWORD="$POSTGRES_PASSWORD"

# Helper: abort with an operator-facing message on stderr. Inside run_import's
# subshell this exits the subshell, so daemon mode reports the failed run and
# retries instead of killing the container.
fail() {
    echo "[importer] $*" >&2
    exit 1
}

# Helper: block until PostgreSQL accepts connections.
# `pg_isready` performs no authentication and does not verify POSTGRES_DB
# exists — it only proves the server is listening and out of startup/recovery.
# The first real query is what validates credentials.
_wait_for_db() {
    echo "[importer] Waiting for PostgreSQL at ${POSTGRES_HOST}:${POSTGRES_PORT}..."
    until pg_isready -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -q; do
        sleep 2
    done
    echo "[importer] PostgreSQL is ready."
}

# Daemon lock (#1096): one daemon per database. With the interval variables in
# .env, `docker compose run --rm importer` starts a second daemon next to the
# running service, not an import. It schedules its own run and sleeps, and the
# two then import independently and can overlap. The daemon therefore holds a
# session-level advisory lock for its lifetime, from a background psql session
# named after its container. A second daemon that finds the lock held refuses
# to start. The key differs from api.sql's apply lock (800800800).
#
# The holder loops so a database restart, which drops the session and the
# lock, is followed by a reconnect. The lock is released when the container
# stops, because its connection closes.
_DAEMON_LOCK_KEY=800800801
_DAEMON_APP_PREFIX="spieli-importer-daemon"

# Helper: print the application_name of the session holding the daemon lock,
# empty when none. A bigint advisory key below 2^32 appears in pg_locks as
# classid 0, objid <key>, objsubid 1. Fails (non-zero) when the query fails.
_daemon_lock_owner() {
    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -At -v ON_ERROR_STOP=1 -c "
        SELECT coalesce(a.application_name, '')
          FROM pg_locks l
          JOIN pg_stat_activity a ON a.pid = l.pid
         WHERE l.locktype = 'advisory' AND l.granted
           AND l.database = (SELECT oid FROM pg_database WHERE datname = current_database())
           AND l.classid = 0 AND l.objid = ${_DAEMON_LOCK_KEY} AND l.objsubid = 1
         LIMIT 1" 2>/dev/null
}

# Helper: refuse to run as a second daemon, otherwise take the lock in the
# background. Fails open: if the check itself cannot run, the daemon starts as
# before rather than restart-looping over a monitoring query.
_claim_daemon_lock() {
    _ME="${_DAEMON_APP_PREFIX} $(cat /etc/hostname 2>/dev/null || echo unknown)"
    if ! _OWNER=$(_daemon_lock_owner); then
        echo "[importer] WARNING: could not check for another importer daemon — starting anyway." >&2
        _OWNER=""
    fi
    if [ -n "$_OWNER" ]; then
        _OTHER=${_OWNER#"$_DAEMON_APP_PREFIX" }
        cat >&2 <<EOF
[importer] Another importer is already running in daemon mode (container ${_OTHER}).
[importer] Not starting a second one: it would only schedule its own import next to the first.
[importer] To import right now, stop the daemon, run a one-shot import, then start the daemon again:
[importer]   docker compose --profile <mode> stop importer
[importer]   docker compose --profile <mode> run --rm -e REIMPORT_INTERVAL_MIN_DAYS= -e REIMPORT_INTERVAL_MAX_DAYS= importer
[importer]   docker compose --profile <mode> up -d importer
[importer] See docs/ops/refresh-data.md.
EOF
        exit 1
    fi
    # A killed container does not always close its connection: its network
    # namespace can vanish before the FIN goes out, and the server then keeps
    # the session, and the lock, until TCP gives up, which takes hours. Server
    # keepalives detect the dead peer within ~30 s, and
    # client_connection_check_interval (PostgreSQL 14+) makes the sleeping
    # backend notice it and end, releasing the lock.
    _HOLD_OPTS="-c tcp_keepalives_idle=15 -c tcp_keepalives_interval=5 -c tcp_keepalives_count=3"
    _PGVER=$(psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -At -c "SHOW server_version_num" 2>/dev/null || echo 0)
    [ "${_PGVER:-0}" -ge 140000 ] 2>/dev/null && _HOLD_OPTS="$_HOLD_OPTS -c client_connection_check_interval=10s"
    (
        while :; do
            PGOPTIONS="$_HOLD_OPTS" PGAPPNAME="$_ME" psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" \
                -U "$POSTGRES_USER" -d "$POSTGRES_DB" -q \
                -c "SELECT pg_advisory_lock(${_DAEMON_LOCK_KEY})" \
                -c "SELECT pg_sleep(2147483)" >/dev/null 2>&1 || true
            sleep 10
        done
    ) &
}

# Helper: has an import ever completed successfully against this database?
#
# api.import_status is created near the end of api.sql — after every
# planet_osm-dependent view — so its existence proves a prior api.sql apply
# ran to completion, which in turn proves the planet_osm_* tables, the api
# schema and the web_anon role all exist. That makes it a stricter and more
# stable precondition than probing planet_osm_polygon directly, which
# osm2pgsql drops and renames mid-import. The name is schema-qualified, so
# the answer does not depend on the role's search_path.
#
# Prints "t" or "f" and returns 0 when the question was answered. Returns
# non-zero with psql's error text on stdout when the database could not be
# asked at all — callers MUST NOT read a failed probe as "fresh database".
# Because stderr is merged in to carry that error text, a warning on an
# otherwise successful probe lands above the verdict: callers read the LAST
# line, never the whole value.
# -X keeps a stray psqlrc out of the parsed output, -w never prompts for a
# password, and ON_ERROR_STOP makes a SQL error a non-zero exit rather than
# empty output (to_regclass itself returns NULL instead of erroring for a
# missing table or schema).
_has_completed_import() {
    psql -X -w -v ON_ERROR_STOP=1 \
        -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" \
        -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A \
        -c "SELECT to_regclass('api.import_status') IS NOT NULL" 2>&1
}

# Helper: clear importing flag. Called from EXIT trap inside run_import and
# after the successful UPSERT. Ignores errors — the table may not exist on
# the very first import (created by schema-apply), or the DB may be
# temporarily unreachable on container shutdown.
_clear_importing() {
    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -c "UPDATE api.import_status SET importing = false WHERE id = 1" \
        2>/dev/null || true
}

# The variables api.sql is rendered with. One list, so the applies and the
# hash below cannot disagree on what "this api.sql" means.
API_SQL_VARS='$OSM_RELATION_ID $PG_MAX_PARALLEL_WORKERS $PG_MAX_PARALLEL_WORKERS_PER_GATHER $PG_MAX_PARALLEL_MAINTENANCE_WORKERS $PG_MAINTENANCE_WORK_MEM $PG_WORK_MEM $SPIELI_VERSION $IMPRESSUM_URL $PRIVACY_URL $SITE_URL'

# ── Skipping an unchanged startup apply (#971) ──────────────────────────────
# Rebuilding playground_stats is the importer's memory peak, and the daemon
# used to do it on every start. An upgrade sweep therefore rebuilt each stack
# twice, the second time in the background, and two stacks' rebuilds
# overlapping took a 7.7 GB host into the OOM killer.
#
# A start may skip the apply only when BOTH still hold:
#   - the rendered api.sql is the one recorded by the last completed apply
#     (sql_hash: settings such as PG_WORK_MEM and the legal URLs included), and
#   - the live schema is still the one that apply produced (schema_fp: the api
#     functions and the playground_stats definition). Any other writer — a
#     rollback image that does not record, `make db-apply` of an edited file,
#     an import killed after osm2pgsql dropped the tables (cascading away the
#     view) — changes or removes those, so the fingerprint no longer matches
#     and the start applies as it always did.
# Recorded only after psql finished with ON_ERROR_STOP, so a partial apply is
# never recorded. In `public`, not `api`: PostgREST must not expose it.

_psql_q() {
    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A -q -c "$1"
}

# Fingerprint of the live schema, or empty when it cannot be read.
_schema_fingerprint() {
    _psql_q "SELECT md5(
               coalesce((SELECT string_agg(p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' || md5(p.prosrc), ',' ORDER BY 1)
                         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                         WHERE n.nspname = 'api'), '')
               || '|' ||
               coalesce((SELECT definition FROM pg_matviews
                         WHERE schemaname = 'public' AND matviewname = 'playground_stats'), 'missing'))" \
        2>/dev/null || true
}

# "sql_hash schema_fp" as recorded by the last completed apply, or empty.
_recorded_apply() {
    _psql_q "SELECT sql_hash || ' ' || schema_fp FROM public.spieli_schema_apply WHERE id = 1" \
        2>/dev/null || true
}

# Record a completed apply of the rendered file $1. Never fatal.
_record_apply() {
    _h=$(sha256sum "$1" | cut -c1-16)
    _fp=$(_schema_fingerprint)
    [ -n "$_fp" ] || return 0
    _psql_q "CREATE TABLE IF NOT EXISTS public.spieli_schema_apply (
               id int PRIMARY KEY, sql_hash text NOT NULL, schema_fp text NOT NULL,
               applied_at timestamptz NOT NULL DEFAULT now());
             ALTER TABLE public.spieli_schema_apply ADD COLUMN IF NOT EXISTS schema_fp text NOT NULL DEFAULT '';
             INSERT INTO public.spieli_schema_apply (id, sql_hash, schema_fp) VALUES (1, '$_h', '$_fp')
             ON CONFLICT (id) DO UPDATE SET sql_hash = EXCLUDED.sql_hash,
               schema_fp = EXCLUDED.schema_fp, applied_at = now();" >/dev/null 2>&1 || true
}

# Forget the record — before anything that can leave the schema half-built.
_forget_apply() {
    _psql_q "DELETE FROM public.spieli_schema_apply WHERE id = 1" >/dev/null 2>&1 || true
}

# True when the startup apply can be skipped (see above).
_apply_is_current() {
    _tmp=$(mktemp)
    envsubst "$API_SQL_VARS" < /api.sql > "$_tmp"
    _want="$(sha256sum "$_tmp" | cut -c1-16) $(_schema_fingerprint)"
    rm -f "$_tmp"
    _have=$(_recorded_apply)
    [ -n "$_have" ] && [ "${_want#* }" != "" ] && [ "$_have" = "$_want" ]
}

# The daemon is idle for a while (>= 30 min) and no heavy work is imminent.
# scripts/upgrade-stacks.sh waits for exactly this token before it moves on to
# the next stack, so keep the wording.
_settled() {
    [ "${1:-0}" -ge 1800 ] && echo "[importer] settled — idle for ${1}s"
    return 0
}

# Helper: a random non-negative integer from /dev/urandom. awk's srand()
# seeds from the current second, so containers started together (compose up,
# an upgrade sweep, a host reboot) all drew the *same* "random" interval and
# jitter — the opposite of what both exist for (#882).
_urandom_int() {
    od -An -N4 -tu4 /dev/urandom | tr -d ' '
}

# Helper: pick a uniformly random integer in [MIN_DAYS, MAX_DAYS].
_random_days() {
    echo $(( REIMPORT_INTERVAL_MIN_DAYS + $(_urandom_int) % (REIMPORT_INTERVAL_MAX_DAYS - REIMPORT_INTERVAL_MIN_DAYS + 1) ))
}

# Helper: random seconds in [0, HOURS h). HOURS must already be a validated
# decimal integer (see _int_or below); 0 gives 0.
_jitter_secs() {
    [ "$1" -gt 0 ] || { echo 0; return; }
    echo $(( $(_urandom_int) % ($1 * 3600) ))
}

# Helper: print $2 as a decimal integer, or $3 with a warning naming $1 when
# it is not one. Spaces are trimmed and leading zeros dropped — "08" would
# otherwise be read as invalid octal by $(( )) and abort the script — and a
# typo like "6h" no longer silently disables a setting (#882 review).
_int_or() {
    _v=$(printf '%s' "$2" | tr -d ' ')
    case "$_v" in
        ''|*[!0-9]*) echo "[importer] WARNING: $1=\"$2\" is not a whole number — using $3." >&2; echo "$3" ;;
        *) printf '%s\n' "$_v" | sed 's/^0*\(.\)/\1/' ;;
    esac
}

# Helper: an epoch second as UTC, for log lines an operator can compare across
# stacks without knowing when the line was written.
_at() {
    date -u -d "@$1" '+%Y-%m-%d %H:%M UTC' 2>/dev/null || echo "epoch $1"
}

# =========================================================================== #
# run_import — full import pipeline in a subshell.
#
# Running in a subshell ( ) isolates the EXIT trap so TMP_API_SQL and the
# importing flag are always cleaned up on exit (success, failure, or signal)
# without interfering with the parent daemon loop's trap context.
# =========================================================================== #
run_import() (
    set -e

    # --------------------------------------------------------------------------- #
    # Wait for PostGIS to be ready
    # --------------------------------------------------------------------------- #
    _wait_for_db

    # --------------------------------------------------------------------------- #
    # Download PBF — re-download only if Geofabrik has a newer version.
    # wget -N sends If-Modified-Since using the local file's mtime; the server
    # returns 304 Not Modified when the extract hasn't changed, skipping the
    # download. When a newer extract is available wget updates the file and its
    # mtime, which automatically invalidates the bbox and tag-filter caches
    # below (they use -nt comparisons against the source PBF; the tag-filter
    # cache is also invalidated when TAG_FILTERS changes, see Step 2).
    # --------------------------------------------------------------------------- #
    if [ -f "$PBF_FILE" ]; then
        if ! osmium fileinfo "$PBF_FILE" > /dev/null 2>&1; then
            echo "[importer] Cached $PBF_FILE is corrupt or incomplete — re-downloading..."
            rm -f "$PBF_FILE"
            wget --progress=dot:giga -O "$PBF_FILE" "$PBF_URL"
        else
            echo "[importer] Checking for updated PBF at $PBF_URL ..."
            wget --progress=dot:giga -N -P /data/ "$PBF_URL"
        fi
    else
        echo "[importer] Downloading $PBF_URL ..."
        wget --progress=dot:giga -O "$PBF_FILE" "$PBF_URL"
    fi
    echo "[importer] PBF ready: $(du -sh "$PBF_FILE" | cut -f1)"

    # --------------------------------------------------------------------------- #
    # Step 1 — Bbox pre-filter: clip PBF to region bounding box
    # --------------------------------------------------------------------------- #
    SKIP_PREFILTER=0
    IMPORT_PBF="$PBF_FILE"

    # Skip for already-small source PBFs (city-level extracts, etc.)
    PBF_SIZE_MB=$(du -m "$PBF_FILE" | cut -f1)
    if [ "$PBF_SIZE_MB" -lt "$OSM_PREFILTER_MIN_MB" ]; then
        echo "[importer] Source PBF is small (${PBF_SIZE_MB} MB < ${OSM_PREFILTER_MIN_MB} MB), skipping bbox pre-filter"
        SKIP_PREFILTER=1
    fi

    if [ "$SKIP_PREFILTER" -eq 0 ]; then
        REGION_BBOX=""
        if [ -n "$OSM_BBOX" ]; then
            echo "[importer] Using OSM_BBOX override: $OSM_BBOX"
            REGION_BBOX="$OSM_BBOX"
        else
            echo "[importer] Querying Nominatim for bbox of relation ${OSM_RELATION_ID}..."
            NOMINATIM_RESPONSE=$(curl -sf --max-time 15 \
                "https://nominatim.openstreetmap.org/lookup?osm_ids=R${OSM_RELATION_ID}&format=json" \
                -H "User-Agent: spielplatzkarte-importer/1.0" || true)

            RAW_BBOX=$(echo "$NOMINATIM_RESPONSE" | jq -r '.[0].boundingbox // empty' 2>/dev/null || true)

            if [ -z "$RAW_BBOX" ]; then
                echo "[importer] WARNING: bbox lookup failed, importing full PBF"
                SKIP_PREFILTER=1
            else
                # Nominatim returns [south, north, west, east]; reorder to west,south,east,north
                REGION_BBOX=$(echo "$RAW_BBOX" | jq -r '"\(.[2]),\(.[0]),\(.[3]),\(.[1])"')
            fi
        fi
    fi

    # The extract is cut with --strategy=simple, which keeps exactly the nodes
    # inside the box: a way or multipolygon that crosses its edge comes out
    # truncated (a playground 924 m² → 160 m² in the #1129 test) or not at
    # all. --strategy=smart completes such objects, but it needs about 4 GB
    # RAM on x86-64 whatever the size of the region; simple about 2.2 GB.
    # So the box is padded, and after osm2pgsql every object that is not
    # wholly inside the box shrunk by OSM_BBOX_TRIM is deleted (TRIM_BBOX):
    # a truncated object had nodes beyond the edge, so it lies within that
    # strip. What is left is identical to a smart extract for everything
    # spieli reads — measured on Landkreis Fulda, 389 of 389 playgrounds in
    # the region, same geometry. The padding applies to OSM_BBOX as well:
    # an unpadded box would cut objects at the region's own boundary.
    TRIM_BBOX=""
    if [ "$SKIP_PREFILTER" -eq 0 ]; then
        RESOLVED_BBOX=$(printf '%s' "$REGION_BBOX" | awk -F, -v pad="$OSM_BBOX_PADDING" \
            '{ printf "%.6f,%.6f,%.6f,%.6f", $1-pad, $2-pad, $3+pad, $4+pad }')
        TRIM_BBOX=$(printf '%s' "$RESOLVED_BBOX" | awk -F, -v t="$OSM_BBOX_TRIM" \
            '{ printf "%.6f,%.6f,%.6f,%.6f", $1+t, $2+t, $3-t, $4-t }')
        echo "[importer] Resolved bbox (padded ${OSM_BBOX_PADDING}°): $RESOLVED_BBOX"
    fi

    if [ "$SKIP_PREFILTER" -eq 0 ]; then
        BBOX_PBF="/data/${PBF_BASENAME}_${OSM_RELATION_ID}.pbf"

        # Like the tag-filter cache below, the extract is only valid for the
        # box and strategy it was cut with; both sit next to it, so a changed
        # padding (or the switch from smart, #1129) re-cuts it.
        BBOX_EXTRACT_KEY="simple $RESOLVED_BBOX"
        BBOX_CACHE_OK=0
        if [ -f "$BBOX_PBF" ] && [ "$(cat "$BBOX_PBF.extract" 2>/dev/null)" != "$BBOX_EXTRACT_KEY" ]; then
            echo "[importer] Bbox or extract strategy changed since $BBOX_PBF was cut — re-running osmium extract"
        elif [ -f "$BBOX_PBF" ] && [ "$BBOX_PBF" -nt "$PBF_FILE" ]; then
            BBOX_SIZE=$(wc -c < "$BBOX_PBF")
            if [ "$BBOX_SIZE" -ge 10240 ]; then
                BBOX_CACHE_OK=1
                echo "[importer] Bbox cache hit: $BBOX_PBF is newer than source, skipping osmium extract"
            else
                echo "[importer] WARNING: bbox cache is suspiciously small (${BBOX_SIZE} bytes) — likely corrupt or empty. Invalidating and re-running osmium..."
                rm -f "$BBOX_PBF"
            fi
        fi
        if [ "$BBOX_CACHE_OK" -eq 0 ]; then
            echo "[importer] Running osmium extract (bbox=$RESOLVED_BBOX)..."
            BBOX_TMP=$(mktemp -p /data .bbox.XXXXXX.pbf)
            trap 'rm -f "$BBOX_TMP"' EXIT
            osmium extract \
                --overwrite \
                --bbox="$RESOLVED_BBOX" \
                --strategy=simple \
                -o "$BBOX_TMP" \
                "$PBF_FILE"
            mv "$BBOX_TMP" "$BBOX_PBF"
            printf '%s' "$BBOX_EXTRACT_KEY" > "$BBOX_PBF.extract"
            trap - EXIT
            echo "[importer] Bbox extract complete: $(du -sh "$BBOX_PBF" | cut -f1)"
        fi

        IMPORT_PBF="$BBOX_PBF"
    fi

    # --------------------------------------------------------------------------- #
    # Step 2 — Tag filter: keep only objects the app actually queries
    # --------------------------------------------------------------------------- #
    TAGS_PBF="/data/${PBF_BASENAME}_${OSM_RELATION_ID}_tags.pbf"

    # What osmium keeps. One expression per line, no spaces inside one.
    # w/barrier=fence: fences mapped as their own way around a playground
    # (#773) — read by playground_stats.fence_cover.
    TAG_FILTERS="
    n/natural=tree
    w/natural=tree_row
    n/leisure=playground
    n/leisure=pitch
    n/leisure=fitness_station
    n/leisure=picnic_table
    n/amenity=bench
    n/amenity=shelter
    n/amenity=toilets
    n/amenity=ice_cream
    n/amenity=cafe
    n/amenity=restaurant
    n/highway=bus_stop
    n/shop=bakery
    n/shop=chemist
    n/shop=supermarket
    n/shop=convenience
    n/emergency
    n/playground
    w/leisure=playground
    w/leisure=pitch
    w/leisure=fitness_station
    w/leisure=picnic_table
    w/amenity=bench
    w/amenity=shelter
    w/amenity=toilets
    w/amenity=ice_cream
    w/amenity=cafe
    w/amenity=restaurant
    w/shop=bakery
    w/shop=chemist
    w/shop=supermarket
    w/shop=convenience
    w/playground
    w/barrier=fence
    r/leisure=playground
    r/leisure=pitch
    r/type=multipolygon
    r/boundary=administrative
"
    # The cache is only valid for the filter list it was built with: a list
    # extended by an upgrade (as #773 did) would otherwise keep serving the
    # old extract until the source PBF happens to change, and the new tags
    # would silently never arrive. The hash sits next to the cache. Taken over
    # the sorted expressions, so re-indenting the list does not count as a
    # change (osmium does not care about their order either).
    # shellcheck disable=SC2086  # word-split on purpose
    TAGS_FILTER_HASH=$(printf '%s\n' $TAG_FILTERS | sort | sha256sum | cut -c1-16)

    TAGS_CACHE_OK=0
    if [ -f "$TAGS_PBF" ] && [ "$(cat "$TAGS_PBF.filter" 2>/dev/null)" != "$TAGS_FILTER_HASH" ]; then
        echo "[importer] Tag-filter list changed since $TAGS_PBF was built — re-running osmium tags-filter"
    elif [ -f "$TAGS_PBF" ] && [ "$TAGS_PBF" -nt "$IMPORT_PBF" ]; then
        TAGS_SIZE=$(wc -c < "$TAGS_PBF")
        if [ "$TAGS_SIZE" -ge 10240 ]; then
            TAGS_CACHE_OK=1
            echo "[importer] Tag-filter cache hit: $TAGS_PBF is newer than source, skipping osmium tags-filter"
        else
            echo "[importer] WARNING: tags cache is suspiciously small (${TAGS_SIZE} bytes) — likely corrupt or empty. Invalidating and re-running osmium..."
            rm -f "$TAGS_PBF"
        fi
    fi
    if [ "$TAGS_CACHE_OK" -eq 0 ]; then
        echo "[importer] Running osmium tags-filter..."
        TAGS_TMP=$(mktemp -p /data .tags.XXXXXX.pbf)
        trap 'rm -f "$TAGS_TMP"' EXIT
        # shellcheck disable=SC2086  # TAG_FILTERS is a word list by design
        osmium tags-filter \
            --overwrite \
            -o "$TAGS_TMP" \
            "$IMPORT_PBF" \
            $TAG_FILTERS
        mv "$TAGS_TMP" "$TAGS_PBF"
        printf '%s' "$TAGS_FILTER_HASH" > "$TAGS_PBF.filter"
        trap - EXIT
        echo "[importer] Tag-filter complete: $(du -sh "$TAGS_PBF" | cut -f1)"
    fi

    IMPORT_PBF="$TAGS_PBF"

    # --------------------------------------------------------------------------- #
    # Import with osm2pgsql
    # --------------------------------------------------------------------------- #
    # Signal hub that data is being rebuilt. The flag is cleared unconditionally
    # by the EXIT trap so a killed or failed importer never leaves it stuck true.
    # Uses `|| true` because api.import_status may not exist on the first-ever
    # import (the table is created by the schema-apply step below).
    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -c "UPDATE api.import_status SET importing = true WHERE id = 1" \
        2>/dev/null || true
    # In POSIX sh, EXIT trap does not fire on SIGTERM/SIGINT — add explicit
    # signal handlers that call exit so the EXIT trap below runs on container stop.
    trap 'exit' TERM INT
    trap '_clear_importing' EXIT

    # osm2pgsql recreates the planet_osm_* tables, cascading away the views
    # built on them; a kill from here until api.sql is re-applied leaves the
    # schema half-built, so the record must not survive it.
    _forget_apply
    echo "[importer] Starting osm2pgsql import on $IMPORT_PBF..."
    # The PG_* tuning reaches the server through api.sql's ALTER SYSTEM, which
    # runs only *after* osm2pgsql — so on a fresh volume osm2pgsql's index
    # builds and clustering would run on PostgreSQL's defaults (#1130). Pass
    # the per-session values to osm2pgsql's own connections via libpq instead.
    # max_parallel_workers is a server-wide cap and stays with ALTER SYSTEM.
    # The values were validated at the top (digits and a unit only).
    PGOPTIONS="-c maintenance_work_mem=${PG_MAINTENANCE_WORK_MEM} -c max_parallel_maintenance_workers=${PG_MAX_PARALLEL_MAINTENANCE_WORKERS} -c work_mem=${PG_WORK_MEM}" \
    osm2pgsql \
        --host     "$POSTGRES_HOST" \
        --port     "$POSTGRES_PORT" \
        --database "$POSTGRES_DB"   \
        --username "$POSTGRES_USER" \
        --slim     \
        --drop     \
        --hstore   \
        --number-processes "$OSM2PGSQL_THREADS" \
        "$IMPORT_PBF"

    echo "[importer] osm2pgsql finished."

    # Trim the edge of the extract (#1129): delete every object not wholly
    # inside TRIM_BBOX, which removes what --strategy=simple truncated at the
    # box edge (see where RESOLVED_BBOX is built). The region's own boundary
    # is kept whatever happens; it lies inside the box by construction.
    if [ -n "$TRIM_BBOX" ]; then
        echo "[importer] Trimming objects outside $TRIM_BBOX..."
        _TRIM_SQL=""
        for _t in point line polygon roads; do
            _TRIM_SQL="${_TRIM_SQL}DELETE FROM planet_osm_${_t} WHERE osm_id <> -${OSM_RELATION_ID} AND NOT ST_CoveredBy(way, ST_Transform(ST_MakeEnvelope(${TRIM_BBOX}, 4326), 3857));
"
        done
        psql -v ON_ERROR_STOP=1 -q \
            -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
            -c "$_TRIM_SQL"
        echo "[importer] Trim complete."
    fi

    # Sanity check: any legitimate Bundesland import produces at least some
    # playground polygons. Zero means the PBF was empty or corrupt — the import
    # succeeded structurally but the database is now effectively empty.
    _PLAYGROUND_COUNT=$(psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" \
        -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -t -c "SELECT count(*) FROM planet_osm_polygon WHERE leisure = 'playground'" \
        2>/dev/null | tr -d ' \n')
    if [ -z "$_PLAYGROUND_COUNT" ] || [ "$_PLAYGROUND_COUNT" -eq 0 ]; then
        fail "osm2pgsql imported 0 playground polygons — the PBF is likely empty or corrupt. Delete the cached PBF files and re-run: docker run --rm -v <pbf_cache_volume>:/data alpine sh -c 'rm -f /data/*_${OSM_RELATION_ID}*.pbf /data/*_${OSM_RELATION_ID}*.pbf.filter'"
    fi
    echo "[importer] Verified: ${_PLAYGROUND_COUNT} playground polygons imported."

    # --------------------------------------------------------------------------- #
    # Create PostgREST API schema (views / functions)
    # --------------------------------------------------------------------------- #
    echo "[importer] Applying API schema..."
    # Stage the env-substituted SQL in a tempfile, then run psql against it with
    # `-f` and `ON_ERROR_STOP=1`. POSIX sh has no `pipefail`, so a piped
    # `envsubst | psql` would silently succeed on an envsubst failure — staging
    # via a tempfile lets `set -e` abort us properly when envsubst fails, AND
    # `ON_ERROR_STOP=1` aborts on any SQL error inside api.sql. Together these
    # guarantee the api.import_status UPSERT below only runs on a fully-applied
    # schema (matches scheduled-importer spec "Failed run does not update
    # timestamp").
    TMP_API_SQL=$(mktemp)
    trap 'rm -f "$TMP_API_SQL"; _clear_importing' EXIT
    envsubst "$API_SQL_VARS" < /api.sql > "$TMP_API_SQL"
    psql -v ON_ERROR_STOP=1 \
        -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -f "$TMP_API_SQL"
    _record_apply "$TMP_API_SQL"

    # --------------------------------------------------------------------------- #
    # Record successful import timestamp (read by get_meta / federation-status).
    # Two timestamps are persisted:
    #   - last_import_at: when this script ran (operator-facing; "is the cron
    #     healthy?")
    #   - osm_data_timestamp: the `osmosis_replication_timestamp` from the source
    #     PBF header (user-facing; "how old is the data I'm looking at?")
    # These diverge whenever the importer runs more often than Geofabrik
    # refreshes its extracts — `last_import_at` can be "5 min ago" while the
    # OSM data itself is up to a week old.
    # --------------------------------------------------------------------------- #

    # Extract the OSM replication timestamp from the original PBF (before our
    # bbox+tags filtering, which can drop the header on some osmium versions).
    # `osmium fileinfo --json` emits ISO-8601 already — pass straight to psql.
    # Fall back to NULL if the header is missing (some non-Geofabrik PBFs).
    OSM_DATA_TS=$(osmium fileinfo --json "$PBF_FILE" 2>/dev/null \
        | jq -r '.header.option.osmosis_replication_timestamp // empty' 2>/dev/null || true)

    if [ -n "$OSM_DATA_TS" ]; then
        echo "[importer] Source PBF replication timestamp: $OSM_DATA_TS"
        OSM_DATA_TS_SQL="'${OSM_DATA_TS}'::timestamptz"
    else
        echo "[importer] WARNING: source PBF lacks osmosis_replication_timestamp header — osm_data_timestamp will be NULL."
        OSM_DATA_TS_SQL="NULL"
    fi

    psql -v ON_ERROR_STOP=1 \
        -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -c "INSERT INTO api.import_status (id, last_import_at, osm_data_timestamp, importing)
            VALUES (1, now(), ${OSM_DATA_TS_SQL}, false)
            ON CONFLICT (id) DO UPDATE
            SET last_import_at      = EXCLUDED.last_import_at,
                osm_data_timestamp  = COALESCE(EXCLUDED.osm_data_timestamp, api.import_status.osm_data_timestamp),
                importing           = false;"

    # --------------------------------------------------------------------------- #
    # Write legal content to api.legal_content (data-node: no nginx webroot).
    # Skipped silently when IMPRESSUM_NAME / IMPRESSUM_ADDRESS are not set.
    # --------------------------------------------------------------------------- #
    if [ -n "${IMPRESSUM_NAME:-}" ] && [ -n "${IMPRESSUM_ADDRESS:-}" ]; then
        _html_escape() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
        _IMP_NAME=$(    _html_escape "${IMPRESSUM_NAME}")
        _IMP_ORG=$(     _html_escape "${IMPRESSUM_ORG:-}")
        _IMP_ADDRESS=$( _html_escape "${IMPRESSUM_ADDRESS}")
        _IMP_EMAIL=$(   _html_escape "${IMPRESSUM_EMAIL:-}")
        _IMP_PHONE=$(   _html_escape "${IMPRESSUM_PHONE:-}")

        IMPRESSUM_HTML=$(
            printf '<!DOCTYPE html>\n<html lang="de">\n<head>\n'
            printf '  <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\n'
            printf '  <title>Impressum</title>\n'
            printf '  <style>body{font-family:sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;line-height:1.6;color:#222}h1{font-size:1.6rem}a{color:#1a6b3a}</style>\n'
            printf '</head>\n<body>\n  <h1>Impressum</h1>\n'
            printf '  <p>%s</p>\n' "$_IMP_NAME"
            [ -n "$_IMP_ORG" ]     && printf '  <p>%s</p>\n' "$_IMP_ORG"
            printf '  <p>%s</p>\n' "$_IMP_ADDRESS"
            [ -n "$_IMP_EMAIL" ]   && printf '  <p>E-Mail: <a href="mailto:%s">%s</a></p>\n' "$_IMP_EMAIL" "$_IMP_EMAIL"
            [ -n "$_IMP_PHONE" ]   && printf '  <p>Tel: %s</p>\n' "$_IMP_PHONE"
            printf '</body>\n</html>\n'
        )
        _EMAIL_PART=""
        [ -n "$_IMP_EMAIL" ] && _EMAIL_PART="<br>E-Mail: <a href=\"mailto:${_IMP_EMAIL}\">${_IMP_EMAIL}</a>"
        DATENSCHUTZ_HTML=$(printf '%s' "<!DOCTYPE html>
<html lang=\"de\"><head><meta charset=\"utf-8\">
<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">
<title>Datenschutzerklärung</title>
<style>body{font-family:sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;line-height:1.6;color:#222}h1{font-size:1.6rem}h2{font-size:1.2rem;margin-top:2rem}a{color:#1a6b3a}</style>
</head><body>
<h1>Datenschutzerklärung</h1>
<h2>Verantwortliche Person</h2>
<p>${_IMP_NAME}${_EMAIL_PART}</p>
<h2>Grundsatz</h2>
<p>Diese Anwendung erhebt keine Nutzerkonten, setzt keine Tracking-Cookies und führt keine Analyse des Nutzerverhaltens durch.</p>
<h2>Kartendaten</h2>
<p>Die Anwendung verwendet Geodaten aus <a href=\"https://www.openstreetmap.org/\">OpenStreetMap</a> (ODbL). Die Daten sind öffentlich zugänglich.</p>
<h2>Standortsuche (Nominatim)</h2>
<p>Für die Ortssuche wird die Nominatim-API abgefragt. Dabei wird der Suchbegriff übertragen.</p>
<h2>Fotos (Panoramax)</h2>
<p>Sofern Fotos verfügbar sind, werden diese von Panoramax geladen. Es gelten deren Datenschutzbestimmungen.</p>
<h2>Standortbestimmung</h2>
<p>Die Standortfunktion wird nur auf ausdrücklichen Wunsch aktiviert und nicht gespeichert.</p>
<h2>Serverprotokolle</h2>
<p>Der Betreiber ist für die Protokollierung durch die Hosting-Infrastruktur verantwortlich.</p>
<h2>Kontakt</h2>
<p>${_IMP_NAME}${_EMAIL_PART}</p>
</body></html>")

        # Escape single quotes for embedding in SQL literal (replace ' with '')
        IMP_SQL=$(printf '%s' "$IMPRESSUM_HTML"   | sed "s/'/''/g")
        DS_SQL=$(printf  '%s' "$DATENSCHUTZ_HTML" | sed "s/'/''/g")

        psql -v ON_ERROR_STOP=1 \
            -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
            -c "INSERT INTO api.legal_content (type, content, updated_at) VALUES
                  ('impressum',   '$IMP_SQL', now()),
                  ('datenschutz', '$DS_SQL',  now())
                ON CONFLICT (type) DO UPDATE
                  SET content = EXCLUDED.content, updated_at = now();"
        echo "[importer] Legal content written to api.legal_content."
    fi

    # --------------------------------------------------------------------------- #
    # Notify PostgREST to reload its schema cache
    # --------------------------------------------------------------------------- #
    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -c "NOTIFY pgrst, 'reload schema';"

    echo "[importer] Done. PostgREST schema reloaded."
)

# =========================================================================== #
# run_api_apply — apply api.sql only, skip PBF/osm2pgsql (API_ONLY=true).
# =========================================================================== #
run_api_apply() (
    set -e

    # No mode banner here: this function is called both from API_ONLY mode and
    # from daemon startup, and printing "API_ONLY mode" on the daemon path made
    # bug reports read as though API_ONLY had been set when it had not (#759).
    # Each call site announces its own mode.
    _wait_for_db

    echo "[importer] Applying API schema..."
    TMP_API_SQL=$(mktemp)
    trap 'rm -f "$TMP_API_SQL"' EXIT
    envsubst "$API_SQL_VARS" < /api.sql > "$TMP_API_SQL"
    psql -v ON_ERROR_STOP=1 \
        -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -f "$TMP_API_SQL"
    _record_apply "$TMP_API_SQL"

    psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
        -c "NOTIFY pgrst, 'reload schema';"

    echo "[importer] Done. PostgREST schema reloaded."
)

# =========================================================================== #
# Execution — one-shot or daemon mode
# =========================================================================== #

if [ -n "$API_ONLY" ]; then
    # ── API-only mode ────────────────────────────────────────────────────── #
    echo "[importer] API_ONLY mode — skipping PBF download and osm2pgsql import."
    _wait_for_db

    # api.sql cannot be applied before the first import has created the
    # planet_osm_* tables. Exit 0 with a diagnosis instead of dying inside
    # api.sql, so a sequential upgrade sweep (scripts/upgrade-stacks.sh) is not
    # aborted by one stack that has never completed an import.
    #
    # Only a definitive "f" short-circuits. A failed probe falls through to
    # run_api_apply on purpose: API_ONLY is an explicit operator request, so
    # the real psql error belongs in the operator's terminal.
    if _IMPORT_STATE=$(_has_completed_import) &&
        [ "$(printf '%s\n' "$_IMPORT_STATE" | tail -n 1)" = "f" ]; then
        echo "[importer] No completed import on record — nothing to apply yet."
        echo "[importer] Run a full import first: docker compose run --rm importer"
        exit 0
    fi

    run_api_apply
elif [ -n "$REIMPORT_INTERVAL_MIN_DAYS" ] && [ -n "$REIMPORT_INTERVAL_MAX_DAYS" ]; then
    # ── Daemon mode ─────────────────────────────────────────────────────────── #
    # Validate before anything sleeps on them: a non-integer used to abort the
    # shell arithmetic and restart-loop the container, and MIN > MAX made
    # _random_days divide by zero or return a negative interval — which the
    # grace check then read as overdue, importing back to back.
    REIMPORT_INTERVAL_MIN_DAYS=$(_int_or REIMPORT_INTERVAL_MIN_DAYS "$REIMPORT_INTERVAL_MIN_DAYS" 1)
    REIMPORT_INTERVAL_MAX_DAYS=$(_int_or REIMPORT_INTERVAL_MAX_DAYS "$REIMPORT_INTERVAL_MAX_DAYS" "$REIMPORT_INTERVAL_MIN_DAYS")
    [ "$REIMPORT_INTERVAL_MIN_DAYS" -ge 1 ] || REIMPORT_INTERVAL_MIN_DAYS=1
    if [ "$REIMPORT_INTERVAL_MIN_DAYS" -gt "$REIMPORT_INTERVAL_MAX_DAYS" ]; then
        echo "[importer] WARNING: REIMPORT_INTERVAL_MIN_DAYS > MAX_DAYS — swapping them." >&2
        _t=$REIMPORT_INTERVAL_MIN_DAYS
        REIMPORT_INTERVAL_MIN_DAYS=$REIMPORT_INTERVAL_MAX_DAYS
        REIMPORT_INTERVAL_MAX_DAYS=$_t
    fi
    REIMPORT_JITTER_HOURS=$(_int_or REIMPORT_JITTER_HOURS "$REIMPORT_JITTER_HOURS" 6)
    REIMPORT_STARTUP_JITTER_MAX_HOURS=$(_int_or REIMPORT_STARTUP_JITTER_MAX_HOURS "$REIMPORT_STARTUP_JITTER_MAX_HOURS" 0)

    echo "[importer] Daemon mode: interval ${REIMPORT_INTERVAL_MIN_DAYS}–${REIMPORT_INTERVAL_MAX_DAYS} days, jitter up to ${REIMPORT_JITTER_HOURS}h."
    if [ "$REIMPORT_INTERVAL_MIN_DAYS" = "$REIMPORT_INTERVAL_MAX_DAYS" ] && [ "$REIMPORT_JITTER_HOURS" = 0 ]; then
        echo "[importer] WARNING: REIMPORT_INTERVAL_MIN_DAYS = MAX_DAYS and REIMPORT_JITTER_HOURS=0 — each import starts a fixed interval after the previous one finished, so stacks with similar import times that once imported together keep doing so (#882)." >&2
    fi

    # One daemon per database (#1096). Checked before anything writes: a second
    # daemon used to reset the importing flag of a running import here.
    _wait_for_db
    _claim_daemon_lock

    # Clear any stuck importing flag left by a previously SIGKILL'd container.
    # POSIX sh EXIT traps don't fire on SIGKILL, so this startup reset is the
    # reliable fallback.
    _clear_importing

    # Apply api.sql on startup so schema changes from a new image take effect
    # immediately — even when the PBF reimport is deferred by the grace check
    # below. Without this, a Watchtower image update would leave the app
    # running against the old schema for up to REIMPORT_INTERVAL days.
    #
    # Skipped when no import has ever completed: api.sql references the
    # planet_osm_* tables, which only exist after the first import, so applying
    # it here would fail and restart-loop the container before run_import is
    # ever reached (#759). run_import applies the schema itself once the import
    # is done.
    #
    # The grace check below keys off the same api.import_status sentinel, which
    # is what makes deferring safe: no sentinel means the grace check also finds
    # no timestamp and falls straight through to the import. The only wait that
    # can intervene is the deliberate fresh-install stagger
    # (REIMPORT_STARTUP_JITTER_MAX_HOURS) — never a grace sleep.
    _wait_for_db

    # Retry the probe a few times so a transient hiccup — a connection-slot
    # spike right after a Watchtower restart, say — is not mistaken for a
    # verdict. An unanswered probe must never be read as "fresh database":
    # doing so would silently skip the schema apply on a populated node and
    # leave the new image on the old schema for up to REIMPORT_INTERVAL days,
    # which is the exact regression this startup apply exists to prevent.
    IMPORT_STATE=""
    PROBE_TRY=1
    while [ "$PROBE_TRY" -le 3 ]; do
        if IMPORT_STATE=$(_has_completed_import); then
            # Keep only the last line: the probe merges stderr into its output
            # so a failure carries psql's diagnosis, but that also means a
            # warning on an otherwise successful probe would prefix the verdict
            # and match neither "t" nor "f" below — reading a populated node as
            # "unknown" and skipping the apply it needs.
            IMPORT_STATE=$(printf '%s\n' "$IMPORT_STATE" | tail -n 1)
            break
        fi
        echo "[importer] Could not determine import state (attempt ${PROBE_TRY}/3): ${IMPORT_STATE}" >&2
        IMPORT_STATE=""
        PROBE_TRY=$((PROBE_TRY + 1))
        if [ "$PROBE_TRY" -le 3 ]; then
            sleep 5
        fi
    done

    # Skip the apply when this exact api.sql was already applied to completion
    # (#971). Rebuilding playground_stats is the memory peak of the whole
    # importer, and the startup apply ran it on EVERY restart: an upgrade sweep
    # applied each stack's schema twice (API_ONLY, then again here, in the
    # background), and two stacks' rebuilds overlapping took a 7.7 GB host into
    # the OOM killer. A new image with a changed api.sql still applies at once.
    if [ "$IMPORT_STATE" = "t" ] && _apply_is_current; then
        echo "[importer] api.sql and the live schema unchanged since the last completed apply — skipping the startup apply."
    elif [ "$IMPORT_STATE" = "t" ]; then
        echo "[importer] Applying API schema on startup (image may carry schema changes)."
        # Never fatal. The marker proves a prior apply *started* finishing, not
        # that it completed: api.sql is not applied in a single transaction, and
        # planet_osm-dependent objects are created after the marker, so an apply
        # killed partway (OOM or disk pressure during an index build, say)
        # leaves the marker set on an incomplete schema. Aborting here would
        # restart-loop the container on every subsequent start — #759 by another
        # route. run_import re-applies the schema, so falling through is safe.
        run_api_apply || echo "[importer] WARNING: startup schema apply failed — continuing to import." >&2
    elif [ "$IMPORT_STATE" = "f" ]; then
        echo "[importer] No completed import on record — deferring API schema apply to first import."
    else
        echo "[importer] WARNING: import state unknown after 3 attempts — skipping startup API schema apply and continuing to import." >&2
    fi

    # Startup grace check: if a recent import is on record in the DB, sleep
    # until the next scheduled time rather than importing immediately. This
    # prevents an unplanned full re-import every time the container is
    # restarted (e.g. after a Watchtower image update).
    # Falls through immediately when:
    #   - api.import_status doesn't exist yet (fresh DB — first-ever import)
    #   - the DB is unreachable (psql fails — run_import will wait for it)
    #   - last_import_at is overdue (import is past due)
    LAST_TS=$(psql -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" \
        -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -A \
        -c "SELECT EXTRACT(EPOCH FROM last_import_at)::bigint \
            FROM api.import_status WHERE id = 1" \
        2>/dev/null || true)

    if [ -n "$LAST_TS" ]; then
        GRACE_DAYS=$(_random_days)
        JITTER_SECS=$(_jitter_secs "$REIMPORT_JITTER_HOURS")
        NOW=$(date +%s)
        NEXT_RUN=$((LAST_TS + GRACE_DAYS * 86400 + JITTER_SECS))
        # The latest an overdue import may still be held back: MAX_DAYS plus
        # one jitter window. Measured from last_import_at, not from this start,
        # so repeated restarts (Watchtower, several sweeps a day) cannot keep
        # pushing an overdue import out with a fresh random wait each time.
        DEADLINE=$((LAST_TS + REIMPORT_INTERVAL_MAX_DAYS * 86400 + REIMPORT_JITTER_HOURS * 3600))
        if [ "$NOW" -lt "$NEXT_RUN" ]; then
            SLEEP_SECS=$((NEXT_RUN - NOW))
            echo "[importer] Last import $(_at "$LAST_TS"); next run in ${GRACE_DAYS}d + ${JITTER_SECS}s jitter, at $(_at "$NEXT_RUN")."
            _settled "$SLEEP_SECS"
            sleep "$SLEEP_SECS"
        elif [ "$NOW" -lt "$DEADLINE" ]; then
            # Overdue. An upgrade sweep or a host reboot restarts every stack
            # within minutes, and importing at once would stamp all overdue
            # stacks with the same last_import_at — the shared slot #882
            # measured (four imports inside 45 min, every day). Spread them,
            # but never past the deadline.
            WAIT=$(( JITTER_SECS < DEADLINE - NOW ? JITTER_SECS : DEADLINE - NOW ))
            echo "[importer] Import overdue — waiting ${WAIT}s so restarted stacks do not import together; next run at $(_at $((NOW + WAIT)))."
            _settled "$WAIT"
            sleep "$WAIT"
        else
            echo "[importer] Import overdue past MAX_DAYS + jitter — importing now."
        fi
    else
        # Fresh DB (no prior import_status record). On multi-backend deployments
        # all containers start simultaneously, causing a thundering herd of
        # concurrent osm2pgsql processes that exhausts host memory.
        # REIMPORT_STARTUP_JITTER_MAX_HOURS spreads first imports over time.
        JITTER_SECS=$(_jitter_secs "$REIMPORT_STARTUP_JITTER_MAX_HOURS")
        if [ "$JITTER_SECS" -gt 0 ]; then
            echo "[importer] Fresh install — startup jitter: sleeping ${JITTER_SECS}s (max ${REIMPORT_STARTUP_JITTER_MAX_HOURS}h), first import at $(_at $(($(date +%s) + JITTER_SECS)))."
            _settled "$JITTER_SECS"
            sleep "$JITTER_SECS"
        fi
    fi

    # First run (and all subsequent runs in the loop)
    while true; do
        if run_import; then
            echo "[importer] Import completed successfully."
        else
            echo "[importer] Import failed. Retrying in 1 hour." >&2
            _settled 3600
            sleep 3600
            continue
        fi
        DAYS=$(_random_days)
        # The jitter is what moves two stacks that share a slot apart again:
        # each cycle adds an independent offset, so slots drift instead of
        # staying wherever the last restart stamped them — also when
        # MIN == MAX, where only each stack's own import duration moves it.
        JITTER_SECS=$(_jitter_secs "$REIMPORT_JITTER_HOURS")
        echo "[importer] Sleeping ${DAYS} days + ${JITTER_SECS}s; next run at $(_at $(($(date +%s) + DAYS * 86400 + JITTER_SECS)))."
        _settled $((DAYS * 86400 + JITTER_SECS))
        sleep $((DAYS * 86400 + JITTER_SECS))
    done
else
    # ── One-shot mode (default, backward-compatible) ─────────────────────── #
    # A one-shot next to a running daemon is allowed (cron setups, and the
    # documented stop-then-one-shot procedure has no daemon left), but it is
    # worth a warning: the daemon still imports on its own schedule (#1096).
    _wait_for_db
    if _OWNER=$(_daemon_lock_owner) && [ -n "$_OWNER" ]; then
        echo "[importer] WARNING: an importer daemon is running (container ${_OWNER#"$_DAEMON_APP_PREFIX" }). It will still import on its own schedule; stop it first next time (docs/ops/refresh-data.md)." >&2
        # Leave the importing flag alone: it may belong to the daemon's run.
    else
        # Clear any stuck importing flag from a previously crashed container.
        _clear_importing
    fi
    run_import
fi
