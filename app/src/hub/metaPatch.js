// Turns a backend's get_meta response into a registry patch (#1095).
//
// While a backend imports, osm2pgsql has dropped the tables get_meta reads its
// region data from, and get_meta answers with `importing: true` and those
// fields `null`. Taking that at face value would move the macro ring (no
// bbox), empty it (no counts) or mark it "no data". So while `importing` is
// true, a `null` region field keeps the value already known for the backend.
// Outside an import a `null` is taken as is: a backend that really lost its
// data should show it, not hide behind stale values.

const isBbox = (b) => Array.isArray(b) && b.length === 4 && b.every(Number.isFinite);

/**
 * @param {object} meta       get_meta response (truthy)
 * @param {object} previous   current registry entry for the backend
 * @returns {object}          patch for the registry entry
 */
export function metaPatch(meta, previous = {}) {
  const importing = meta.importing === true;
  const keep = (fresh, key) => (fresh == null && importing ? (previous[key] ?? null) : fresh);

  // Pre-P1 backends omit the three completeness fields. Use a null sentinel
  // for `completeness` in that case so the macro view can render a "no
  // completeness data" treatment instead of an all-zero ring (which would look
  // like a healthy empty region). `Number.isFinite` (rather than `k in meta`)
  // also collapses `null` and `NaN` into the unknown branch, which would
  // otherwise poison the macro renderer's `quantiseSegments`.
  const hasCompleteness = ['complete', 'partial', 'missing'].every(k => Number.isFinite(meta[k]));
  const completeness = hasCompleteness
    ? { complete: meta.complete, partial: meta.partial, missing: meta.missing }
    : null;

  const patch = {
    version:         meta.version ?? null,
    region:          keep(meta.name ?? null, 'region'),
    bbox:            keep(isBbox(meta.bbox) ? meta.bbox : null, 'bbox'),
    // `null` stays null (unknown), never 0: a count of 0 reads as an empty
    // region. Readers that need a number use `?? 0` themselves.
    playgroundCount: keep(Number.isFinite(meta.playground_count) ? meta.playground_count : null, 'playgroundCount'),
    completeness:    keep(completeness, 'completeness'),
    regionGeom:      keep(meta.region_geom ?? null, 'regionGeom'),
    // ISO timestamp of the backend's last successful import. Null on pre-#301
    // backends that don't yet ship api.import_status. Used by the polygon-tier
    // dedup to pick the fresher copy when two backends return the same osm_id.
    lastImportAt:    previous._lastImportAtOverride ?? meta.last_import_at ?? null,
    relationId:      meta.relation_id ?? null,
  };
  if (!previous.name && patch.region) patch.name = patch.region;
  return patch;
}
