import { test, expect } from '@playwright/test';
import { injectApiConfig, stubApiRoutes, stubOsmNotes, stubOsmLogin, TEST_OAUTH_CLIENT } from './helpers.js';

/**
 * #1000 — a visitor who knows a playground the map does not show can leave a
 * hint, which becomes an OpenStreetMap note. Since #1151 the note is sent with
 * the visitor's own OSM account: on Send, the login runs in a popup and the
 * form waits for it. The OSM API and login are stubbed: nothing here reaches
 * openstreetmap.org.
 */

const NOTES = 'https://notes.example.org';
const EMPTY = { type: 'FeatureCollection', features: [] };

async function setup(page, { overrides = {}, login = {}, notes = {} } = {}) {
  await injectApiConfig(page, { osmNotesUrl: NOTES, osmOauthClientId: TEST_OAUTH_CLIENT, ...overrides });
  await stubApiRoutes(page, EMPTY);
  const posts = await stubOsmNotes(page, NOTES, notes);
  const calls = await stubOsmLogin(page, NOTES, login);
  await page.goto('/');
  await expect(page.locator('.ol-viewport')).toBeVisible();
  return { posts, calls };
}

async function placeSpot(page) {
  await page.getByRole('button', { name: 'Missing a playground?' }).click();
  const card = page.getByRole('region', { name: 'Where is the playground?' });
  await expect(card).toBeVisible();
  // Zoomed out too far to place precisely, the card asks to zoom in first
  // (not again for a second hint: the map stays where the first one was).
  const zoom = card.getByRole('button', { name: 'Zoom in closer' });
  if (await zoom.count()) await zoom.click();
  await card.getByRole('button', { name: 'Next' }).click();
}

const form = page => page.getByRole('dialog', { name: "What's there?" });

test('placing leads straight to the form; logging in on Send sends the note with the account', async ({ page }) => {
  const { posts, calls } = await setup(page);
  // Opening the map contacts the notes server for nothing.
  expect(posts).toHaveLength(0);
  expect(calls.authorize).toHaveLength(0);

  await placeSpot(page);
  // No choose step (#1151): the hint is the main way, MapComplete a line in the form.
  const dialog = form(page);
  await expect(dialog).toBeVisible();
  await expect(dialog.getByTestId('form-mapcomplete'))
    .toHaveAttribute('href', /^https:\/\/mapcomplete\.org\/playgrounds\.html\?z=19&lat=/);
  await expect(dialog.getByTestId('login-line')).toContainText('you log in to OpenStreetMap');
  await expect(dialog).toContainText('under your OpenStreetMap user name');
  await expect(dialog.getByRole('link', { name: 'OpenStreetMap Foundation' }))
    .toHaveAttribute('href', 'https://osmfoundation.org/wiki/Privacy_Policy');
  // Nothing is kept on the device any more.
  await expect(dialog.getByRole('checkbox')).toHaveCount(0);

  await dialog.getByRole('button', { name: 'Slide' }).click();
  await dialog.getByRole('button', { name: 'Fenced' }).click();
  await dialog.getByLabel('Anything else? (optional)').fill('behind the school');

  const popup = page.waitForEvent('popup');
  await dialog.getByRole('button', { name: 'Log in and send' }).click();
  await popup;

  const done = page.getByRole('dialog', { name: 'Thank you!' });
  await expect(done).toBeVisible();
  await expect(done.getByRole('link', { name: 'View your hint on OpenStreetMap' }))
    .toHaveAttribute('href', `${NOTES}/note/4711`);

  // The login asked for notes only, with PKCE, back to our landing page.
  expect(calls.authorize).toHaveLength(1);
  const auth = calls.authorize[0].searchParams;
  expect(auth.get('client_id')).toBe(TEST_OAUTH_CLIENT);
  expect(auth.get('scope')).toBe('write_notes');
  expect(auth.get('code_challenge_method')).toBe('S256');
  expect(auth.get('redirect_uri')).toMatch(/\/osm-login\.html$/);
  // The code was exchanged with the verifier, without a secret.
  expect(calls.token).toHaveLength(1);
  expect(calls.token[0].get('code')).toBe('c0de');
  expect(calls.token[0].get('code_verifier')).toMatch(/^[A-Za-z0-9_-]{43}$/);
  expect(calls.token[0].has('client_secret')).toBe(false);

  expect(posts).toHaveLength(1);
  expect(posts[0].auth).toBe('Bearer tok');
  const text = posts[0].body.get('text');
  // The note is written in the region's language (default de), not the UI's.
  expect(text).toContain('Ausstattung (je ein eigener Punkt):\nplayground=slide\n');
  expect(text).toContain('\nbarrier=fence\n');
  expect(text).toContain('behind the school');
  expect(text).toMatch(/#spieli$/);
  expect(text).not.toContain('OSM-Konto');

  // The login handover left nothing behind; the token lives in this tab only.
  const stored = await page.evaluate(() => ({
    pending: localStorage.getItem('spieli.osmLogin.pending'),
    result: localStorage.getItem('spieli.osmLogin.result'),
    token: JSON.parse(sessionStorage.getItem('spieli.osmLogin.token')),
  }));
  expect(stored).toEqual({ pending: null, result: null, token: { token: 'tok', user: 'devosm2' } });
  await done.getByRole('button', { name: 'Back to the map' }).click();
  await expect(done).toBeHidden();

  // A second hint in the same tab: no new login, and the form names the account.
  await placeSpot(page);
  await expect(form(page).getByTestId('login-line')).toContainText('Logged in to OpenStreetMap as devosm2.');
  await form(page).getByRole('button', { name: 'Send hint' }).click();
  await expect(page.getByRole('dialog', { name: 'Thank you!' })).toBeVisible();
  expect(calls.authorize).toHaveLength(1);
  expect(posts).toHaveLength(2);
});

test('closing the wait without logging in sends nothing and keeps the form', async ({ page }) => {
  const { posts, calls } = await setup(page, { login: { stay: true } });
  await placeSpot(page);
  await form(page).getByLabel('Anything else? (optional)').fill('next to the church');
  const popupEvent = page.waitForEvent('popup');
  await form(page).getByRole('button', { name: 'Log in and send' }).click();
  const popup = await popupEvent;
  await expect(form(page).getByTestId('login-waiting')).toContainText('Waiting for your login');
  // The fallback for a blocked popup opens the same login.
  await expect(form(page).getByRole('link', { name: /Open the login/ }))
    .toHaveAttribute('href', new RegExp(`^${NOTES}/oauth2/authorize\\?`));
  await form(page).getByRole('button', { name: 'Cancel login' }).click();
  await expect.poll(() => popup.isClosed()).toBe(true);
  await expect(form(page).getByRole('button', { name: 'Log in and send' })).toBeEnabled();
  await expect(form(page).getByLabel('Anything else? (optional)')).toHaveValue('next to the church');
  expect(posts).toHaveLength(0);
  expect(calls.token).toHaveLength(0);
  expect(await page.evaluate(() => localStorage.getItem('spieli.osmLogin.pending'))).toBeNull();
});

test('declining access at OSM sends nothing and says so', async ({ page }) => {
  const { posts, calls } = await setup(page, { login: { deny: true } });
  await placeSpot(page);
  await form(page).getByRole('button', { name: 'Log in and send' }).click();
  await expect(form(page)).toContainText('nothing was sent');
  await expect(form(page).getByRole('button', { name: 'Log in and send' })).toBeEnabled();
  expect(posts).toHaveLength(0);
  expect(calls.token).toHaveLength(0);
});

test('a token OSM no longer accepts is forgotten, and the next Send logs in again', async ({ page }) => {
  await page.addInitScript(() => {
    if (!sessionStorage.getItem('seeded')) {
      sessionStorage.setItem('seeded', '1');
      sessionStorage.setItem('spieli.osmLogin.token', JSON.stringify({ token: 'revoked', user: 'devosm2' }));
    }
  });
  const { posts, calls } = await setup(page, { notes: { answer: n => (n === 0 ? 401 : 200) } });
  await placeSpot(page);
  await form(page).getByLabel('Anything else? (optional)').fill('keep me');
  await form(page).getByRole('button', { name: 'Send hint' }).click();
  await expect(form(page)).toContainText('Your OpenStreetMap login has expired');
  await expect(form(page).getByLabel('Anything else? (optional)')).toHaveValue('keep me');
  expect(await page.evaluate(() => sessionStorage.getItem('spieli.osmLogin.token'))).toBeNull();
  await form(page).getByRole('button', { name: 'Log in and send' }).click();
  await expect(page.getByRole('dialog', { name: 'Thank you!' })).toBeVisible();
  expect(calls.authorize).toHaveLength(1);
  expect(posts.map(p => p.auth)).toEqual(['Bearer revoked', 'Bearer tok']);
});

test('logging out revokes the token, and the next Send asks for a login', async ({ page }) => {
  await page.addInitScript(() => {
    if (!sessionStorage.getItem('seeded')) {
      sessionStorage.setItem('seeded', '1');
      sessionStorage.setItem('spieli.osmLogin.token', JSON.stringify({ token: 'tok', user: 'devosm2' }));
    }
  });
  const { calls } = await setup(page);
  await placeSpot(page);
  await form(page).getByTestId('logout').click();
  await expect.poll(() => calls.revoke.length).toBe(1);
  expect(calls.revoke[0].get('token')).toBe('tok');
  expect(calls.revoke[0].get('client_id')).toBe(TEST_OAUTH_CLIENT);
  await expect(form(page).getByTestId('login-line')).toContainText('you log in to OpenStreetMap');
  await expect(form(page).getByRole('button', { name: 'Log in and send' })).toBeVisible();
  expect(await page.evaluate(() => sessionStorage.getItem('spieli.osmLogin.token'))).toBeNull();
});

test('hints stored by earlier versions are deleted on load', async ({ page }) => {
  await page.addInitScript(() => {
    if (!sessionStorage.getItem('seeded')) {
      sessionStorage.setItem('seeded', '1');
      localStorage.setItem('spieli.ownNotes', JSON.stringify([{ id: 5, lat: 50, lon: 9, created: '2026-10-16', status: 'open', url: 'u' }]));
      sessionStorage.setItem('spieli.notesSent', '3');
    }
  });
  await setup(page);
  await expect.poll(() => page.evaluate(() => [
    localStorage.getItem('spieli.ownNotes'), sessionStorage.getItem('spieli.notesSent'),
  ])).toEqual([null, null]);
});

test('Escape cancels placing and the map button comes back', async ({ page }) => {
  await setup(page);
  await page.getByRole('button', { name: 'Missing a playground?' }).click();
  await expect(page.getByRole('region', { name: 'Where is the playground?' })).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('region', { name: 'Where is the playground?' })).toBeHidden();
  await expect(page.getByRole('button', { name: 'Missing a playground?' })).toBeVisible();
});

test('right-click leaves the browser menu alone and does not start a report (#1006)', async ({ page }) => {
  await setup(page);
  await page.evaluate(() => {
    window.__ctx = [];
    window.addEventListener('contextmenu', e => window.__ctx.push(e.defaultPrevented));
  });
  const box = await page.locator('.ol-viewport').boundingBox();
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2, { button: 'right' });
  await expect.poll(() => page.evaluate(() => window.__ctx)).toEqual([false]);
  await expect(page.getByRole('region', { name: 'Where is the playground?' })).toHaveCount(0);
});

for (const [why, overrides] of [
  ['without an OAuth client ID', { osmOauthClientId: '' }],
  ['with notes turned off', { osmNotesUrl: '' }],
]) {
  test(`${why}, placing ends in MapComplete only`, async ({ page }) => {
    const { posts, calls } = await setup(page, { overrides });
    await placeSpot(page);
    const card = page.getByRole('dialog', { name: 'Add it yourself' });
    await expect(card.getByRole('link', { name: /Open MapComplete/ }))
      .toHaveAttribute('href', /^https:\/\/mapcomplete\.org\/playgrounds\.html\?z=19&lat=/);
    await expect(form(page)).toHaveCount(0);
    expect(posts).toHaveLength(0);
    expect(calls.authorize).toHaveLength(0);
  });
}

test('a search with no hits offers to report a missing playground', async ({ page }) => {
  await page.route('**/nominatim.openstreetmap.org/**', route =>
    route.fulfill({ status: 200, contentType: 'application/json', body: '[]' })
  );
  await setup(page);
  const input = page.locator('.search-input');
  await input.click();
  await input.fill('Spielplatz am Mühlbach');
  const offer = page.getByRole('button', { name: 'Missing a playground? Report it' });
  await expect(offer).toBeVisible();

  // Editing the query withdraws the offer until the next search lands.
  await input.press('Backspace');
  await expect(offer).toBeHidden();
  await expect(offer).toBeVisible();

  await offer.click();
  await expect(page.getByRole('region', { name: 'Where is the playground?' })).toBeVisible();
});
