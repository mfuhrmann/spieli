# spieli <img src="app/src/images/spieli_logo.png" height="100" align="right">

## Linguistically

*Pronunciation:* **[ˈʃpiːli]**

<u>Meaning/Definition:</u>
A German word, that usually marks an area for children, often equipped with various facilities or devices for playing [Usage: children's language]

<u>Article/Gender:</u>
In German, the grammatical gender is masculine: „der Spieli".
In English, it is used as a neuter noun: "the spieli".

## Technically

A free, interactive web map for exploring playgrounds based on [OpenStreetMap](https://openstreetmap.org) data — configurable for any region.

**See it live at [spieli.app](https://spieli.app)**: one map over many regions, each served by its own data-node. Anyone can run one for their city, district or country, and with it a map of their own ([why it works this way](https://spieli.eu/docs/concepts/federation/)).

### Historically

> **Origin:** This project is a further development of the original [Berliner Spielplatzkarte](https://github.com/SupaplexOSM/spielplatzkarte) by Alex Seidel.

---

## Deploy

An interactive installer downloads everything it needs and walks you through configuration: deployment mode (`data-node` / `ui` / `data-node-ui`), your OSM region and optional settings. It then generates a `.env`, pulls the images and optionally runs the first import.

**Requirements:** Docker with the Compose plugin, `bash`, `openssl`

The command for the current release is in the [Quick Start](https://spieli.eu/docs/getting-started/quick-start/).

To run it from a clone and work on it, see [Local Development](https://spieli.eu/docs/contributing/local-dev/).

To add your region to [spieli.app](https://spieli.app), see [Host a Region for spieli.app](https://spieli.eu/docs/getting-started/host-a-region/).

---

## Documentation

**[spieli.eu/docs](https://spieli.eu/docs/)**

Sorted by who you are: using the map, how spieli works, running it, translating, developing, and a reference section for everything you look up.

---

## Tech stack

Svelte 5 · Vite 8 · OpenLayers · Tailwind CSS · PostgreSQL/PostGIS · PostgREST · osm2pgsql · osmium · nginx · Docker

Full details: [Tech stack reference](https://spieli.eu/docs/reference/tech-stack/)

---

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full workflow (branch → commit → PR), or the [docs](https://spieli.eu/docs/) for how-to guides (e.g. [adding a playground device](https://spieli.eu/docs/contributing/add-device/)).

New to OSM concepts like relation IDs or PBF files? See the [glossary](https://spieli.eu/docs/reference/glossary/).

---

## Translations

[![Translation status](https://hosted.weblate.org/widget/spieli/ui-strings/svg-badge.svg)](https://hosted.weblate.org/engage/spieli/)

spieli is translated with [Weblate](https://weblate.org/), a libre web-based translation platform. Weblate hosts the project free of charge under its [Libre plan](https://weblate.org/hosting/) for free software projects.

**[Help translate spieli →](https://hosted.weblate.org/engage/spieli/)** — no GitHub account and no JSON knowledge needed; a free Weblate account is enough. See the [translator instructions](https://spieli.eu/docs/contributing/translation-guide/).

<a href="https://hosted.weblate.org/engage/spieli/">
  <img src="https://hosted.weblate.org/widget/spieli/ui-strings/multi-auto.svg" alt="Translation status per language" />
</a>

---

## Matrix Contact

Come and let's play:
https://matrix.to/#/#spieli:matrix.org

---

## License

[GNU General Public License v3.0](LICENSE)

Map data © [OpenStreetMap](https://openstreetmap.org) contributors, available under the [Open Database License (ODbL)](https://www.openstreetmap.org/copyright).
