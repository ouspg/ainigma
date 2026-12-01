import { z } from "zod";
import type { QueryResultRow } from "pg";

import { courseOfferingIdSchema } from "../domain/course-identifiers.ts";
import type { OfferingCreateRequest } from "../domain/offering-create.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  postgresFailure,
  publisherDatabaseClient,
  publisherDatabaseUrl,
} from "../publisher-database.ts";
import {
  bootstrapParameters,
  bootstrapResultColumn,
  bootstrapStatement,
  describeBootstrapFailure,
  githubConfigurationParameters,
  githubConfigurationStatement,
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

type OfferingDatabaseClient = Readonly<{
  connect: () => Promise<unknown>;
  query: <Row extends QueryResultRow = QueryResultRow>(
    statement: string,
    parameters?: unknown[],
  ) => Promise<{ readonly rows: Row[] }>;
  end: () => Promise<void>;
}>;

type OfferingDatabaseClientFactory = (connectionString: string) => OfferingDatabaseClient;

export function offeringDatabaseUrl(
  environment: Readonly<Record<string, string | undefined>>,
): Result<string, OfferingBootstrapFailure> {
  const parsed = publisherDatabaseUrl(environment);
  if (!parsed.ok) {
    return err({
      code: "offering.database.not_configured",
      message: parsed.error,
    });
  }
  return ok(parsed.value);
}

/**
 * The row is untrusted too, so its only column is parsed and branded again. The
 * `satisfies` clause keeps the key tied to the statement's alias.
 */
const bootstrapRowSchema = z.strictObject({
  offering_id: courseOfferingIdSchema,
} satisfies Record<
  typeof bootstrapResultColumn,
  typeof courseOfferingIdSchema
>) satisfies z.ZodType<OfferingBootstrapRow>;

export function postgresOfferingDatabase(
  connectionString: string,
  clientFactory: OfferingDatabaseClientFactory = publisherDatabaseClient,
): OfferingDatabase {
  return async (request) => {
    const client = clientFactory(connectionString);
    try {
      await client.connect();
      await client.query("begin");
      if (request.githubCourseDefinitionConfiguration !== null) {
        await client.query(githubConfigurationStatement, [
          ...githubConfigurationParameters(
            request.courseDefinitionKey,
            request.githubCourseDefinitionConfiguration,
          ),
        ]);
      }
      // Spreading keeps the readonly parameter tuple without an assertion.
      const rows = await client.query<OfferingBootstrapRow>(bootstrapStatement, [
        ...bootstrapParameters(request),
      ]);
      const row = bootstrapRowSchema.safeParse(rows.rows[0]);
      if (!row.success) {
        await client.query("rollback");
        return err({
          code: "offering.database.rejected",
          message: "The database did not return an offering id.",
        });
      }
      await client.query("commit");
      return ok({ courseId: row.data.offering_id });
    } catch (error: unknown) {
      await client.query("rollback").catch(() => undefined);
      return err(describeBootstrapFailure(postgresFailure(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}
