/**
 * Give an authored course file one canonical identity everywhere it is used.
 * Directory index files identify their directory; other files identify their
 * extension-free path.
 */
export function canonicalCourseEntryId(value: string): string {
  return value
    .replaceAll("\\", "/")
    .replace(/^\/+|\/+$/g, "")
    .replace(/\.(?:md|mdx)$/, "")
    .replace(/(?:^|\/)index$/, "")
    .replace(/\/$/, "");
}
