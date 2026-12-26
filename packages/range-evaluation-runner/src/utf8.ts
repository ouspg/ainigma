export function utf8Prefix(value: string, byteLimit: number): string {
  if (byteLimit <= 0) return "";
  const bytes = Buffer.from(value, "utf8");
  if (bytes.length <= byteLimit) return value;
  let end = byteLimit;
  while (end > 0 && (bytes[end]! & 0xc0) === 0x80) end--;
  return bytes.subarray(0, end).toString("utf8");
}

export function truncateUtf8(value: string, byteLimit: number): string {
  if (Buffer.byteLength(value) <= byteLimit) return value;
  return utf8Prefix(value, byteLimit) + "…";
}

export function utf8Chunks(value: string, byteLimit = 32_000): string[] {
  if (!value) return [];
  const bytes = Buffer.from(value, "utf8");
  if (bytes.length <= byteLimit) return [value];
  const chunks: string[] = [];
  let start = 0;
  while (start < bytes.length) {
    let end = Math.min(start + byteLimit, bytes.length);
    if (end < bytes.length) {
      while (end > start && (bytes[end]! & 0xc0) === 0x80) end--;
      // Ensure forward progress if byteLimit is smaller than one UTF-8 character.
      if (end === start) {
        end = start + 1;
        while (end < bytes.length && (bytes[end]! & 0xc0) === 0x80) end++;
      }
    }
    chunks.push(bytes.subarray(start, end).toString("utf8"));
    start = end;
  }
  return chunks;
}

export function sanitizeTraceText(value: string): string {
  return value.includes("\0") ? value.replaceAll("\0", "\uFFFD") : value;
}
