# Design

## Context

"Missing playground?" (#1000) is `ReportMissingFlow.svelte` driven by `stores/reportMissing.js`: steps `place → dupe → choose → form → done`, one history entry while open (#997), `reportBusy` while sending, notes built and sent by `lib/osmNotes.js` (`buildNoteText`, `createNote`, session limit `SESSION_LIMIT = 3` in sessionStorage, opt-in own-note pins in `spieli.ownNotes`). Its form already has equipment chips (`REPORT_EQUIPMENT`, 6 devices), fenced, name, free text and the privacy notice.

`startReport()` clears the selection, because placing needs the map. A hint about a known playground must keep the panel open underneath.

The detail panel (#1077) already knows what is known: `deviceKeysOf()` in `lib/activities.js` (separate devices and area tags), `shadeState()`, `has_fence`, `name`. Every catalogue device carries an `activity`, and `ActivityRow` maps activities to icons.

## Goals / Non-Goals

**Goals:**
- One form and one sending path for both "missing" and "known" playgrounds.
- The visitor is only asked about what spieli does not know.
- Mappers get a note they can act on without guessing: object link, area tags.

**Non-Goals:**
- Photos (notes are text; the invitation keeps its "add a photo" MapComplete link).
- Checking for existing notes at the playground (decided: every hint is welcome).
- Server-side storage or moderation.
- Changing what the server derives from area tags (#1074).

## Decisions

**D1: Dialog, reusing the missing-playground flow.**
Inline in the panel was considered. It would rebuild what the flow already solves (history entry so back closes it, busy lock, thanks step with note link, own-note pins), and the privacy notice would bloat the panel. A new store entry `startHint(playground)` sets a `reportTarget` (osm type and id, interior point, known device keys, fence/shade/name known) and jumps to `form`. Unlike `startReport()` it does not clear the selection: its history entry goes on top of the panel's, so back closes only the dialog. `cancelReport` and the busy lock are shared.

**D2: Equipment chips are devices, with activity icons.**
Devices tell the mapper what to tag; activities ("climb") would not. The chip shows the icon of the device's catalogue activity where it has one and text only otherwise. The list is the 14 most common devices in Fulda's data and replaces `REPORT_EQUIPMENT` for both flows: swing, basketswing, slide, sandpit, seesaw, springy, climbingframe, climbingwall, roundabout, balancebeam, horizontal_bar, playhouse, zipwire, water (water play). Anything else goes into the free text.

**D3: Known items are hidden, not shown greyed out.**
It saves space on a phone, and a visitor who thinks something is missing can still say so in the free text. Easy to revisit.

**D4: Area tags in the note.**
The visitor names devices, not positions, so the note suggests `playground:<device>=yes` on the playground area. Mappers may still map separate points. spieli reads the area schema in the panel today; flags and filters follow with #1074. Shade becomes `shade=yes|partial`; a fence stays a suggested separate `barrier=fence` way, as in #1000.

**D5: Note text variant.**
`buildNoteText` gets a `target` option. With a target the intro reads "A spieli visitor adds to this playground: <link>" (in `regionLang`), the area-tag block replaces `leisure=playground`, and the name line only appears when the visitor gave one. Without a target, the text is unchanged.

**D6: Entry points and the limit.**
Empty panel: the `ContributeInvite` gets a "send a hint" action. Every other panel: a small text link "Something missing? Send a hint" directly after the "what kids can do" block, the end of zone A — right where the visitor has just seen what spieli knows. It was first placed in zone C next to MapComplete, at the very bottom, where it got lost among background information. Both hidden when `osmNotesUrl` is off. The session limit is shared; at the limit the form explains it and offers MapComplete, as the choose step does today.

**D7: Review fixes.** A hint cannot be sent empty (a known playground's location carries no information); hints get no "remember" pin (it sat on the playground's interior point and swallowed taps for it — the playground is on the map anyway); the inline link waits for equipment, so the known-device snapshot is complete; Forward onto the closed hint's history entry steps back instead of closing the panel; the limit message is hint-specific; the unused `report.equipment.*` strings are removed.

## Risks / Trade-offs

- **Shared flow gets two modes.** ReportMissingFlow already has many steps; a target-aware form adds branches. Keep the difference in data (`reportTarget`), not in duplicated markup.
- **History with a panel underneath.** The panel's and the dialog's entries stack; a bug here breaks back navigation (#997). E2E must cover back from the dialog, and closing the panel while the dialog is open must not be possible.
- **Mappers in quiet regions.** Notes may sit unread where nobody works on them. Accepted: the visitor's knowledge is still recorded publicly.
- **Area-schema notes before #1074.** A mapper who follows the suggestion improves the panel immediately; flags and filters only after #1074.
