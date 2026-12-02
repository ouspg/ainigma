import { z } from "zod";

/**
 * Canonical branded identities shared by every publisher surface.
 *
 * Each pair below is the one source of truth for that identity: the schema owns
 * the brand, so no hand-written assertion is needed and an invalid format can
 * never enter the domain. Brands are erased at runtime, so values crossing the
 * database wire are parsed again on return.
 *
 * These columns are also read by `apps/web/src/lib/learning/identifiers.ts`,
 * which currently defines parallel custom-`unique symbol` brands for the same
 * identities. `CONVENTIONS.md` forbids two brand mechanisms for one identity, so
 * that module must be consolidated onto these schemas.
 */

/** Mirrors the private.offering_key domain. */
export const offeringKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9-]{2,127}$/)
  .brand<"OfferingKey">();

export type OfferingKey = z.output<typeof offeringKeySchema>;

/** Mirrors the private.track_key domain. */
export const trackKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9-]{2,63}$/)
  .brand<"TrackKey">();

export type TrackKey = z.output<typeof trackKeySchema>;

/**
 * `public.offerings.id`. Kept distinct from the other UUID identities because
 * offering, profile, and Auth user ids are all interchangeable as plain strings.
 */
export const offeringIdSchema = z.string().guid().brand<"OfferingId">();

export type OfferingId = z.output<typeof offeringIdSchema>;

/** A Supabase Auth user id. The database resolves it to an application profile. */
export const authUserIdSchema = z.string().guid().brand<"AuthUserId">();

export type AuthUserId = z.output<typeof authUserIdSchema>;
