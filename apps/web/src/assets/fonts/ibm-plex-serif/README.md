# IBM Plex Serif

Self-hosted webfonts for academic-theme headings and long-form reading text.
The application UI retains its system sans-serif stack, and the terminal theme
retains its own typography.

They are loaded through Astro's Fonts API (`fonts` in `astro.config.mjs`), which
fingerprints them, writes the `@font-face` rules and preloads the faces the
academic theme needs above the fold.

The files are the complete WOFF2 faces from the official
`@ibm/plex-serif@2.0.0` package:

| Local file                      | Upstream file                 |
| ------------------------------- | ----------------------------- |
| `ibm-plex-serif-regular.woff2`  | `IBMPlexSerif-Regular.woff2`  |
| `ibm-plex-serif-italic.woff2`   | `IBMPlexSerif-Italic.woff2`   |
| `ibm-plex-serif-semibold.woff2` | `IBMPlexSerif-SemiBold.woff2` |
| `ibm-plex-serif-bold.woff2`     | `IBMPlexSerif-Bold.woff2`     |

Source: <https://github.com/IBM/plex/tree/434af578549afcfdabd281f386e0ff7314fd20b0/packages/plex-serif>

IBM Plex Serif is Copyright © 2017 IBM Corp. and distributed under the SIL
Open Font License 1.1. See `LICENSE.txt` in this directory.
