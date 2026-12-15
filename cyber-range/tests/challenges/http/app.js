const receipt = document.getElementById("receipt");
const hide = document.getElementById("hide-receipt");

document.getElementById("reveal-receipt").addEventListener("click", async () => {
  const response = await fetch("/", { cache: "no-store", redirect: "error" });
  if (!response.ok) throw new Error("Fixture unavailable");
  const { answer } = await response.json();
  if (typeof answer !== "string" || !/^flag\{[0-9a-f]{64}\}$/.test(answer)) {
    throw new Error("Invalid fixture receipt");
  }
  receipt.textContent = answer;
  receipt.hidden = false;
  hide.hidden = false;
});

hide.addEventListener("click", () => {
  receipt.textContent = "";
  receipt.hidden = true;
  hide.hidden = true;
});
