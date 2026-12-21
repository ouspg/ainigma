import type { components, createRangeClient } from "@ainigma/range-client";
import { controls, element, form, message, required } from "./dom.ts";
import { count, limitTime } from "./format.ts";
import { declaredTaskLimits } from "./evaluation-resource-limits.ts";
import { apiError, type Mutate, type Read } from "./operations.ts";

type Client = ReturnType<typeof createRangeClient>;
type Manifest = components["schemas"]["RegisteredManifest"];

function setOptions(select: HTMLSelectElement, prompt: string, options: HTMLOptionElement[]) {
  const previous = select.value;
  const placeholder = new Option(prompt, "");
  placeholder.disabled = true;
  select.replaceChildren(placeholder, ...options);
  select.value =
    options.find((option) => option.value === previous)?.value ??
    (options.length === 1 ? options[0]?.value : undefined) ??
    "";
  select.disabled = options.length === 0;
}

function revisionOption(manifest: Manifest) {
  const { source_revision, tasks, duration_seconds, manifest_digest } = manifest;
  const names = tasks.slice(0, 2).map((task) => `${task.key} ${task.version}`);
  const total = `${count(tasks.length)} ${tasks.length === 1 ? "challenge" : "challenges"}`;
  const option = new Option(
    `${names.join(", ")} · ${total} · ${limitTime(duration_seconds)}`,
    manifest_digest,
  );
  option.title = source_revision;
  return option;
}

export function setupReleaseBuilder(
  api: Client,
  read: Read,
  mutate: Mutate,
  published: (releaseId: string) => void,
) {
  const picker = form("publish");
  const fields = controls("publish");
  const track = required("release-catalog-track", HTMLSelectElement);
  const revision = required("release-catalog-revision", HTMLSelectElement);
  const challenges = element("release-challenges");
  const rows = required("release-catalog-tasks", HTMLTableSectionElement);
  const toggle = required("release-toggle-challenges", HTMLButtonElement);
  const submit = required("publish-release", HTMLButtonElement);
  const more = required("more-release-catalog", HTMLButtonElement);
  const result = element("publish-result");
  const standings = required("published-standings", HTMLAnchorElement);
  const manifests = new Map<string, Manifest>();
  let shown: Manifest | undefined;
  let boxes: HTMLInputElement[] = [];
  let cursor: string | undefined;
  let loading: AbortController | undefined;
  let busy = false;

  function setBusy(value: boolean) {
    busy = value;
    fields.disabled = value;
    more.setAttribute("aria-disabled", String(value || loading !== undefined));
  }

  function clearPublication() {
    result.hidden = true;
    standings.removeAttribute("href");
    message("publish-message", "");
  }

  function clear() {
    loading?.abort();
    loading = undefined;
    cursor = undefined;
    manifests.clear();
    shown = undefined;
    boxes = [];
    picker.hidden = challenges.hidden = more.hidden = true;
    for (const node of [track, revision, rows]) node.replaceChildren();
    message("release-catalog-message", "");
    clearPublication();
    setBusy(busy);
  }

  function showSelection() {
    const selected = boxes.filter((box) => box.checked);
    const points = shown?.tasks.reduce(
      (total, task, index) => total + (boxes[index]?.checked ? task.points : 0),
      0,
    );
    const allSelected = selected.length === boxes.length;
    toggle.textContent = allSelected ? "Clear selection" : "Select all";
    submit.disabled = selected.length === 0;
    message(
      "release-selection-summary",
      `${count(selected.length)} of ${count(boxes.length)} selected · ${count(points)} points`,
    );
  }

  function showChallenges() {
    const manifest = manifests.get(revision.value);
    if (manifest === shown) return;
    shown = manifest;
    clearPublication();
    rows.replaceChildren();
    challenges.hidden = !manifest;
    boxes =
      manifest?.tasks.map((task) => {
        const row = rows.insertRow();
        const name = document.createElement("th");
        name.scope = "row";
        const label = document.createElement("label");
        label.className = "checkbox";
        const checkbox = document.createElement("input");
        checkbox.type = "checkbox";
        checkbox.value = task.key;
        const title = document.createElement("span");
        title.textContent = task.key;
        if (task.alias && task.alias !== task.key) {
          const alias = document.createElement("span");
          alias.className = "hint";
          alias.textContent = task.alias;
          title.append(alias);
        }
        label.append(checkbox, title);
        name.append(label);
        row.append(name);
        const version = row.insertCell();
        version.textContent = task.version;
        const declaration = declaredTaskLimits(task);
        if (declaration) {
          const limits = document.createElement("p");
          limits.className = "hint";
          limits.textContent = declaration;
          version.append(limits);
        }
        row.insertCell().textContent = count(task.points);
        return checkbox;
      }) ?? [];
    if (!manifest) return;
    element("release-catalog-limits").textContent =
      `Run limit ${limitTime(manifest.duration_seconds)}`;
    showSelection();
  }

  function showRevisions() {
    const options = [...manifests.values()]
      .filter((entry) => entry.track_key === track.value)
      .map(revisionOption);
    const labels = new Map<string, number>();
    for (const option of options) labels.set(option.text, (labels.get(option.text) ?? 0) + 1);
    for (const option of options) {
      if ((labels.get(option.text) ?? 0) > 1) option.text += ` · ${option.title.slice(0, 12)}`;
    }
    setOptions(revision, track.value ? "Choose a revision" : "Choose a track first", options);
    showChallenges();
  }

  async function load() {
    if (loading) return;
    const controller = new AbortController();
    loading = controller;
    setBusy(busy);
    message("release-catalog-message", "Loading registered catalog revisions…");
    function showFailure(error: string) {
      message("release-catalog-message", error, "error");
      more.hidden = false;
      more.textContent = "Retry loading catalog";
    }
    try {
      const after = cursor;
      const reply = await read(
        (proof) =>
          api.GET("/v1/challenges", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        showFailure(apiError(reply, "No catalog revisions are available."));
        return;
      }
      for (const manifest of reply.data.manifests) {
        if (!manifests.has(manifest.manifest_digest))
          manifests.set(manifest.manifest_digest, manifest);
      }
      cursor = reply.data.next_after ?? undefined;
      more.hidden = cursor === undefined;
      more.textContent = "Load more catalog revisions";
      const trackKeys = [
        ...new Set([...manifests.values()].map((entry) => entry.track_key)),
      ].sort();
      setOptions(
        track,
        "Choose a track",
        trackKeys.map((key) => new Option(key, key)),
      );
      showRevisions();
      picker.hidden = manifests.size === 0;
      if (more.hidden && document.activeElement === more && !picker.hidden) track.focus();
      message(
        "release-catalog-message",
        manifests.size === 0
          ? "No registered catalog revisions are available."
          : after
            ? `${count(manifests.size)} catalog revisions loaded.`
            : "",
      );
    } catch {
      if (!controller.signal.aborted) showFailure("The registered catalog could not be loaded.");
    } finally {
      if (loading === controller) {
        loading = undefined;
        setBusy(busy);
      }
    }
  }

  track.addEventListener("change", showRevisions);
  revision.addEventListener("change", showChallenges);
  more.addEventListener("click", () => {
    if (!busy) void load();
  });
  rows.addEventListener("change", () => {
    clearPublication();
    showSelection();
  });
  toggle.addEventListener("click", () => {
    const check = boxes.some((box) => !box.checked);
    for (const box of boxes) box.checked = check;
    clearPublication();
    showSelection();
  });
  picker.addEventListener("submit", (event) => {
    event.preventDefault();
    const manifest = shown;
    const taskKeys = boxes.filter((box) => box.checked).map((box) => box.value);
    if (busy || !manifest || !taskKeys.length) return;
    clearPublication();
    const missing = "This catalog revision is no longer available for publication.";
    void mutate(
      "publish",
      (proof) =>
        api.POST("/v1/publish-selection", {
          ...proof,
          body: { manifest_digest: manifest.manifest_digest, task_keys: taskKeys },
        }),
      (data, current) => {
        if (!current) return;
        for (const box of boxes) box.checked = false;
        showSelection();
        standings.href = `#standings/${data.release_id}`;
        result.hidden = false;
        const length = data.tasks.length;
        message(
          "publish-message",
          `Release available with ${count(length)} pinned ${length === 1 ? "challenge" : "challenges"}.`,
          "success",
        );
        published(data.release_id);
      },
      missing,
      undefined,
      (failure, current) => {
        if (!current) return;
        if (
          !failure ||
          (failure.response.status >= 500 && !failure.response.headers.has("Retry-After"))
        ) {
          message(
            "publish-message",
            "Publication could not be confirmed. Retry with the same selection.",
            "error",
          );
        } else if (failure.response.status === 409) {
          message(
            "publish-message",
            "This selection conflicts with an existing release or its catalog registration. Review release history and choose a registered revision for any changed challenge.",
            "error",
          );
        } else {
          message("publish-message", apiError(failure, missing), "error");
        }
      },
    );
  });

  return { clear, load, setBusy };
}
