import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { listAvailableCourseOfferings, type AvailableCourseOffering } from "./course-access";
import { requestHasSupabaseAuthCookie } from "../auth/viewer";

const PUBLIC_COURSE_CATALOG_CACHE_TTL_MS = 30_000;

interface CacheEntry {
  expiresAt: number;
  offerings: AvailableCourseOffering[];
}

interface LoadPublicCourseCatalogOptions {
  now?: () => number;
  ttlMs?: number;
}

let cacheEntry: CacheEntry | null = null;
let pendingLoad: Promise<AvailableCourseOffering[]> | null = null;

function cloneOfferings(offerings: readonly AvailableCourseOffering[]): AvailableCourseOffering[] {
  return offerings.map((offering) => ({ ...offering }));
}

export function shouldUsePublicCourseCatalogCache(
  request: Request,
  userId: string | undefined,
): boolean {
  return !userId && !requestHasSupabaseAuthCookie(request);
}

export function loadCourseCatalogForRequest(
  supabase: SupabaseClient<Database>,
  request: Request,
  userId: string | undefined,
): Promise<AvailableCourseOffering[]> {
  return shouldUsePublicCourseCatalogCache(request, userId)
    ? loadPublicCourseCatalog(supabase)
    : listAvailableCourseOfferings(supabase);
}

/**
 * Caches only the public course catalog returned for anonymous route rendering.
 * The catalog contains no participant-specific membership, profile, or access-request state.
 */
export async function loadPublicCourseCatalog(
  supabase: SupabaseClient<Database>,
  options: LoadPublicCourseCatalogOptions = {},
): Promise<AvailableCourseOffering[]> {
  const now = options.now ?? Date.now;
  const ttlMs = options.ttlMs ?? PUBLIC_COURSE_CATALOG_CACHE_TTL_MS;
  const timestamp = now();

  if (cacheEntry && cacheEntry.expiresAt > timestamp) {
    return cloneOfferings(cacheEntry.offerings);
  }

  pendingLoad ??= listAvailableCourseOfferings(supabase)
    .then((offerings) => {
      cacheEntry = { expiresAt: now() + ttlMs, offerings };
      return offerings;
    })
    .finally(() => {
      pendingLoad = null;
    });

  return cloneOfferings(await pendingLoad);
}

export function clearPublicCourseCatalogCacheForTests(): void {
  cacheEntry = null;
  pendingLoad = null;
}
