# ET Book

Self-hosted webfonts for reading surfaces and headings (see `apps/web/src/styles/fonts.css`).

- Source: https://github.com/edwardtufte/et-book (branch `gh-pages`)
- License: MIT, (c) 2015 Dmitry Krasny, Bonnie Scranton, Edward Tufte — see [LICENSE](./LICENSE)

| Local file                          | Upstream path                                                                                      |
| ----------------------------------- | -------------------------------------------------------------------------------------------------- |
| `et-book-roman-lining.woff2`        | `et-book/et-book-roman-line-figures/et-book-roman-line-figures.ttf` (converted)                    |
| `et-book-roman-old-style.woff2`     | `et-book-ligatures-enabled/et-book-roman-old-style-figures/etbookot-roman-webfont.woff2`           |
| `et-book-semi-bold-old-style.woff2` | `et-book/et-book-semi-bold-old-style-figures/et-book-semi-bold-old-style-figures.ttf` (converted)  |
| `et-book-bold.woff2`                | `et-book-ligatures-enabled/et-book-bold-line-figures/etbookot-bold-webfont.woff2`                  |
| `et-book-display-italic.woff2`      | `et-book-ligatures-enabled/et-book-display-italic-old-style-figures/etbookot-italic-webfont.woff2` |

## Families

| Family           | Weight / style | Face                                                          |
| ---------------- | -------------- | ------------------------------------------------------------- |
| `et-book`        | 400 normal     | Roman, oldstyle figures                                       |
| `et-book`        | 400 italic     | Display italic, oldstyle figures                              |
| `et-book`        | 600 normal     | Semi-bold, oldstyle figures (matches Astryx heading weight)   |
| `et-book`        | 700 normal     | Bold, lining figures — upstream has no bold oldstyle cut      |
| `et-book-lining` | 400 normal     | Roman, lining figures — for figures that should stand upright |

Reading text (`--font-family-reading`) and headings (`--font-family-heading`) both use `et-book`,
so numbers are oldstyle throughout; only `<strong>` falls back to the lining-figure bold cut.
Use `et-book-lining` where upright figures matter more than book consistency.

## Conversion

Upstream only ships woff2 for three faces; the other two were converted from TTF once and
committed, so builds never need the conversion tooling:

```sh
python3 -m pip install fonttools brotli
python3 -m fontTools.ttLib.woff2 compress input.ttf -o output.woff2
```

## Caching

Do not put these files in `public/`: importing them from CSS lets Astro fingerprint them
into `/_astro/`, which the Node adapter serves with `Cache-Control: public, max-age=31536000,
immutable`.
