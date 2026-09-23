import { Client } from "pg";
import { z } from "zod";

import { err, ok, type Result } from "./domain/result.ts";

const connectionTimeoutMilliseconds = 10_000;
const statementTimeoutMilliseconds = 30_000;

const databaseUrlSchema = z
  .string()
  .trim()
  .pipe(
    z.url().refine((value) => /^postgres(?:ql)?:\/\//iu.test(value), {
      error: "Expected a PostgreSQL connection URL.",
    }),
  );

/** The publisher intentionally ignores ambient administrator connection variables. */
export function publisherDatabaseUrl(
  environment: Readonly<Record<string, string | undefined>>,
): Result<string, string> {
  const parsed = databaseUrlSchema.safeParse(environment["AINIGMA_DATABASE_URL"]);
  if (!parsed.success) {
    return err("Set AINIGMA_DATABASE_URL to the publisher PostgreSQL connection.");
  }
  return ok(parsed.data);
}

export function publisherDatabaseClient(connectionString: string): Client {
  return new Client({
    connectionString,
    application_name: "ainigma-publisher",
    connectionTimeoutMillis: connectionTimeoutMilliseconds,
    statement_timeout: statementTimeoutMilliseconds,
  });
}

export function postgresFailure(error: unknown): {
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
