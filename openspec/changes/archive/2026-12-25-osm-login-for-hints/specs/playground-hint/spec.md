# Spec Delta

## MODIFIED Requirements

### Requirement: A hint can be sent about a known playground

The playground detail panel SHALL offer sending a hint about the selected playground whenever hints are enabled for the instance (OSM notes configured and an OAuth client ID set). The hint SHALL be created as a public OSM note at the playground's location, with the visitor's own OSM account, only when the visitor presses Send.

#### Scenario: Entry point in an empty panel

- **WHEN** the panel shows the contribution invitation because nothing is known about the playground
- **THEN** the invitation offers sending a hint

#### Scenario: Entry point for every playground

- **WHEN** any playground panel is open and zone A shows what is known
- **THEN** a "something missing? send a hint" link follows directly after the "what kids can do" block, not at the bottom of the panel

#### Scenario: Notes disabled

- **WHEN** the instance has OSM notes switched off, or no OAuth client ID configured
- **THEN** no hint entry point is shown, and the panel's MapComplete links remain

#### Scenario: Nothing is sent before Send

- **WHEN** the visitor opens the hint form and closes it again
- **THEN** no request is made to the notes service or to the OSM login

## REMOVED Requirements

### Requirement: Hints share the missing-playground limits and privacy notice

**Reason**: Since #1151 every hint is sent with the visitor's own OSM account, so OSM's account-based limits replace spieli's per-session limit, and nothing is kept on the device beyond the tab's login. The public-note notice now names the visitor's user name instead of the IP address.

**Migration**: Covered by `hint-osm-login`: "Hints are sent only with an OSM account", "The privacy notice describes an attributed note" and "No per-session limit and no stored own hints".
