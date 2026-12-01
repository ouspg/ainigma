// Applies the stored appearance before first paint. BaseLayout inlines this file
// verbatim and astro.config.mjs hashes the same file for the CSP, so it must stay
// static: per-build values arrive through the script element's data attribute.
(() => {
  const { cookieName, appearances, defaultAppearance, themes } = JSON.parse(
    document.currentScript.dataset.appearanceConfig,
  );

  const readAppearance = () => {
    const match = document.cookie.match(new RegExp(`(?:^|; )${cookieName}=([^;]*)`));
    const value = match ? decodeURIComponent(match[1] ?? "") : "";
    return Object.hasOwn(appearances, value) ? appearances[value] : defaultAppearance;
  };

  const applyAppearance = (root) => {
    const { appearanceTheme, colorMode } = readAppearance();
    root.dataset.appearanceTheme = appearanceTheme;
    root.dataset.astryxTheme = themes[appearanceTheme].astryxThemeName;
    if (colorMode === "system") {
      delete root.dataset.colorMode;
      root.removeAttribute("data-theme");
    } else {
      root.dataset.colorMode = colorMode;
      root.setAttribute("data-theme", colorMode);
    }
    const stylesheet = root.ownerDocument.querySelector("link[data-appearance-stylesheet]");
    const href = themes[appearanceTheme].stylesheet;
    if (stylesheet && stylesheet.getAttribute("href") !== href) {
      stylesheet.setAttribute("href", href);
    }
  };

  applyAppearance(document.documentElement);

  // ClientRouter swaps the server-rendered <html> attributes as well as the
  // page body. Apply the participant's preference to the incoming document so
  // its defaults never replace the active appearance for one frame.
  document.addEventListener("astro:before-swap", (event) => {
    applyAppearance(event.newDocument.documentElement);
  });
})();
