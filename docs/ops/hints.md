# Hints from visitors

Visitors can tell local mappers about a playground that is missing from OpenStreetMap, or about what is at a known one. A hint becomes a public [OSM note](https://wiki.openstreetmap.org/wiki/Notes) that local mappers review. The visitor sends it with **their own OpenStreetMap account**: the OSM community is phasing out anonymous notes, so spieli no longer sends any ([#1151](https://github.com/mfuhrmann/spieli/issues/1151)).

The visitor's browser sends the note itself, and only when they press *Send*. This instance stores nothing and proxies nothing. For that to work the instance needs one setting: the client ID of an OAuth application registered on openstreetmap.org. **Without it no hint form is offered**, and MapComplete is the only way to contribute.

## What the visitor sees

1. They fill in the hint form and press *Send*.
2. The first time in a tab, a popup from openstreetmap.org asks them to log in and allow spieli to create notes. Visitors without an account can register there. OSM brings them back to the authorisation after the confirmation email.
3. The popup closes and the hint is sent under their OSM user name. Further hints in the same tab need no new login, and the form offers to log out.

spieli asks for the `write_notes` permission only. The token cannot edit the map, read private data or do anything else on the visitor's behalf, and it is kept for the tab only (`sessionStorage`).

## Register the OAuth application

Do this once for all instances you run. Use an account that belongs to the project or organisation rather than to one person. Whoever owns the application can delete it, and every instance that uses its client ID stops offering hints at that moment.

1. Log in at [openstreetmap.org](https://www.openstreetmap.org) and open **My Settings → OAuth 2 applications → Register new application**.
2. Fill in:

    | Field | Value |
    |---|---|
    | Name | the name visitors see when OSM asks for their permission, for example `spieli` |
    | Redirect URIs | one line per origin that serves the spieli UI, each ending in `/osm-login.html` (see below) |
    | Confidential application | **unchecked**. spieli runs in the browser and cannot keep a secret, so the login is secured with PKCE instead |
    | Permissions | only **Modify notes** (`write_notes`) |

3. Save, and copy the **Client ID**. You do not need the client secret.
4. Set it in `.env` and recreate the app container ([Configure the instance → Applying changes](configure.md#applying-changes)):

    ```bash
    OSM_OAUTH_CLIENT_ID=<client id>
    ```

### Redirect URIs

OSM sends the visitor back only to an address registered with the application, so **every origin that serves the spieli UI needs its own line**, for example:

```text
https://spieli.example.org/osm-login.html
https://hessen.spieli.example.org/osm-login.html
```

In a federation that means the hub and every data node that also serves the UI. When you add a stack, add its line before you set the client ID there. Otherwise OSM refuses the login with an "invalid redirect URI" error, and visitors only see that error page.

## Testing without creating real notes

Point the instance at the OSM development server, which has its own accounts and its own database:

```bash
OSM_NOTES_URL=https://master.apis.dev.openstreetmap.org
OSM_OAUTH_CLIENT_ID=<client id of an application registered on the dev server>
```

Register that application on [master.apis.dev.openstreetmap.org](https://master.apis.dev.openstreetmap.org) in the same way, with your test origin as its redirect URI. OSM accepts `http` only for `http://127.0.0.1`. Anything else must be `https`. The login also needs a secure context in the browser, so it does not work over plain `http` to a LAN address.

## Switching hints off

Leave `OSM_OAUTH_CLIENT_ID` unset, or set `OSM_NOTES_URL=false`. Either way no hint form and no hint link is shown, the browser never contacts OSM for it, and the privacy page drops the row. MapComplete stays available for visitors who want to map themselves.

## Following the hints

Every note spieli sends contains `#spieli`. To see all of them, open or closed, search the notes API:

```text
https://api.openstreetmap.org/api/0.6/notes/search.json?q=%23spieli&closed=-1
```

The same search exists as an RSS feed (`notes/search.rss?q=%23spieli&closed=0&sort=created_at`), which a feed bot can post into a chat room.

All variables: [Configuration Reference](configuration.md).
