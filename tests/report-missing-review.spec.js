import { test, expect } from '@playwright/test';
import { injectApiConfig, stubApiRoutes, makePlayground, stubOsmNotes, TEST_OAUTH_CLIENT } from './helpers.js';

/**
 * #1000 review findings: the report flow under a slow network, the back
 * gesture, areas outside this map's data, a duplicate check that must not
 * depend on the polygon tier having loaded, and focus between steps. The OSM
 * API is stubbed throughout; where the login is not the point, the tab is
 * seeded as logged in (#1151).
 */

const NOTES = 'https://notes.example.org';
const EMPTY = { type: 'FeatureCollection', features: [] };

async function base(page, { meta = null, overrides = {}, loggedIn = false } = {}) {
  if (loggedIn) {
    await page.addInitScript(() => {
      sessionStorage.setItem('spieli.osmLogin.token', JSON.stringify({ token: 'tok', user: 'devosm2' }));
    });
  }
  await injectApiConfig(page, { osmNotesUrl: NOTES, osmOauthClientId: TEST_OAUTH_CLIENT, ...overrides });
  await stubApiRoutes(page, EMPTY);
  if (meta) {
    await page.route('**/rpc/get_meta**', route =>
      route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(meta) }));
  }
}

// A playground right in the middle of whatever bbox is asked for: the
// duplicate check's own query (centred on the crosshair) then always finds one.
async function playgroundAtEveryCentre(page, { delayPolygonTier = false } = {}) {
  await page.route('**/rpc/get_playgrounds_bbox**', async route => {
    const u = new URL(route.request().url());
    const lon = (Number(u.searchParams.get('min_lon')) + Number(u.searchParams.get('max_lon'))) / 2;
    const lat = (Number(u.searchParams.get('min_lat')) + Number(u.searchParams.get('max_lat'))) / 2;
    const span = Number(u.searchParams.get('max_lon')) - Number(u.searchParams.get('min_lon'));
    // The polygon tier asks for the whole view; the duplicate check for ~200 m.
    if (delayPolygonTier && span > 0.01) await new Promise(r => setTimeout(r, 4000));
    const pg = makePlayground({ osmId: 77, name: 'Schon da', lon: lon - 0.0002, lat: lat - 0.0002 });
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ type: 'FeatureCollection', features: [pg] }) });
  });
}

async function placeSpot(page) {
  await page.getByRole('button', { name: 'Missing a playground?' }).click();
  const card = page.getByRole('region', { name: 'Where is the playground?' });
  const zoom = card.getByRole('button', { name: 'Zoom in closer' });
  if (await zoom.count()) await zoom.click();
  await card.getByRole('button', { name: 'Next' }).click();
}

test('closing is blocked while a hint is being sent, and the answer still lands', async ({ page }) => {
  await base(page, { loggedIn: true });
  let release;
  const hold = new Promise(r => { release = r; });
  await stubOsmNotes(page, NOTES, { hold });
  await page.goto('/');
  await placeSpot(page);
  const form = page.getByRole('dialog', { name: "What's there?" });
  await form.getByRole('button', { name: 'Send hint' }).click();
  await expect(form.getByRole('button', { name: 'Cancel' })).toBeDisabled();
  await page.keyboard.press('Escape');
  await expect(form).toBeVisible();
  release();
  await expect(page.getByRole('dialog', { name: 'Thank you!' })).toBeVisible();
});

test('the back gesture closes the report instead of leaving the page', async ({ page }) => {
  await base(page);
  await page.goto('/');
  await placeSpot(page);
  await expect(page.getByRole('dialog', { name: "What's there?" })).toBeVisible();
  await page.goBack();
  await expect(page.getByRole('dialog', { name: "What's there?" })).toBeHidden();
  await expect(page.locator('.ol-viewport')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Missing a playground?' })).toBeVisible();
  // Closing in-app pops the entry too: the next back leaves the page.
  await placeSpot(page);
  await page.getByRole('dialog', { name: "What's there?" })
    .getByRole('button', { name: 'Cancel' }).click();
  await page.goBack();
  await expect(page).toHaveURL('about:blank');
});

test('outside this map\'s data the form still comes, saying the check is missing', async ({ page }) => {
  // The backend covers an area far away from the view.
  await base(page, { meta: { bbox: [100, 10, 101, 11] } });
  await page.goto('/');
  await placeSpot(page);
  const form = page.getByRole('dialog', { name: "What's there?" });
  await expect(form.getByTestId('report-outside')).toContainText('cannot check whether OpenStreetMap already has');
  await expect(form.getByTestId('form-mapcomplete')).toBeVisible();
});

test('outside this map\'s data without hints, MapComplete says what it shows', async ({ page }) => {
  await base(page, { meta: { bbox: [100, 10, 101, 11] }, overrides: { osmOauthClientId: '' } });
  await page.goto('/');
  await placeSpot(page);
  const card = page.getByRole('dialog', { name: 'Add it yourself' });
  await expect(card).toContainText('MapComplete shows what is there');
});

test('the duplicate check asks the backend instead of waiting for the map', async ({ page }) => {
  await base(page);
  await playgroundAtEveryCentre(page, { delayPolygonTier: true });
  await page.goto('/');
  await page.getByRole('button', { name: 'Missing a playground?' }).click();
  const card = page.getByRole('region', { name: 'Where is the playground?' });
  await card.getByRole('button', { name: 'Zoom in closer' }).click();
  // Straight away: the polygon tier is held back for 4 s.
  await card.getByRole('button', { name: 'Next' }).click();
  const dupe = page.getByRole('region', { name: 'Do you mean this playground?' });
  await expect(dupe).toBeVisible();
  // A different one after all: straight to the form, no choose step (#1151).
  await dupe.getByRole('button', { name: "No, it's a different one" }).click();
  await expect(page.getByRole('dialog', { name: "What's there?" })).toBeVisible();
});

test('focus follows the steps', async ({ page }) => {
  await base(page);
  await page.goto('/');
  await page.getByRole('button', { name: 'Missing a playground?' }).click();
  await expect(page.getByRole('heading', { name: 'Where is the playground?' })).toBeFocused();
  const card = page.getByRole('region', { name: 'Where is the playground?' });
  await card.getByRole('button', { name: 'Zoom in closer' }).click();
  await card.getByRole('button', { name: 'Next' }).click();
  await expect(page.getByRole('heading', { name: "What's there?" })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button', { name: 'Missing a playground?' })).toBeFocused();
});
