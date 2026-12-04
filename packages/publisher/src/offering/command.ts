import { exitCode, renderLine, type CliIo } from "../cli-library.ts";
import type {
  OfferingCreateCommand,
  OfferingCreateFailureCode,
} from "../domain/offering-create.ts";
import type { OfferingBootstrapFailureCode, OfferingBootstrapOutcome } from "./bootstrap.ts";
import {
  offeringDatabaseUrl,
  postgresOfferingDatabase,
  type OfferingDatabase,
} from "./database.ts";

export type OfferingCommandContext = Readonly<{
  readonly io: CliIo;
  readonly environment: Readonly<Record<string, string | undefined>>;
  /** Injected by tests; production resolves a PostgreSQL client from the environment. */
  readonly database: OfferingDatabase | undefined;
}>;

type OfferingFailureCode = OfferingCreateFailureCode | OfferingBootstrapFailureCode;

/**
 * Every expected failure of this command owns its exit code, so the mapping is
 * complete at compile time and a new code cannot silently default.
 */
const exitCodeByFailureCode = {
  "offering.request.invalid": exitCode.usage,
  "offering.time_window.invalid": exitCode.usage,
  "offering.database.not_configured": exitCode.usage,
  "offering.database.unreachable": exitCode.failure,
  "offering.database.denied": exitCode.failure,
  "offering.database.rejected": exitCode.failure,
  "offering.owner.unknown": exitCode.failure,
  "offering.track.unknown": exitCode.failure,
  "offering.owner.missing": exitCode.failure,
  "offering.owner.conflict": exitCode.failure,
  "offering.membership_verification.conflict": exitCode.failure,
  "offering.external.configuration_conflict": exitCode.failure,
} as const satisfies Record<OfferingFailureCode, number>;

/**
 * Reports only state the idempotent database contract guarantees. On a retry,
 * mutable fields such as code, status, and dates remain as previously stored;
 * echoing newly requested values would falsely claim that they were applied.
 * The release pointer is omitted because a replay may resolve an offering that
 * has advanced since its initial registration.
 */
export function offeringBootstrapReport(
  outcome: OfferingBootstrapOutcome,
  command: Extract<OfferingCreateCommand, { kind: "offering.create" }>,
): Readonly<Record<string, unknown>> {
  const { request } = command;
  return {
    offering_key: request.offeringKey,
    track_key: request.trackKey,
    offering_id: outcome.offeringId,
  };
}

export async function runOfferingCommand(
  command: OfferingCreateCommand,
  context: OfferingCommandContext,
): Promise<number> {
  const { io } = context;

  if (command.kind === "offering.create.invalid") {
    renderLine(io.err, command.failure.message);
    return exitCodeByFailureCode[command.failure.code];
  }

  let database = context.database;
  if (database === undefined) {
    const url = offeringDatabaseUrl(context.environment);
    if (!url.ok) {
      renderLine(io.err, url.error.message);
      return exitCodeByFailureCode[url.error.code];
    }
    database = postgresOfferingDatabase(url.value);
  }

  const outcome = await database(command.request);
  if (!outcome.ok) {
    renderLine(io.err, outcome.error.message);
    return exitCodeByFailureCode[outcome.error.code];
  }

  renderLine(io.out, JSON.stringify(offeringBootstrapReport(outcome.value, command), null, 2));
  renderLine(
    io.err,
    `Re-running this command is a no-op. Enrollment mode remains approval_required until you set it: ainigma-offering-admin mode set --track ${command.request.trackKey} --offering ${command.request.offeringKey} --mode <approval_required|allowlist_auto|closed>`,
  );
  return exitCode.success;
}
