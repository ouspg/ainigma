const manifestMaxAgeMs = 15 * 60_000;
const allowedClockSkewMs = 60_000;
const pollIntervalMs = 60_000;
const requestTimeoutMs = 5_000;
const commitHash = /^[a-f0-9]{40}$/;

type VersionManifest = {
  deployed: string | null;
  latest: string;
  checkedAt: number;
};

export type RangeVersion = {
  commit: string | null;
  status: "current" | "outdated" | "unknown";
};

export function parseVersionManifest(value: unknown): VersionManifest | undefined {
  if (
    typeof value !== "object" ||
    value === null ||
    !("deployed" in value) ||
    !("latest" in value) ||
    !("checked_at" in value)
  )
    return undefined;
  const { deployed, latest, checked_at: checkedAtSeconds } = value;
  if (
    (deployed !== null && (typeof deployed !== "string" || !commitHash.test(deployed))) ||
    typeof latest !== "string" ||
    !commitHash.test(latest) ||
    typeof checkedAtSeconds !== "number" ||
    !Number.isSafeInteger(checkedAtSeconds * 1_000) ||
    !Number.isInteger(checkedAtSeconds) ||
    checkedAtSeconds <= 0
  )
    return undefined;
  return { deployed, latest, checkedAt: checkedAtSeconds * 1_000 };
}

export function rangeVersion(manifest: VersionManifest | undefined, now: number): RangeVersion {
  if (!manifest) return { commit: null, status: "unknown" };
  const { deployed, latest, checkedAt } = manifest;
  const age = now - checkedAt;
  if (!deployed || age < -allowedClockSkewMs || age >= manifestMaxAgeMs)
    return { commit: deployed, status: "unknown" };
  return { commit: deployed, status: deployed === latest ? "current" : "outdated" };
}

export function watchRangeVersion(signal: AbortSignal, show: (version: RangeVersion) => void) {
  if (signal.aborted) return;
  let manifest: VersionManifest | undefined;
  let timer: ReturnType<typeof setTimeout>;
  signal.addEventListener("abort", () => clearTimeout(timer), { once: true });

  async function refresh() {
    // Drop an expired comparison before waiting for a new observation.
    show(rangeVersion(manifest, Date.now()));
    try {
      const response = await fetch("/range-version.json", {
        cache: "no-store",
        credentials: "omit",
        mode: "same-origin",
        redirect: "error",
        signal: AbortSignal.any([signal, AbortSignal.timeout(requestTimeoutMs)]),
      });
      manifest = response.ok ? parseVersionManifest(await response.json()) : undefined;
    } catch {
      // The version file is optional in local installations and may be temporarily unavailable.
      manifest = undefined;
    }
    if (signal.aborted) return;
    const now = Date.now();
    show(rangeVersion(manifest, now));
    const remaining = manifest ? manifest.checkedAt + manifestMaxAgeMs - now : 0;
    timer = setTimeout(
      () => void refresh(),
      remaining > 0 ? Math.min(remaining, pollIntervalMs) : pollIntervalMs,
    );
  }

  void refresh();
}
