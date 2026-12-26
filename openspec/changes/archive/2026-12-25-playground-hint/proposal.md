# Proposal

## Why

For most playgrounds spieli knows almost nothing: in Fulda, 189 of 283 have no separately mapped equipment, and the reordered detail panel (#1077) can only invite visitors to "add details" via MapComplete, which needs an account and a new tool. Parents who were just there know exactly what is on the playground. A few taps should be enough to pass that on to the local mappers, without an account, the same way "missing playground?" (#1000) already does for playgrounds that are not mapped at all. Issue #1073.

## What Changes

- A visitor can send an anonymous hint about a **known** playground: tap the equipment that is there, mark it as fenced and/or shaded, add free text, send. The hint becomes a public OSM note at the playground, written in the region's language, with a link to the OSM object and suggested tags in the area schema (`playground:<device>=yes`), one per line, ready to paste into an editor.
- The form offers only what spieli does not know yet: equipment already mapped (separately or via area tags) is hidden, and so are fence and shade when recorded. A name field appears only when the playground has no name.
- Two entry points: the contribution invitation in an empty panel (zone A), and a small "Something missing? Send a hint" link right under "what kids can do" in every playground panel — where the visitor has just seen what is known. (First built at the bottom in zone C, where it got lost.)
- It opens as a dialog over the panel, reusing the "missing playground" flow from its form step onward (privacy notice, sending, session limit, thanks, optional "remember on this device" pins). Back closes the dialog and returns to the panel.
- The equipment list on the chips is shared with "missing playground?", which grows from 6 to the 14 most common devices. Each chip shows the icon of its activity where it has one, otherwise text only.

## Capabilities

### New Capabilities

- `playground-hint`: sending an anonymous, account-free hint about what is at a known playground, from the detail panel, as an OSM note that local mappers can act on.

### Modified Capabilities

*(none in `openspec/specs/`. The panel entry points touch `detail-panel-layout`, which is introduced by the not yet archived change `detail-panel-parents-first`; they are specified here and merged when both are archived.)*

## Impact

- `app/src/lib/osmNotes.js`: a second note text for known playgrounds; the shared equipment list grows to 14 devices.
- `app/src/stores/reportMissing.js`: a second entry that starts at the form with a known playground and keeps the selection open.
- `app/src/components/ReportMissingFlow.svelte`: the form handles a known playground (hidden known items, name only when missing, different title/intro).
- `app/src/components/panel/ContributeInvite.svelte`, `ZoneBackground.svelte`: entry points.
- `locales/en.json`, `locales/de.json`: titles, intro, link text.
- Docs: `docs/user-guide.md` (Contributing), `docs/contributing/frontend-guide.md`, `CLAUDE.md` (`reportMissing` store, ReportMissingFlow).
- No server, schema, env or compose change. Notes keep going to `OSM_NOTES_URL`; with it set to `false` no hint entry point is shown.
- Depends on `detail-panel-parents-first` (#1077) being merged first.
