import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import type { Tables as PrivateTables } from "@ainigma/supabase-types/private";
import { courseOfferingKeySchema } from "./identifier-schemas";
import type { CourseOfferingKey, CourseRouteKey } from "./identifiers";
import { throwPublicRpcError } from "../supabase/rpc-error";
import { exhaustiveStringEnumSchema } from "../supabase/rpc-contract";

type CourseRepositoryRow = PrivateTables<{ schema: "private" }, "course_repository_provisioning">;
type RepositoryProvisioningState = CourseRepositoryRow["state"];
type RepositoryName = NonNullable<CourseRepositoryRow["repository_name"]>;
type RepositoryUrl = NonNullable<CourseRepositoryRow["external_repository_url"]>;
type RepositoryFailureCode = NonNullable<CourseRepositoryRow["last_error"]>;
type RepositoryRequestedAt = CourseRepositoryRow["created_at"];
type RepositoryUpdatedAt = CourseRepositoryRow["updated_at"];

const repositoryProvisioningStateSchema = exhaustiveStringEnumSchema<RepositoryProvisioningState>()(
  ["queued", "provisioning", "retry_wait", "ready", "blocked"],
);
const repositoryNameSchema: z.ZodType<RepositoryName> = z.string().min(1);
const repositoryUrlSchema: z.ZodType<RepositoryUrl> = z.string().url();
const repositoryFailureCodeSchema: z.ZodType<RepositoryFailureCode> = z.string().min(1);
const repositoryRequestedAtSchema: z.ZodType<RepositoryRequestedAt> = z.iso.datetime({
  offset: true,
});
const repositoryUpdatedAtSchema: z.ZodType<RepositoryUpdatedAt> = z.iso.datetime({
  offset: true,
});

const repositoryBase = {
  offering_key: courseOfferingKeySchema,
};
const repositoryTimestamps = {
  requested_at: repositoryRequestedAtSchema,
  updated_at: repositoryUpdatedAtSchema,
};

const courseRepositoryResponseSchema = z.discriminatedUnion("state", [
  z.object({ ...repositoryBase, state: z.literal("unavailable") }).strict(),
  z.object({ ...repositoryBase, state: z.literal("not_requested") }).strict(),
  z
    .object({
      ...repositoryBase,
      ...repositoryTimestamps,
      state: repositoryProvisioningStateSchema.extract(["queued"]),
      repository_name: repositoryNameSchema.optional(),
    })
    .strict(),
  z
    .object({
      ...repositoryBase,
      ...repositoryTimestamps,
      state: repositoryProvisioningStateSchema.extract(["provisioning"]),
      repository_name: repositoryNameSchema,
    })
    .strict(),
  z
    .object({
      ...repositoryBase,
      ...repositoryTimestamps,
      state: repositoryProvisioningStateSchema.extract(["retry_wait"]),
      repository_name: repositoryNameSchema,
      failure_code: repositoryFailureCodeSchema,
    })
    .strict(),
  z
    .object({
      ...repositoryBase,
      ...repositoryTimestamps,
      state: repositoryProvisioningStateSchema.extract(["ready"]),
      repository_name: repositoryNameSchema,
      repository_url: repositoryUrlSchema,
    })
    .strict(),
  z
    .object({
      ...repositoryBase,
      ...repositoryTimestamps,
      state: repositoryProvisioningStateSchema.extract(["blocked"]),
      repository_name: repositoryNameSchema.optional(),
      failure_code: repositoryFailureCodeSchema,
    })
    .strict(),
]);

export type CourseRepository =
  | { readonly offeringKey: CourseOfferingKey; readonly state: "unavailable" | "not_requested" }
  | {
      readonly offeringKey: CourseOfferingKey;
      readonly state: Exclude<RepositoryProvisioningState, "ready">;
      readonly repositoryName: CourseRepositoryRow["repository_name"];
      readonly failureCode: CourseRepositoryRow["last_error"];
      readonly requestedAt: RepositoryRequestedAt;
      readonly updatedAt: RepositoryUpdatedAt;
    }
  | {
      readonly offeringKey: CourseOfferingKey;
      readonly state: Extract<RepositoryProvisioningState, "ready">;
      readonly repositoryName: RepositoryName;
      readonly repositoryUrl: RepositoryUrl;
      readonly requestedAt: RepositoryRequestedAt;
      readonly updatedAt: RepositoryUpdatedAt;
    };

/** Page-only fallback; it is deliberately not part of the database lifecycle. */
export type CourseRepositoryPanelState = CourseRepository | { readonly state: "load_error" };

export function parseCourseRepository(data: unknown): CourseRepository {
  const repository = courseRepositoryResponseSchema.parse(data);
  switch (repository.state) {
    case "unavailable":
    case "not_requested":
      return { offeringKey: repository.offering_key, state: repository.state };
    case "ready":
      return {
        offeringKey: repository.offering_key,
        state: repository.state,
        repositoryName: repository.repository_name,
        repositoryUrl: repository.repository_url,
        requestedAt: repository.requested_at,
        updatedAt: repository.updated_at,
      };
    case "queued":
    case "provisioning":
    case "retry_wait":
    case "blocked":
      return {
        offeringKey: repository.offering_key,
        state: repository.state,
        repositoryName: repository.repository_name ?? null,
        failureCode: "failure_code" in repository ? repository.failure_code : null,
        requestedAt: repository.requested_at,
        updatedAt: repository.updated_at,
      };
  }
}

async function courseRepositoryRpc(
  supabase: SupabaseClient<Database>,
  operation: "get_my_course_repository" | "request_my_course_repository",
  courseRouteKey: CourseRouteKey,
): Promise<CourseRepository> {
  const { data, error } = await supabase.rpc(operation, { p_course_route_key: courseRouteKey });
  if (error) throwPublicRpcError("The course repository service is unavailable.", error);
  return parseCourseRepository(data);
}

export function loadMyCourseRepository(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
): Promise<CourseRepository> {
  return courseRepositoryRpc(supabase, "get_my_course_repository", courseRouteKey);
}

export function requestMyCourseRepository(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
): Promise<CourseRepository> {
  return courseRepositoryRpc(supabase, "request_my_course_repository", courseRouteKey);
}
