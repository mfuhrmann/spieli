# Tasks

## 1. Notes library

- [x] 1.1 `osmNotes.js`: replace `REPORT_EQUIPMENT` with the 14 devices from design D2 (both flows)
- [x] 1.2 `buildNoteText({ target })`: known-playground intro with OSM object link, area-tag block `playground:<device>=yes`, `shade=yes|partial`, fence as `barrier=fence` way, name only when given; unchanged without target
- [x] 1.3 Unit tests in `osmNotes.test.js`: both variants, tag lines, link, length limits, regionLang fallback

## 2. Store and flow

- [x] 2.1 `reportMissing.js`: `reportTarget` and `startHint(target)` that opens at `form`, keeps the selection and pushes its history entry on top of the panel's
- [x] 2.2 `cancelReport` / back: closing returns to the panel; the panel cannot close while the dialog is open
- [x] 2.3 `ReportMissingFlow`: form reads `reportTarget` — hides known devices, fence and shade; name field only when unnamed; title and intro for "add to this playground"; note at the target's interior point
- [x] 2.4 Chips show the device's activity icon where it has one (shared icon map with `ActivityRow`)
- [x] 2.5 Shared session limit; at the limit, explain and offer MapComplete

## 3. Panel entry points

- [x] 3.1 `ContributeInvite`: "send a hint" action
- [x] 3.2 "Something missing? Send a hint" link right under "what kids can do" (moved from zone C, where it got lost)
- [x] 3.3 Both hidden when OSM notes are off

## 4. i18n (en + de only)

- [x] 4.1 Form title/intro for known playgrounds, entry-point labels
- [x] 4.2 Device names for new chips (reuse `equipment.devices.*` where present)
- [x] 4.3 `i18n.test.js` passes

## 5. Tests

- [x] 5.1 E2E: entry from the invitation and from the link under the activities (not in zone C); known items hidden; name field only when unnamed
- [x] 5.2 E2E: back closes the dialog and the same panel remains; no notes request before Send
- [x] 5.3 E2E: Send posts one note with the link and area tags (stubbed notes API); thanks step; limit shared with missing-playground reports
- [x] 5.4 Existing `report-missing-*.spec.js` still pass with the longer equipment list

## 5b. Review fixes

- [x] 5b.1 Inline link only after equipment has loaded
- [x] 5b.2 Send disabled for an empty hint
- [x] 5b.3 No own-note pin / "remember" for hints about known playgrounds
- [x] 5b.4 Browser Forward onto a closed hint's entry keeps the panel
- [x] 5b.5 Hint-specific limit text; unused `report.equipment.*` removed from en/de

## 6. Documentation

- [x] 6.1 `docs/user-guide.md` (Contributing): sending a hint about a playground
- [x] 6.2 `docs/contributing/frontend-guide.md` and `CLAUDE.md`: `reportMissing` store (`startHint`, `reportTarget`), ReportMissingFlow's two modes
- [x] 6.3 `make docs-build` passes
