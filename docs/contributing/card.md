# Build the Info Card

`marketing/card/` holds a spieli info card the size of a business card (85 × 55 mm, landscape), to hand out or leave at playgrounds, cafés and kindergartens. The front is the [poster](poster.md)'s scene: the big pin with its speech bubble on the meadow, "Spielplätze gesucht?" and the `spieli.eu` word mark. The back is the playground fence of the docs start page: equipment peeking over it, a gate with a path, and the QR code to spieli.eu on a signboard.

![Front and back of the info card](https://raw.githubusercontent.com/mfuhrmann/spieli/main/marketing/card/print/card-de.png)

```bash
make card                                # all languages
python3 tools/build-card.py --lang de    # one
```

| File | What it is |
|---|---|
| `print/card-<lang>-a4.pdf` | Ten cards on A4 portrait, cut marks outside, light hairlines across the front. Page 1 front, page 2 back. |
| `print/card-<lang>.png` | Front above back of one card, for the PR and anyone browsing the folder. |

The PDFs are committed, so people can print without building. Rebuild them only for a real change.

## Printing

Print **double-sided, flipped on the long edge**, at actual size (100 %), on card of about 250–300 g/m² if the printer takes it. The grid is centred on the sheet, so front and back meet; cut with the front facing up, along the hairlines. A card turned over sideways shows its back upright.

## How it is built

- `card.html` is one template for both sides and all languages: `card.html?side=front|back&lang=de|en|sk` opens in a browser on its own. Its strings are the poster's, cut to what fits.
- `sheet.html` places ten of them on A4.
- `tools/build-card.py` first copies spieli's own pixel art into `card.html`, between markers: `<!--poster:NAME attrs-->…<!--/poster-->` takes the sun, hills, meadow edge, trees, the word mark and the webfonts from `marketing/poster/poster.html`; `<!--docs:NAME attrs-->…<!--/docs-->` takes the swing, tower and gate leaf from `web/docs-start.html`. Change placement in the marker's attributes, never what is between the markers: the next build overwrites it. Then it renders the sheets with headless Chromium and flattens each page with Ghostscript into one opaque 600 dpi image, as `build-poster.py` does (a Brother inkjet's PDF firmware dropped the pins otherwise).
- Needs Chromium, Ghostscript, ImageMagick (`magick`) and network for the fonts.
