## Development

This is an Astro app using Vite Plus, React, and Astryx.

- Astro MCP is available as `mcp_servers.astro-docs`
- From the repository root run `./ainigma dev check teaching`, `./ainigma dev test teaching`, and `./ainigma dev build teaching` before handing off changes.
- Before adding UI, run `./ainigma dev run astryx build "<idea>"`, inspect named templates, and read the component docs for every Astryx component used.
- Full pages use `AppShell`; secondary regions use `Layout` and `LayoutPanel`.
- Use Astryx layout primitives instead of raw `<div>` elements. Dense records are rows, while cards are reserved for independent dashboard widgets.
- Use semantic theme tokens for styling. In `src/theme/create-theme.ts`, `src/theme/academic.ts` is the base and `src/theme/terminal.ts` declares only deltas. After editing, regenerate the committed `src/theme/*.generated.css` with `./ainigma dev exec node apps/web/scripts/build-theme.mjs`.
- Operational learner state comes from narrowly granted Supabase RPCs; local examples belong in the Supabase seed, never in web fallbacks.
