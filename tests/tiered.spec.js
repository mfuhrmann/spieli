// Tiered playground delivery — orchestrator picks the right RPC per zoom,
// and a tier RPC that 404s no longer falls back to the removed
// get_playgrounds (#1068).
//
// `injectApiConfig` defaults to `clusterMaxZoom: 0` (polygon-only) so the
// other suites stay isolated from cluster-tier orchestration. These tests
// override that to exercise the cluster path.

import { test, expect } from '@playwright/test';
import { injectApiConfig, stubApiRoutes } from './helpers.js';

test.describe('Tiered delivery', () => {
  test('cluster tier RPC fires when zoom ≤ clusterMaxZoom', async ({ page }) => {
    await injectApiConfig(page, { clusterMaxZoom: 13, mapZoom: 12 });
    await stubApiRoutes(page);

    const clusterReq = page.waitForRequest(/\/rpc\/get_playground_clusters/);
    await page.goto('/');
    const req = await clusterReq;
    const url = new URL(req.url());
    // OL's view.getZoom() can resolve to a fractional value depending on
    // when fit-to-extent has settled; the orchestrator floors it. Just
    // assert that the cluster RPC fires with the bbox + z params, not a
    // specific z value (§4 design tracks the cell-size table separately).
    const z = url.searchParams.get('z');
    expect(z).not.toBeNull();
    expect(Number.isFinite(Number(z))).toBe(true);
    expect(url.searchParams.get('min_lon')).not.toBeNull();
    expect(url.searchParams.get('max_lat')).not.toBeNull();
  });

  test('polygon tier RPC fires when zoom > clusterMaxZoom', async ({ page }) => {
    // On load StandaloneApp fits the view to the region bbox, which lands at
    // zoom ~10 regardless of mapZoom. Since `constrainResolution: true` snaps
    // that fit to integer zoom 10, clusterMaxZoom must be < 10 for the view to
    // resolve to the polygon tier (zoom > clusterMaxZoom).
    await injectApiConfig(page, { clusterMaxZoom: 9, mapZoom: 14 });
    await stubApiRoutes(page);

    const bboxReq = page.waitForRequest(/\/rpc\/get_playgrounds_bbox/);
    await page.goto('/');
    await bboxReq;
    await expect(page.locator('canvas')).toBeVisible();
  });

  test('a 404 from the tier RPC does not fall back to get_playgrounds', async ({ page }) => {
    await injectApiConfig(page, { clusterMaxZoom: 13, mapZoom: 12 });
    // Default 200 stubs first; the cluster-tier 404 override is registered
    // last, so Playwright (most recent handler first) routes it to the 404.
    await stubApiRoutes(page);
    await page.route('**/rpc/get_playground_clusters**', route =>
      route.fulfill({ status: 404, contentType: 'application/json', body: '{}' })
    );

    const legacyRequests = [];
    page.on('request', req => {
      if (/\/rpc\/get_playgrounds(\?|$)/.test(req.url())) legacyRequests.push(req.url());
    });

    const clusterResp = page.waitForResponse(/\/rpc\/get_playground_clusters/);
    await page.goto('/');
    await clusterResp;
    // The removed fallback fired one round-trip after the 404; give a slow
    // runner well over that before asserting it stayed away.
    await page.waitForTimeout(1500);
    expect(legacyRequests).toEqual([]);
  });
});
