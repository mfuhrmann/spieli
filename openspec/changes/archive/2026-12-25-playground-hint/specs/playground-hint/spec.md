# Spec Delta

## Purpose

Lets visitors without an OpenStreetMap account tell local mappers what is at a playground spieli already knows, as a public OSM note sent from the detail panel.

## ADDED Requirements

### Requirement: A hint can be sent about a known playground

The playground detail panel SHALL offer sending an anonymous hint about the selected playground whenever OSM notes are enabled for the instance. The hint SHALL be created as a public OSM note at the playground's location only when the visitor presses Send.

#### Scenario: Entry point in an empty panel

- **WHEN** the panel shows the contribution invitation because nothing is known about the playground
- **THEN** the invitation offers sending a hint

#### Scenario: Entry point for every playground

- **WHEN** any playground panel is open and zone A shows what is known
- **THEN** a "something missing? send a hint" link follows directly after the "what kids can do" block, not at the bottom of the panel

#### Scenario: Notes disabled

- **WHEN** the instance has OSM notes switched off
- **THEN** no hint entry point is shown

#### Scenario: Nothing is sent before Send

- **WHEN** the visitor opens the hint form and closes it again
- **THEN** no request is made to the notes service

### Requirement: The form offers only what is not known

The hint form SHALL offer equipment as tappable chips from a fixed list of common devices, plus fenced and shaded (yes or partly), and a free-text field. Equipment already known for the playground, from separately mapped devices or from area tags, SHALL NOT be offered. Fenced and shade SHALL NOT be offered when already recorded. A name field SHALL appear only when the playground has no name.

#### Scenario: Known equipment hidden

- **WHEN** the playground already has a mapped swing
- **THEN** the form does not offer a swing chip

#### Scenario: Known shade hidden

- **WHEN** the playground's shade is recorded
- **THEN** the form offers no shade choice

#### Scenario: Named playground

- **WHEN** the playground has a name
- **THEN** the form shows no name field

#### Scenario: Chip labels

- **WHEN** a device has an activity
- **THEN** its chip shows that activity's icon and the device name; otherwise only the device name

### Requirement: The note tells mappers exactly what to change

The note text SHALL be written in the region's language, SHALL link to the playground's OSM object, and SHALL list the visitor's observations as suggested tags in key=value form, one per line: equipment as area tags (`playground:<device>=yes`), shade as `shade=yes` or `shade=partial`, a fence as its own `barrier=fence` way, a name as `name=…`. Free text SHALL be included as given, length-limited.

#### Scenario: Equipment as area tags

- **WHEN** the visitor taps slide and sandpit
- **THEN** the note lists `playground:slide=yes` and `playground:sandpit=yes` on separate lines

#### Scenario: Link to the object

- **WHEN** the hint concerns way 123
- **THEN** the note contains a link to that way on openstreetmap.org

### Requirement: The hint is a dialog over the panel

The hint SHALL open as a modal dialog above the open panel. Browser back and the dialog's close action SHALL return to the panel with the same playground selected. While the note is being sent, the dialog SHALL not close.

#### Scenario: Back returns to the panel

- **WHEN** the dialog is open and the visitor uses browser back
- **THEN** the dialog closes and the same playground's panel is still shown

#### Scenario: Sent

- **WHEN** the note was created
- **THEN** the dialog thanks the visitor and links to the note

### Requirement: Hints share the missing-playground limits and privacy notice

Hints about known playgrounds SHALL count toward the same per-session limit as missing-playground reports, SHALL show the same notice that the note is public, cannot be withdrawn and that the notes service sees the visitor's IP address, and SHALL keep a sent hint on the device only when the visitor opts in.

#### Scenario: Limit shared

- **WHEN** the visitor has already sent the session's maximum of reports and hints
- **THEN** the hint form does not offer Send and points to MapComplete instead
