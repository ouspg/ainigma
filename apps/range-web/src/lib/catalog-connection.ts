export function isCatalogContinueUrl(value: string | null): value is string {
  if (!value) return false;
  const match = /^http:\/\/127\.0\.0\.1:([1-9][0-9]{0,4})\/connect\/[0-9a-f]{64}$/.exec(value);
  return match?.[0] === value && Number(match[1]) <= 65_535;
}
