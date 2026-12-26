# Proposal

## Why

Every hint spieli sends, "missing playground?" (#1000) as well as "what is at this playground?" (#1073), is an anonymous OSM note. The OSM community is phasing anonymous notes out: they have been rate-limited more tightly since December 2025, and a poll on switching them off is running. Once they are off, spieli can no longer send any hint (#1151). Usage is low (two `#spieli` notes by 2026-12-22), so the fix has to be small rather than elaborate.

## What Changes

- **BREAKING (behaviour):** hints are sent only with an OpenStreetMap account. Nothing is sent anonymously any more, even while OSM still allows it.
- On Send, a visitor who is not logged in signs in to OpenStreetMap in a popup (OAuth 2.0 with PKCE, scope `write_notes` only). The form stays open with its input, and the hint is sent as soon as the login comes back. A visitor without an account can register in that popup. OSM keeps the login request through registration and its confirmation email.
- The login lasts for the current tab only. While it lasts, the form shows that the visitor is logged in and offers a way to log out, which revokes the token.
- The note appears under the visitor's OSM user name. The note text no longer says "reported without an OSM account" but still carries `#spieli`, which the existing Matrix feed of spieli hints relies on.
- The form's privacy notice says that the hint is public under the visitor's OSM name and cannot be withdrawn. The "no account needed" badges go.
- **The hint is the main way, MapComplete a side door.** Now that both need an account, choosing between them would only ask "tap or map yourself?", a question a normal visitor should not have to answer. "Missing a playground?" drops its choose step: after placing (and the duplicate check), it goes straight to the form. The form carries a small line for experienced mappers, "Know OSM? Add it directly in MapComplete". Outside the map's data the form is offered as well, with a sentence saying spieli cannot check whether OSM already has the playground. Until now only MapComplete was offered there. The panel of a known playground already works this way (hint in zone A, MapComplete in zone C or in the mapper tools) and stays unchanged.
- **Removed:** the limit of three hints per session, and the opt-in "remember this hint on this device" pins together with their status check. OSM now attributes and limits the notes, lists them in the visitor's profile and emails them about replies. Existing stored pins are deleted from the browser.
- **New env var `OSM_OAUTH_CLIENT_ID`:** the client ID of an OAuth application registered on the notes server. Without it, the hint form is not offered and MapComplete is the only way, as with `OSM_NOTES_URL=false` today. The login and token origin is added to the generated CSP and privacy page.
- A small login landing page served by the app receives OSM's redirect. It also works when it opens in a fresh tab from the confirmation email, not in the popup.

## Capabilities

### New Capabilities

- `hint-osm-login`: sending a hint about a playground with the visitor's own OpenStreetMap account, from login through sending to logging out, including registration on the way.

### Modified Capabilities

*(none in `openspec/specs/`. The anonymous sending, the per-session limit and the "remember on this device" option are specified by the not yet archived change `playground-hint` and by #1000, which never had a spec. This change supersedes those parts. They are reconciled when `playground-hint` is archived first, see tasks.md.)*

## Impact

- `app/src/lib/osmNotes.js`: notes are created with a bearer token. The session limit, own-note storage and status check are removed. The note's source line changes.
- New `app/src/lib/osmLogin.js` (PKCE, authorize URL, code exchange, revoke, token kept per tab), a new landing page (Vite entry `osm-login.html`), and `app/src/lib/config.js` (`osmOauthClientId`).
- `app/src/components/ReportMissingFlow.svelte`: login step on Send, logged-in state with logout, no limit, no own-note pins. The choose step goes, the form gains the MapComplete line and the outside-coverage sentence. `app/src/stores/reportMissing.js`: the `'choose'` step goes. `app/src/components/Map.svelte`: the own-pin skip in the click handler goes.
- `oci/app/docker-entrypoint.sh`: validates `OSM_OAUTH_CLIENT_ID` and writes it to `config.js`, adds the login origin to `connect-src`, and adds the login to the privacy table. nginx is unchanged.
- `locales/en.json`, `locales/de.json`: login, logged-in, logout, waiting and landing-page strings, plus the updated privacy notice and badges. Removed strings for the limit and the remember option.
- Docs: `docs/ops/configuration.md` (`OSM_OAUTH_CLIENT_ID`), a how-to for registering the OAuth application with one redirect URI per origin, `docs/user-guide.md`, `docs/contributing/frontend-guide.md`, `CLAUDE.md` (`reportMissing` store, ReportMissingFlow, the own-pin layer).
- Operations: one OAuth application on openstreetmap.org, owned by a project account, listing every spieli origin that serves the UI as a redirect URI (spieli.app and each data node). PR label `requires-env-update`.
