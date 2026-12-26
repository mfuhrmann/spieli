# Tasks

## 1. Configuration

- [x] 1.1 Add `osmOauthClientId` to `app/src/lib/config.js` (empty default) and the dev test client ID to `app/public/config.js` next to the dev `osmNotesUrl`. Verify: `make dev` reads both (logged in the browser console).
- [x] 1.2 Entrypoint: validate `OSM_OAUTH_CLIENT_ID` (`[A-Za-z0-9_-]{20,128}`, refused at startup otherwise), write it to both `config.js` variants, derive the auth origin from `SAFE_OSM_NOTES_URL` (`api.openstreetmap.org` → `www.openstreetmap.org`, otherwise the same origin), add it to `connect-src`, and add the login to the privacy table row of OSM notes. Verify: container starts with a valid ID, refuses `bad id!`, and `curl -I /` shows the auth origin in both CSP headers.
- [x] 1.3 Document `OSM_OAUTH_CLIENT_ID` in `docs/ops/configuration.md`, extend the `OSM_NOTES_URL` row (hint needs both), and write the how-to for registering the OAuth application (public, `write_notes`, one redirect URI `https://<origin>/osm-login.html` per UI origin, project-owned account). Add it to `mkdocs.yml`. Verify: `make docs-build` passes.

## 2. Login library

- [x] 2.1 New `app/src/lib/osmLogin.js`: auth origin from the notes base (reusing the `noteWebUrl` rule), PKCE pair and `state`, authorize URL (scope `write_notes`, redirect `<origin>/osm-login.html`), pending entry in `localStorage` with a 15-minute expiry, code exchange, token in `sessionStorage`, revoke, and `forget`. Every storage access in try/catch. Verify: `osmLogin.test.js` covers the S256 challenge against an RFC 7636 test vector, state mismatch, expiry, the exchange request body (no secret) and revoke, with `fetchImpl` stubbed.
- [x] 2.2 `createNote` takes a token and sends `Authorization: Bearer`. It throws with `status` as today. Verify: `osmNotes.test.js` asserts the header and that no request goes out without a token.
- [x] 2.3 Note source line: drop "Reported without an OSM account" in de/en, keep `#spieli` (for example "Sent via spieli. #spieli"). Verify: the `buildNoteText` tests assert `#spieli` present and the old line absent, for both note kinds.

## 3. Landing page

- [x] 3.1 Second Vite entry `app/osm-login.html` + `app/src/osmLogin/main.js` (no Svelte, no `config.js`). Read `code`/`state`/`error`, try `postMessage` to the opener, write the result key, try `window.close()`, wait about 2 s for the acknowledgement, then show the matching message (go back to the spieli tab / account ready, press Send again / login declined). Add it to `build.rollupOptions.input`. Verify: `make build` emits `dist/osm-login.html` with a hashed script and no inline script.
- [x] 3.2 Landing page strings in `locales/en.json` + `locales/de.json` (one commit), loaded through `setupI18n`. Verify: `i18n.test.js` passes, and the page shows German with a German browser language.
- [x] 3.3 nginx: no change. `/osm-login.html` is served by `location /` like `index.html`, so it keeps the CSP and security headers. A location of its own with `add_header` would drop every server-level header, the CSP included. Verify: `curl -I` against the container shows `Content-Security-Policy` on `/osm-login.html` and the page itself, not the SPA fallback.

## 4. Hint flow

- [x] 4.1 `ReportMissingFlow.svelte`: prepare the PKCE pair when the form step opens. On Send without a token, open the popup synchronously and show the waiting state (cancel, plus a link that opens the same URL in a new tab when the popup is blocked). On the `storage` result, exchange, then send. On 401/403 while a token is held, forget it and log in again, keeping the form. On `access_denied`, back to the editable form. While logged in, show "logged in to OpenStreetMap" with logout (revoke). Verify: E2E as in 4.5.
- [x] 4.2 Gate the entry points on `osmNotesUrl && osmOauthClientId`: whether "missing playground?" ends in the form or in the MapComplete card, and `onHint` in `PlaygroundPanel.svelte`. Verify: E2E with the client ID empty shows only MapComplete and no "send a hint" link.
- [x] 4.3 Remove the session limit, the remember checkbox, the own-note pins, their popup and status check (`osmNotes.js`, `ReportMissingFlow.svelte`, the `spieliOwnNotes` skip in `Map.svelte`), and delete `spieli.ownNotes` once on load. Remove the obsolete strings from `en.json`/`de.json`. Update the copy: privacy notice (public under the OSM name, cannot be withdrawn), choose-step badges and intro texts no longer saying "no account needed". Verify: `make test-unit` passes and `grep -rn "ownNotes\|SESSION_LIMIT" app/src` finds only the one-time cleanup.
- [x] 4.4 Remove the choose step (`'choose'` in `stores/reportMissing.js` and in ReportMissingFlow). Placing, and the dupe step's "report another one", go straight to the form, and the form's Back goes to placing. Add the secondary MapComplete line to the form and the outside-coverage sentence (strings in `en.json`/`de.json`, old choose strings removed). Without hints enabled, show the single MapComplete card. Verify: E2E covers no duplicate → form with MapComplete link, duplicate → "another one" → form, outside coverage → form with the sentence, client ID empty → MapComplete card.
- [x] 4.5 E2E: rewrite `tests/report-missing-playground.spec.js` and `tests/playground-hint.spec.js` for the login flow and the form-first path (no choose step). Route `oauth2/authorize` to the landing page with a code, stub `oauth2/token`, and assert `Authorization` on `notes.json`. Cover login and send, second hint without a popup, popup closed without login (nothing sent), revoked token (login again, form kept), logout calls revoke, and leftover `spieli.ownNotes` gets deleted. Drop the own-pin test in `tests/report-missing-review.spec.js`. Verify: `make test` passes.
- [x] 4.6 Docs: `docs/user-guide.md` (contributing: an OSM account is needed, how the login works, logging out, MapComplete as the direct way for mappers), `docs/contributing/frontend-guide.md` (login flow, landing page, storage keys), `CLAUDE.md` (`reportMissing` row without `'choose'`, ReportMissingFlow row, the own-pin layer removed from *Layers in Map.svelte*, `osmLogin.js`). Verify: `make docs-build` passes.

## 5. Integration

- [x] 5.1 Manual run against the dev server with `make dev` on `http://127.0.0.1:5173`: existing account, a fresh registration with the confirmation link opened in the same browser, and the confirmation link opened in another browser. Verify: the notes appear on the dev server under the account, and each landing-page message matches the situation.
- [x] 5.2 `make docker-build` with `OSM_NOTES_URL=https://master.apis.dev.openstreetmap.org` and the dev client ID (redirect URI for the local container origin added to the test application). Send a hint on port 8080. Verify: the note is created and the CSP report-only console shows no violation. — *Skipped on 2026-12-25 by decision: the container build, the client-ID refusal, both CSP headers and the privacy row were checked with `curl` against the built image instead; the browser run against the dev server (5.1) covered the flow.*

## Workflow follow-up

- Archive `playground-hint` before this change, so that its anonymous-sending and session-limit requirements reach `openspec/specs/` and can be reconciled with `hint-osm-login` at archive time.
- Before release: register the production OAuth application (project account, redirect URIs for spieli.app and every data-node origin), set `OSM_OAUTH_CLIENT_ID` on all stacks, and label the PR `requires-env-update`.
- After deploy: send one hint per stack and check that it reaches the Matrix room via the `#spieli` feed.
- Add the `#spieli` feed subscription to `SETUP.local.md` in osm-fulda-feeds (separate repo).
