import type { components, createRangeClient } from "@ainigma/range-client";
import { details, element, message, required } from "./dom.ts";
import { count, limitTime, localDateTime, timestamp } from "./format.ts";
import { ingressDescription } from "./ingress.ts";
import { declaredTaskLimits } from "./evaluation-resource-limits.ts";
import { apiError, type Read } from "./operations.ts";

type Client = ReturnType<typeof createRangeClient>;
type Release = components["schemas"]["ReleaseRevision"];

export function releaseOverview(current: Release) {
  const updated = [];
  const added = [];
  const unchanged = [];
  for (const task of current.tasks) {
    if (!current.previous_release_id || task.version === task.previous_version)
      unchanged.push(task);
    else if (task.previous_version === null) added.push(task);
    else updated.push(task);
  }
  const total = current.tasks.length;
  const summary = [count(total) + (total === 1 ? " challenge" : " challenges")];
  if (current.previous_release_id) {
    if (updated.length) summary.push(count(updated.length) + " updated");
    if (added.length) summary.push(count(added.length) + " added");
    if (current.removed.length) summary.push(count(current.removed.length) + " removed");
    if (unchanged.length) summary.push(count(unchanged.length) + " unchanged");
  }
  return { updated, added, unchanged, summary: summary.join(" · ") };
}

export function releaseLabel(release: Release, latest = false) {
  const total = release.tasks.length;
  const challenges = `${count(total)} ${total === 1 ? "challenge" : "challenges"}`;
  const published = localDateTime.format(new Date(release.published_at));
  return `${latest ? "Latest · " : ""}${release.track_key} · ${published} · ${challenges}`;
}

export function setupHistory(api: Client, read: Read) {
  const inventory = element("release-inventory");
  const release = required("history-release", HTMLSelectElement);
  const rows = required("release-tasks", HTMLTableSectionElement);
  const standings = required("history-standings", HTMLAnchorElement);
  const latest = required("latest-releases", HTMLButtonElement);
  const older = required("older-releases", HTMLButtonElement);
  let releases: Release[] = [];
  let loading: AbortController | undefined;

  function clear() {
    loading?.abort();
    loading = undefined;
    releases = [];
    inventory.hidden = true;
    standings.removeAttribute("href");
    for (const node of [release, rows]) node.replaceChildren();
    for (const id of ["version-summary", "release-limits", "history-message"])
      element(id).replaceChildren();
    latest.hidden = older.hidden = true;
  }

  function showRelease() {
    const current = releases.find((entry) => entry.release_id === release.value);
    rows.replaceChildren();
    if (!current) return;
    const { updated, added, unchanged, summary } = releaseOverview(current);
    element("version-summary").textContent = summary;
    element("version-heading").textContent = current.previous_release_id
      ? "Version change"
      : "Version";

    function taskRow(
      key: string,
      version: string,
      points: string,
      change: string,
      task?: Release["tasks"][number],
    ) {
      const row = rows.insertRow();
      row.dataset["change"] = change;
      const name = document.createElement("th");
      name.scope = "row";
      name.textContent = key;
      row.append(name);
      const revision = row.insertCell();
      revision.textContent = version;
      if (task) {
        const ingress = document.createElement("p");
        ingress.className = "hint";
        ingress.textContent = ["Ingress · " + ingressDescription(task), declaredTaskLimits(task)]
          .filter(Boolean)
          .join(". ");
        revision.append(ingress);
      }
      row.insertCell().textContent = points;
    }

    for (const task of updated)
      taskRow(
        task.task_key,
        task.previous_version + " → " + task.version,
        count(task.points),
        "updated",
        task,
      );
    for (const task of added)
      taskRow(task.task_key, task.version + " · Added", count(task.points), "added", task);
    for (const key of current.removed) taskRow(key, "Removed", "—", "removed");
    for (const task of unchanged)
      taskRow(task.task_key, task.version, count(task.points), "unchanged", task);
    element("release-limits").textContent =
      "Run limit " +
      limitTime(current.duration_seconds) +
      " · Ticket up to " +
      limitTime(current.ticket_ttl_seconds);
    standings.href = `#standings/${current.release_id}`;
    inventory.hidden = false;
  }

  async function load({
    after,
    selectedRelease,
  }: { after?: string; selectedRelease?: string } = {}) {
    clear();
    const controller = new AbortController();
    loading = controller;
    message("history-message", "Loading releases…");
    try {
      const reply = await read(
        (proof) => api.GET("/v1/releases", { ...proof, params: { query: after ? { after } : {} } }),
        controller.signal,
      );
      if (!reply || controller.signal.aborted) return;
      if (!reply.data) {
        latest.hidden = false;
        message("history-message", apiError(reply, "No release is available."), "error");
        return;
      }
      releases = reply.data.releases;
      latest.hidden = !after;
      const next = reply.data.next_after;
      older.hidden = !next;
      older.onclick = () => {
        if (next) void load({ after: next });
      };
      if (!releases.length) {
        message("history-message", "No published releases are visible.");
        return;
      }
      for (const [index, entry] of releases.entries())
        release.add(new Option(releaseLabel(entry, !after && index === 0), entry.release_id));
      if (selectedRelease && releases.some((entry) => entry.release_id === selectedRelease))
        release.value = selectedRelease;
      showRelease();
      message("history-message", "");
    } catch {
      if (!controller.signal.aborted) {
        latest.hidden = false;
        message("history-message", "Release history is unavailable.", "error");
      }
    } finally {
      if (loading === controller) loading = undefined;
    }
  }

  release.addEventListener("change", showRelease);
  latest.addEventListener("click", () => void load());
  return { load, clear };
}

export function setupEvidence(api: Client, read: Read) {
  const list = element("run-observations");
  const older = required("older-evidence", HTMLButtonElement);
  let loading: AbortController | undefined;
  function clear() {
    loading?.abort();
    list.replaceChildren();
    older.hidden = true;
    message("evidence-message", "");
  }
  async function load(run_id: string, before?: number) {
    clear();
    const controller = new AbortController();
    loading = controller;
    message("evidence-message", "Loading measurements…");
    try {
      const response = await read(
        (proof) =>
          api.GET("/v1/runs/{run_id}/evidence", {
            ...proof,
            params: { path: { run_id }, query: before ? { before } : {} },
          }),
        controller.signal,
      );
      if (!response || controller.signal.aborted) return;
      if (!response.data) {
        message("evidence-message", apiError(response, "No history available."), "error");
        return;
      }
      const { observations, next_before } = response.data;
      for (const { snapshot, received_at, attempts } of observations) {
        const item = document.createElement("li");
        const panel = document.createElement("details");
        const title = document.createElement("summary");
        title.textContent =
          "Snapshot " +
          snapshot.sequence +
          " · " +
          timestamp(snapshot.captured_at) +
          " · Attempts " +
          attempts.length;
        const values = document.createElement("dl");
        values.append(
          ...details([
            ["Received", timestamp(received_at)],
            ["Input tokens", count(snapshot.input_tokens)],
            ["Output tokens", count(snapshot.output_tokens)],
            ["Cache reads", count(snapshot.cache_read_tokens)],
            ["Cache writes", count(snapshot.cache_write_tokens)],
            ["Reasoning tokens", count(snapshot.reasoning_tokens)],
            ["Tool calls", count(snapshot.tool_calls)],
          ]),
        );
        panel.append(title, values);
        for (const attempt of attempts) {
          const row = document.createElement("p");
          row.textContent = [
            timestamp(attempt.submitted_at),
            attempt.stage_key,
            attempt.verdict.replaceAll("_", " "),
            attempt.points + " points",
            attempt.submission_id,
          ].join(" · ");
          panel.append(row);
        }
        item.append(panel);
        list.append(item);
      }
      older.hidden = !next_before;
      older.onclick = () => {
        if (next_before) void load(run_id, next_before);
      };
      message("evidence-message", observations.length ? "" : "No measurements recorded.");
    } catch {
      if (!controller.signal.aborted)
        message("evidence-message", "Measurements unavailable. Refresh the run to retry.", "error");
    }
  }
  return { clear, load };
}
