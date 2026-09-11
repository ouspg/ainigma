/**
 * DISPOSABLE dev-only font prototype: preview reading/heading candidates.
 *
 * To remove: delete this file and the `font-prototype.ts` <script> line in
 * src/layouts/BaseLayout.astro. Nothing ships to production
 * (`import.meta.env.DEV` is false in builds), and no theme, token, or
 * committed CSS was changed — the picker only sets inline CSS variables.
 */
if (import.meta.env.DEV) {
  const candidates: Record<string, string> = {
    "Source Serif 4": '"Source Serif 4", Georgia, serif',
    "IBM Plex Serif": '"IBM Plex Serif", Georgia, serif',
    Literata: "Literata, Georgia, serif",
    "Charter (macOS system)": 'Charter, "Bitstream Charter", Georgia, serif',
    Spectral: "Spectral, Georgia, serif",
    "STIX Two Text": '"STIX Two Text", Georgia, serif',
  };
  /** Google Fonts CSS2 query per family; absent keys are system fonts. */
  const googleQueries: Record<string, string> = {
    "Source Serif 4": "Source+Serif+4:ital,opsz,wght@0,8..60,400;0,8..60,600;1,8..60,400",
    "IBM Plex Serif": "IBM+Plex+Serif:ital,wght@0,400;0,600;1,400",
    Literata: "Literata:ital,opsz,wght@0,7..72,400;0,7..72,600;1,7..72,400",
    Spectral: "Spectral:ital,wght@0,400;0,600;1,400",
    "STIX Two Text": "STIX+Two+Text:ital,wght@0,400;0,600;1,400",
  };
  const current = "Current (ET Book)";
  const storageKey = "ainigma-font-prototype";

  const stylesheets = Object.entries(googleQueries).map(([name, query]) => {
    const link = document.createElement("link");
    link.rel = "stylesheet";
    link.dataset.fontPrototype = name;
    link.href = `https://fonts.googleapis.com/css2?family=${query}&display=swap`;
    return link;
  });

  /** ClientRouter replaces <head>; re-attach whatever the swap detached. */
  function ensureStylesheets() {
    for (const link of stylesheets) {
      if (!link.isConnected) document.head.append(link);
    }
  }

  function stackFor(label: string): string {
    return candidates[label] ?? "";
  }

  function apply(label: string) {
    const root = document.documentElement;
    const stack = stackFor(label);
    for (const property of ["--font-family-reading", "--font-family-heading"]) {
      if (stack) {
        root.style.setProperty(property, stack);
      } else {
        root.style.removeProperty(property);
      }
    }
  }

  /** Force the download and surface failures on the picker itself. */
  async function verify(label: string, select: HTMLSelectElement) {
    const family = stackFor(label).split(",")[0]?.replace(/"/g, "").trim();
    if (!family) {
      select.style.borderColor = "#999";
      select.title = "ET Book (bundled)";
      return;
    }
    await Promise.all([
      document.fonts.load(`400 16px "${family}"`),
      document.fonts.load(`600 16px "${family}"`),
    ]);
    const loaded = document.fonts.check(`400 16px "${family}"`);
    select.style.borderColor = loaded ? "#999" : "#d00";
    select.title = `${family}: ${loaded ? "loaded" : "not loaded — check the network tab for fonts.gstatic.com"}`;
  }

  function mount() {
    ensureStylesheets();
    let picker = document.querySelector<HTMLSelectElement>(".font-prototype-picker");
    if (!picker) {
      const select = document.createElement("select");
      select.className = "font-prototype-picker";
      select.style.cssText =
        "position:fixed;right:1rem;bottom:1rem;z-index:2147483647;padding:.4rem .5rem;" +
        "font:500 12px/1.4 system-ui;color:black;background:white;border:1px solid #999;" +
        "border-radius:.4rem;box-shadow:0 4px 16px #0003";
      for (const label of [current, ...Object.keys(candidates)]) {
        const option = document.createElement("option");
        option.value = label;
        option.textContent = label;
        select.append(option);
      }
      select.addEventListener("change", () => {
        localStorage.setItem(storageKey, select.value);
        apply(select.value);
        void verify(select.value, select);
      });
      document.body.append(select);
      picker = select;
    }
    const saved = localStorage.getItem(storageKey) ?? current;
    picker.value = saved in candidates || saved === current ? saved : current;
    apply(picker.value);
    void verify(picker.value, picker);
  }

  // Re-mount after ClientRouter swaps so the picker survives learning routes.
  document.addEventListener("astro:page-load", mount);
  mount();
}
