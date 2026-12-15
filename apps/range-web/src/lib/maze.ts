// Import with the console entry point so the production content policy can
// keep blocking inline scripts, including automatically inlined small bundles.

const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
const scenes = document.querySelectorAll<HTMLElement>("[data-maze]");
let paused = reduced.matches;
const visible = new Set<Element>();
function updateMotion() {
  for (const scene of scenes) {
    const board = scene.querySelector<SVGSVGElement>(".board")!;
    const button = scene.querySelector("button")!;
    if (paused || document.hidden || !visible.has(scene)) board.pauseAnimations();
    else board.unpauseAnimations();
    button.hidden = false;
    button.title = paused ? "Play animation" : "Pause animation";
    button.setAttribute("aria-label", button.title);
    button.classList.toggle("paused", paused);
  }
}
const visibility = new IntersectionObserver((entries) => {
  for (const entry of entries) {
    if (entry.isIntersecting) visible.add(entry.target);
    else visible.delete(entry.target);
  }
  updateMotion();
});
for (const scene of scenes) {
  visibility.observe(scene);
  scene.querySelector("button")!.addEventListener("click", () => {
    paused = !paused;
    updateMotion();
  });
}
reduced.addEventListener("change", () => {
  paused = reduced.matches;
  updateMotion();
});
document.addEventListener("visibilitychange", updateMotion);
updateMotion();
