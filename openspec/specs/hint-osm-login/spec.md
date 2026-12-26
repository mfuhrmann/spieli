# hint-osm-login Specification

## Purpose

Lets visitors send hints about playgrounds to local mappers as OSM notes under their own OpenStreetMap account, because OSM no longer accepts anonymous notes.

## Requirements

### Requirement: Hints are sent only with an OSM account

Every hint, whether about a missing playground or about a known one, SHALL be created as an OSM note authenticated with the visitor's own OpenStreetMap account. spieli SHALL NOT send an anonymous note, even while the notes server would accept one.

#### Scenario: Note carries the visitor's account
- **WHEN** a logged-in visitor presses Send in the hint form
- **THEN** the note is created on the notes server with the visitor's access token
- **AND** the note's first comment belongs to the visitor's OSM user, not "anonymous"

#### Scenario: No anonymous fallback
- **WHEN** the visitor closes the login popup without logging in
- **THEN** no note is created
- **AND** the form is still open with everything the visitor entered

### Requirement: Hints are offered only when login is configured

The hint form and every entry point to it SHALL be offered only when both the notes server and an OAuth client ID are configured for the instance. Otherwise MapComplete SHALL be the only way to contribute that is offered.

#### Scenario: No client ID configured
- **WHEN** the instance has no OAuth client ID
- **THEN** "missing playground?" offers only MapComplete
- **AND** the playground panel shows no "send a hint" entry point, while its MapComplete link stays

#### Scenario: Notes switched off
- **WHEN** the notes server is switched off for the instance, whether or not a client ID is set
- **THEN** no hint form or hint entry point is shown

### Requirement: The hint is the main way to report, MapComplete a side door

Wherever hints are enabled, reporting a missing playground SHALL lead from placing the spot straight to the hint form, without a step that asks the visitor to choose between a hint and MapComplete. The form SHALL offer MapComplete at the same spot as a secondary link for experienced mappers.

#### Scenario: No duplicate nearby
- **WHEN** a visitor places the spot and no known playground is nearby
- **THEN** the hint form opens directly
- **AND** it contains a secondary link that opens MapComplete at that spot

#### Scenario: Duplicate found, visitor reports anyway
- **WHEN** the duplicate check finds a known playground and the visitor chooses to report another one
- **THEN** the hint form opens directly

#### Scenario: Outside the map's data
- **WHEN** the visitor places the spot outside the area this map has data for
- **THEN** the hint form opens with a sentence saying that spieli cannot check whether OpenStreetMap already has the playground there

#### Scenario: Hints not available
- **WHEN** hints are not enabled for the instance
- **THEN** reporting a missing playground offers MapComplete at the spot instead of the form

### Requirement: Login happens on Send, without losing the form

When a visitor who is not logged in presses Send, spieli SHALL open the notes server's login in a popup and keep the form and its input open meanwhile, showing that it is waiting for the login. When the login comes back, spieli SHALL send the hint without asking for anything again.

#### Scenario: Login and send in one go
- **WHEN** a visitor who is not logged in fills in the form and presses Send
- **AND** logs in to OSM in the popup and allows access
- **THEN** the popup closes, the hint is sent, and the thank-you step is shown

#### Scenario: Popup blocked
- **WHEN** the browser blocks the login popup
- **THEN** the form shows a link that opens the same login in a new tab

#### Scenario: Visitor gives up on the login
- **WHEN** the visitor cancels the wait in the form
- **THEN** the form offers Send again with everything entered, and nothing is sent

### Requirement: Registration on the way keeps the hint reachable

A visitor without an OSM account SHALL be able to register from the login popup. spieli's login landing page SHALL complete the login even when it opens in a fresh tab from OSM's confirmation email instead of in the popup.

#### Scenario: Confirmation link opened in the same browser
- **WHEN** a visitor registers from the popup, confirms by email in the same browser and continues the authorisation
- **THEN** the spieli tab that still holds the form receives the login and sends the hint
- **AND** the landing tab tells the visitor to go back to the spieli tab

#### Scenario: Confirmation link opened elsewhere
- **WHEN** the landing page opens in a browser where no spieli login is waiting
- **THEN** it tells the visitor that the account is ready and to press Send again in spieli, where they then log in normally

### Requirement: The login lasts for the tab and can be ended

A login SHALL last only as long as the browser tab and SHALL be requested with the note-writing permission only. While logged in, the form SHALL say so and offer to log out. Logging out SHALL revoke the token on the notes server.

#### Scenario: Second hint in the same visit
- **WHEN** a visitor who already sent a hint in this tab sends another one
- **THEN** no login popup opens

#### Scenario: New tab or new visit
- **WHEN** the visitor opens spieli in a new tab or after closing the tab
- **THEN** they are not logged in

#### Scenario: Logging out
- **WHEN** the visitor chooses to log out in the form
- **THEN** the token is revoked on the notes server and forgotten in the browser, and the next Send asks for a login again

#### Scenario: Token no longer valid
- **WHEN** the notes server rejects the stored token, for example because it was revoked on openstreetmap.org
- **THEN** spieli forgets the token and asks for a login again, keeping the form

### Requirement: The privacy notice describes an attributed note

The hint form SHALL tell the visitor before sending that the hint appears publicly on OpenStreetMap under their OSM user name and cannot be changed or withdrawn afterwards, and SHALL link to the OpenStreetMap Foundation's privacy policy and to the instance's privacy page. The instance's privacy page SHALL list the login service.

#### Scenario: Notice shown in the form
- **WHEN** the hint form is open
- **THEN** it states that the hint is public under the visitor's OSM name and cannot be withdrawn

#### Scenario: Privacy page lists the login
- **WHEN** hints are enabled on an instance
- **THEN** its privacy page lists the OSM login service together with the notes service

### Requirement: The note stays findable as a spieli hint

The note text SHALL keep the `#spieli` marker, so that spieli hints can be found and followed (for example by the Matrix feed of spieli notes). It SHALL NOT say that the hint was sent without an account.

#### Scenario: Marker present
- **WHEN** a hint is sent
- **THEN** its text contains `#spieli`
- **AND** does not contain the "reported without an OSM account" line

### Requirement: No per-session limit and no stored own hints

spieli SHALL NOT limit the number of hints per session, and SHALL NOT store sent hints in the browser or show them as pins. Hints stored by earlier versions SHALL be deleted from the browser.

#### Scenario: More than three hints
- **WHEN** a logged-in visitor sends a fourth hint in one session
- **THEN** it is sent like the first

#### Scenario: Leftover stored hints
- **WHEN** a browser still holds own hints stored by an earlier version
- **THEN** spieli deletes them on load and shows no own-hint pins
