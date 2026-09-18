const supabaseResponseHeaderNames = ["Cache-Control", "Expires", "Pragma"] as const;

export function recordSupabaseResponseHeaders(
  target: Headers,
  supplied: Record<string, string>,
): void {
  const headers = new Headers(supplied);
  for (const name of supabaseResponseHeaderNames) {
    const value = headers.get(name);
    if (value !== null) target.set(name, value);
  }
}

/** Merge documented Supabase cache-safety headers without weakening an existing no-store policy. */
export function applySupabaseResponseHeaders(response: Response, pending: Headers): Response {
  for (const name of supabaseResponseHeaderNames) {
    const value = pending.get(name);
    if (value === null) continue;
    if (
      name === "Cache-Control" &&
      response.headers.get(name)?.toLowerCase().includes("no-store")
    ) {
      continue;
    }
    response.headers.set(name, value);
  }
  return response;
}
