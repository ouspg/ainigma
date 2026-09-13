export function courseEntryIdCandidates(id: string): string[] {
  const normalizedId = id.replace(/^\/+|\/+$/g, "");
  if (!normalizedId || normalizedId.endsWith("/index")) return [normalizedId];
  return [normalizedId, `${normalizedId}/index`];
}
