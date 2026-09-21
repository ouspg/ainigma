import { Client } from "pg";
import { z } from "zod";

import { courseOfferingIdSchema } from "../domain/course-identifiers.ts";
import type { OfferingCreateRequest } from "../domain/offering-create.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  bootstrapParameters,
  bootstrapResultColumn,
  bootstrapStatement,
  describeBootstrapFailure,
  type OfferingBootstrapFailure,
  type OfferingBootstrapOutcome,
  type OfferingBootstrapRow,
} from "./bootstrap.ts";

/**
 * The publisher database boundary. The bootstrap RPC is not exposed through
 * PostgREST, so reaching it needs a direct PostgreSQL connection whose role
 * inherits `ainigma_publisher`.
 *
 * Expected failures are returned as values; the `pg` client's throwing API is
 * adapted here so callers never classify a rejection as a crash.
 */
export type OfferingDatabase = (
  request: OfferingCreateRequest,
) => Promise<Result<OfferingBootstrapOutcome, OfferingBootstrapFailure>>;

const connectionTimeoutMilliseconds = 10_000;
const statementTimeoutMilliseconds = 30_000;

/** Environment values are untrusted input, so the URL is parsed before use. */
const databaseUrlSchema = z
  .string()
  .trim()
  .pipe(
    z.url().refine((value) => /^postgres(?:ql)?:\/\//iu.test(value), {
      error: "Expected a PostgreSQL connection URL.",
    }),
  );

export function offeringDatabaseUrl(
  environment: Readonly<Record<string, string | undefined>>,
): Result<string, OfferingBootstrapFailure> {
  const parsed = databaseUrlSchema.safeParse(environment["AINIGMA_DATABASE_URL"]);
  if (!parsed.success) {
    return err({
      code: "offering.database.not_configured",
      message: "Set AINIGMA_DATABASE_URL to the publisher PostgreSQL connection.",
    });
  }
  return ok(parsed.data);
}

/**
 * The row is untrusted too, so its only column is parsed and branded again. The
 * `satisfies` clause keeps the key tied to the statement's alias.
 */
const bootstrapRowSchema = z.strictObject({
  course_id: courseOfferingIdSchema,
} satisfies Record<
  typeof bootstrapResultColumn,
  typeof courseOfferingIdSchema
>) satisfies z.ZodType<OfferingBootstrapRow>;

export function postgresOfferingDatabase(connectionString: string): OfferingDatabase {
  return async (request) => {
    const client = new Client({
      connectionString,
      application_name: "ainigma-publisher",
      connectionTimeoutMillis: connectionTimeoutMilliseconds,
      statement_timeout: statementTimeoutMilliseconds,
    });
    try {
      await client.connect();
      // Spreading keeps the readonly parameter tuple without an assertion.
      const rows = await client.query<OfferingBootstrapRow>(bootstrapStatement, [
        ...bootstrapParameters(request),
      ]);
      const row = bootstrapRowSchema.safeParse(rows.rows[0]);
      if (!row.success) {
        return err({
          code: "offering.database.rejected",
          message: "The database did not return an offering id.",
        });
      }
      return ok({ courseId: row.data.course_id });
    } catch (error: unknown) {
      return err(describeBootstrapFailure(failureOf(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}

function failureOf(error: unknown): {
  readonly code?: string | undefined;
  readonly message: string;
} {
  if (typeof error === "object" && error !== null) {
    const candidate = error as Record<string, unknown>;
    const message = candidate["message"];
    if (typeof message === "string") {
      const code = candidate["code"];
      return { message, ...(typeof code === "string" ? { code } : {}) };
    }
  }
  return { message: error instanceof Error ? error.message : "Database request failed." };
}
