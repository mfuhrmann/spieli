// Tests for metaPatch (#1095): how a get_meta response updates a backend's
// registry entry, in particular while the backend is importing.

import assert from 'node:assert/strict';
import { metaPatch } from './metaPatch.js';

const healthyMeta = {
  relation_id: 62650,
  name: 'Hessen',
  playground_count: 8864,
  complete: 581, partial: 2481, missing: 5802,
  bbox: [7.77, 49.39, 10.23, 51.65],
  region_geom: { type: 'Polygon', coordinates: [] },
  last_import_at: '2026-11-25T12:17:22Z',
  importing: false,
  version: '0.15.0',
};

// What get_meta answers while osm2pgsql has the OSM-derived tables dropped.
const importingMeta = {
  ...healthyMeta,
  name: null, playground_count: null, complete: null, partial: null, missing: null,
  bbox: null, region_geom: null,
  importing: true,
  last_import_at: '2026-11-25T12:17:22Z',
};

const loaded = { url: 'h', name: 'Hessen', ...metaPatch(healthyMeta, { url: 'h', name: 'Hessen' }) };

// 1. Healthy meta maps every field.
{
  assert.equal(loaded.region, 'Hessen');
  assert.deepEqual(loaded.bbox, healthyMeta.bbox);
  assert.equal(loaded.playgroundCount, 8864);
  assert.deepEqual(loaded.completeness, { complete: 581, partial: 2481, missing: 5802 });
  assert.deepEqual(loaded.regionGeom, healthyMeta.region_geom);
  assert.equal(loaded.version, '0.15.0');
  assert.equal(loaded.relationId, 62650);
}

// 2. An import after load keeps the known region data, so the ring stays put.
{
  const p = metaPatch(importingMeta, loaded);
  assert.equal(p.region, 'Hessen');
  assert.deepEqual(p.bbox, healthyMeta.bbox);
  assert.equal(p.playgroundCount, 8864);
  assert.deepEqual(p.completeness, loaded.completeness);
  assert.deepEqual(p.regionGeom, healthyMeta.region_geom);
  // Non-region fields still come from the fresh response.
  assert.equal(p.version, '0.15.0');
  assert.equal(p.relationId, 62650);
}

// 3. First load during an import: nothing known, so the data stays unknown —
//    and the count is null, not 0 (0 would read as an empty region).
{
  const p = metaPatch(importingMeta, { url: 'h', name: 'Hessen', playgroundCount: null, bbox: null, completeness: null });
  assert.equal(p.bbox, null);
  assert.equal(p.region, null);
  assert.equal(p.completeness, null);
  assert.equal(p.playgroundCount, null);
}

// 4. The end of an import replaces the kept values with the new ones.
{
  const during = { ...loaded, ...metaPatch(importingMeta, loaded) };
  const after = metaPatch({ ...healthyMeta, playground_count: 8865, complete: 582, bbox: [7.7, 49.3, 10.2, 51.6] }, during);
  assert.equal(after.playgroundCount, 8865);
  assert.equal(after.completeness.complete, 582);
  assert.deepEqual(after.bbox, [7.7, 49.3, 10.2, 51.6]);
}

// 5. Outside an import, null fields are taken as is — a backend that really
//    lost its data must show it.
{
  const p = metaPatch({ ...importingMeta, importing: false }, loaded);
  assert.equal(p.bbox, null);
  assert.equal(p.playgroundCount, null);
  assert.equal(p.completeness, null);
  assert.equal(p.region, null);
}

// 6. Pre-P1 meta (no completeness fields) still yields completeness: null.
{
  const { complete, partial, missing, ...preP1 } = healthyMeta;
  const p = metaPatch(preP1, { url: 'h' });
  assert.equal(p.completeness, null);
  assert.equal(p.playgroundCount, 8864);
}

// 7. A malformed bbox is rejected; a registry lastImportAt override wins.
{
  const p = metaPatch({ ...healthyMeta, bbox: [1, 2, null, 4] }, { url: 'h', _lastImportAtOverride: '2020-01-01T00:00:00Z' });
  assert.equal(p.bbox, null);
  assert.equal(p.lastImportAt, '2020-01-01T00:00:00Z');
}

console.log('metaPatch.test.js OK');
