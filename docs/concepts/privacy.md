# Privacy by design

A playground map is used by parents, often on a phone, often near home. Which playgrounds someone looks at, and where they search, says a lot about where their children are. spieli is built so that this information goes as few places as possible, and so that the places it does go are named.

This page explains the approach. The service-by-service detail is in [External Services](../reference/external-services.md).

## One address instead of many

A typical web map loads its background tiles from a tile provider, its search from a geocoder, its photos from a photo host and its reviews from a review service. Each of them receives the visitor's IP address and learns what that visitor is looking at.

In a default spieli deployment, the browser talks to **one** server: the spieli instance it opened (on a hub, also the servers of the regions on screen, see [below](#federation-keeps-it-split)). That instance fetches everything else on the visitor's behalf and keeps a cache:

```mermaid
flowchart LR
    browser["your browser"]
    instance["spieli instance<br/>app · API · cache"]
    services["background map<br/>search (Nominatim)<br/>photos (Wikimedia Commons)<br/>reviews (Mangrove)"]

    browser -- "the only connection" --> instance
    instance -- "fetches on your behalf,<br/>without your address" --> services
```

The outbound requests carry no cookies, no referrer, no browser language and no forwarded IP address. The services see a spieli server, not a visitor. And many visitors share one cached answer: the background map of Fulda is fetched once, not once per family.

If a service cannot be reached, the feature fails instead of quietly falling back to a direct connection. A fallback would reveal exactly the addresses the proxy is there to protect, at the moment nobody is watching.

## Nothing is written down

The server keeps no access log at all, not for the map, not for the API, not for the proxied services. Proxying moves the visitor's request stream onto the operator's server, and recording it there would create the very trail the proxy removes. Only errors are logged. An operator who puts their own reverse proxy in front of spieli has to make sure it does not log those requests one layer up.

spieli sets no cookies, runs no analytics and has no user accounts.

## What still leaves, and when

Three things still connect the browser to a third party. Each is deliberate, and each happens only in a specific situation:

| What | When | Why it is not proxied |
|---|---|---|
| Panoramax street-level photo **thumbnails** | When you open a playground that has street-level photos | The photo service redirects to hosts that change per installation; a proxy cannot follow them |
| The Panoramax **viewer** | Only when you click the thumbnail to open it, and only until you close it | It is a full application from another site; running it under spieli's address would hand it spieli's privileges |
| An OpenStreetMap **note** (a hint about a playground) and the OpenStreetMap **login** it needs | Only when you press Send: the login window (the first time in a tab), the access key, the note. And when you log out | The note is sent with your own OpenStreetMap account; passing it through spieli's server would put your access key in the server's hands and gain nothing |

The viewer goes furthest of the three, which is why it waits for a click. An iframe gets its own browsing context on the provider's site, with cookies, storage and the provider's own scripts; the live viewer tries to set an analytics cookie. spieli loads it with `referrerpolicy="no-referrer"` and a sandbox, but the sandbox has to allow scripts and the frame's own origin, or the viewer renders nothing, so it does not stop that cookie. What protects visitors is that the iframe does not exist until they ask for it, and is destroyed again when they close it.

Links to MapComplete, OpenStreetMap or Wikidata transfer nothing until they are clicked.

Panel sections that start closed contact nothing until they are opened. Reviews start closed.

## What stays in your browser

spieli stores a few things in the browser itself. None of them is sent anywhere:

| What | Why | When |
|---|---|---|
| Whether mapping detail is on | So the map looks the same next time | When you switch it |
| Your OpenStreetMap access key and user name | So a second hint in the same tab needs no new login. The key may only create notes | After you log in to send a hint; deleted when the tab closes or you log out (which also withdraws it at OpenStreetMap) |
| A one-time check value for the login | Proves that the login answer belongs to the login you started | From pressing Send until you are logged in, at most 15 minutes |
| A key pair for reviews | It is your identity to Mangrove, so your reviews can be signed | Only when you write your first review |

## Federation keeps it split

In a [federation](federation.md), the browser fetches each region's playgrounds from that region's own server. Once regions are run by different people, no single operator sees every region a visitor looks at. Data-nodes have no accounts and no cookies, nobody can write anything through them, and by default they log nothing either.

## The operator decides, and the privacy page follows

An operator can switch any proxy off, or use a third-party background map instead of the cached one. That is a legitimate choice, but it is never silent: the instance generates its privacy page and its Content Security Policy from the same configuration, so a service that is contacted directly is also named on the privacy page and allowed in the policy. Neither is hard-coded.

That is also why we do not write that spieli "does not track anyone". What a given instance does depends on how it is configured. What spieli guarantees is that the default is as quiet as we could make it, and that every deviation from it shows up where visitors can read it.

## Where to go next

| I want to… | Go to… |
|---|---|
| See every external service and how it is reached | [External Services](../reference/external-services.md) |
| Switch a proxy off, or size the cache | [Basemap and external services → External-service proxies](../ops/basemap-and-services.md#external-service-proxies) |
| Understand the Content Security Policy | [Security → nginx security headers](../ops/security.md#nginx-security-headers) |
| Write the imprint and privacy notice for my instance | [Configure the instance → Legal pages](../ops/configure.md#legal-pages) |
