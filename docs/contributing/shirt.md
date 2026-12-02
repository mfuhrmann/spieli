# Build the Shirt Print

`marketing/shirt/` holds a spieli shirt motif for DTF printing (direct to film): the [poster](poster.md) in shirt form. The big pin stands on a strip of meadow between trees and two small pins, clouds and the sun above, the `spieli.eu` word mark and "DIE SPIELPLATZKARTE" underneath. There is no frame or background: the shirt is the sky.

![The shirt print on a light and a dark shirt](https://raw.githubusercontent.com/mfuhrmann/spieli/main/marketing/shirt/preview.png)

```bash
make shirt                # rewrites marketing/shirt/spieli-shirt-{light,dark}.png and preview.png
make shirt FRAME=1        # also writes *-frame.png for the shop's mock-up (not committed)
```

| File | What it is |
|---|---|
| `spieli-shirt-light.png` | For light shirts, white included: dark lettering, the clouds with an ink edge. |
| `spieli-shirt-dark.png` | For dark shirts: white lettering, no edge around the clouds. |
| `preview.png` | Both, each on its shirt colour, for the PR and anyone browsing the folder. |
| `*-frame.png` | Only with `FRAME=1`: the upload with the print area outlined in pink and a tick every 5 cm, so the shop's mock-up shows where the motif sits on the shirt. **Never order these**; they are git-ignored. |

The uploads are committed, so they can go to a print shop without building. Rebuild them only for a real change.

Needs fonttools (`pip install fonttools`), `rsvg-convert` and ImageMagick (`magick`). The pixel font, Silkscreen (OFL), is vendored in `marketing/shirt/fonts/`; no network is needed.

## Format

Every upload is a transparent 300 dpi canvas of the shop's whole print area, 350 × 396 mm. The motif is 300 mm wide, centred, 40 mm from the top. The shop places an upload over its print area and has no positioning of its own, so the position is part of the file. Change `WIDTH_MM` and `TOP_MM` in `tools/build-shirt.py` to move or resize it; check the result in the shop's mock-up with `FRAME=1`.

The size was settled in that mock-up: at 25 cm wide the motif looked lost on the shirt, and placed 3 cm from the top of the print area it sat too high.

## Print limits

DTF film can lift in the wash where ink is thinner than 1 mm, and gaps narrower than 0.5 mm can fill up. The build measures both on every run and prints them; with pixel art at about 3 mm per pixel, both stay at 0 %. A change that pushes either above 0 needs a look.

## Where the parts come from

- **Sun, bush, small tree, `spieli.eu` word mark**: read from `marketing/poster/poster.html` at build time, so poster and shirt stay one design.
- **Meadow, big tree, clouds, small pins**: pixel art in `tools/build-shirt.py`, all on one grid of about 3 mm.
- **Big pin**: the app logo, `app/src/images/spieli_logo.png`, placed as an image. The logo is soft pixel art that is not on a clean grid. Snapping it to one was tried and given up: every cleanup moved roof, swing and slide visibly away from the logo, while at print size (85 dpi of logo on the shirt) its soft edges are under a millimetre and do not show. Its alpha is cut at 50 %, because DTF has no half-transparent ink and the soft edge pixels would print as a pale fringe.
- **Lettering**: Silkscreen Bold, caps 11 mm. Not smaller: about the size of "OPENSTREETMAP" on the OSM Fulda map shirt, the smallest text there that still reads from a distance.
