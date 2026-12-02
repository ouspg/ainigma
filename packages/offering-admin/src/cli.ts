import { readFile } from "node:fs/promises";

import { command, flag, option } from "@optique/core/primitives";
import { message } from "@optique/core/message";
import { or, object } from "@optique/core/constructs";
import { map, multiple, nonEmpty, optional } from "@optique/core/modifiers";
import { defineProgram } from "@optique/core/program";
import { zod } from "@optique/zod";
import { z } from "zod";

import packageMetadata from "../package.json" with { type: "json" };
import {
  CliExit,
  defaultCliIo,
  exitCode,
  runCliProgram,
  type CliIo,
} from "@ainigma/publisher/cli-library";

import {
  accessRequestStatusSchema,
  allowlistImportAdapter,
  allowlistImportProviderSchema,
  allowlistIdentifierKindSchema,
  authorizationStatusSchema,
  createAuthenticatedSupabaseClientFromEnvironment,
  createOfferingOperations,
  decisionReasonSchema,
  enrollmentModeSchema,
  identifierValueSchema,
  importAllowlistJson,
  trackKeySchema,
  offeringKeySchema,
  requestIdSchema,
  OfferingOperationsError,
  type AccessRequestFilters,
  type AllowlistIdentifierKind,
  type AllowlistImportProvider,
  type EnrollmentMode,
  type OfferingOperations,
} from "./index.ts";

export type { CliIo } from "@ainigma/publisher/cli-library";

type RequestSelection =
  | { readonly kind: "all" }
  | { readonly kind: "selected"; readonly requestIds: readonly string[] };

type OfferingCommand =
  | {
      readonly kind: "mode.set";
      readonly offeringRouteKey: string;
      readonly enrollmentMode: EnrollmentMode;
    }
  | {
      readonly kind: "allowlist.add";
      readonly offeringRouteKey: string;
      readonly identifierKind: AllowlistIdentifierKind;
      readonly identifierValue: string;
    }
  | {
      readonly kind: "allowlist.import";
      readonly offeringRouteKey: string;
      readonly provider: AllowlistImportProvider;
      readonly path: string;
    }
  | {
      readonly kind: "requests.list";
      readonly offeringRouteKey: string;
      readonly filters?: AccessRequestFilters;
    }
  | {
      readonly kind: "requests.approve";
      readonly offeringRouteKey: string;
      readonly selection: RequestSelection;
    }
  | {
      readonly kind: "requests.reject";
      readonly offeringRouteKey: string;
      readonly selection: RequestSelection;
      readonly decisionReason?: string;
    };

const packageVersion = packageMetadata.version;
const placeholderRequestId = "00000000-0000-4000-8000-000000000000";

function definitionOption() {
  return option(
    "--definition",
    zod(trackKeySchema, { metavar: "KEY", placeholder: "software-hardware-security" }),
    { description: message`Target track key.` },
  );
}

function offeringOption() {
  return option(
    "--offering",
    zod(offeringKeySchema, { metavar: "KEY", placeholder: "autumn-2026" }),
    { description: message`Target offering key.` },
  );
}

function requestIdOption() {
  return option(
    "--request-id",
    zod(requestIdSchema, { metavar: "UUID", placeholder: placeholderRequestId }),
    { description: message`Select one access request; repeat for multiple requests.` },
  );
}

const modeSetParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    enrollmentMode: option(
      "--mode",
      zod(enrollmentModeSchema, {
        metavar: "MODE",
        placeholder: enrollmentModeSchema.parse("approval_required"),
      }),
      { description: message`Set the participant enrollment mode.` },
    ),
  }),
  ({ definitionKey, offeringKey, enrollmentMode }): OfferingCommand => ({
    kind: "mode.set",
    offeringRouteKey: `${definitionKey}-${offeringKey}`,
    enrollmentMode,
  }),
);

const allowlistAddParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    identifierKind: option(
      "--kind",
      zod(allowlistIdentifierKindSchema, {
        metavar: "KIND",
        placeholder: allowlistIdentifierKindSchema.parse("email"),
      }),
      { description: message`Allowlist identifier kind.` },
    ),
    identifierValue: option(
      "--value",
      zod(identifierValueSchema, { metavar: "VALUE", placeholder: "participant@example.test" }),
      { description: message`Allowlist identifier value.` },
    ),
  }),
  ({ definitionKey, offeringKey, identifierKind, identifierValue }): OfferingCommand => ({
    kind: "allowlist.add",
    offeringRouteKey: `${definitionKey}-${offeringKey}`,
    identifierKind,
    identifierValue,
  }),
);

const allowlistImportParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    provider: option(
      "--provider",
      zod(allowlistImportProviderSchema, {
        metavar: "PROVIDER",
        placeholder: allowlistImportProviderSchema.parse("github"),
      }),
      { description: message`Provider that produced the JSON input.` },
    ),
    path: option(
      "--file",
      zod(z.string().trim().min(1), { metavar: "PATH", placeholder: "members.json" }),
      { description: message`Read allowlist identifiers from a JSON file.` },
    ),
  }),
  ({ definitionKey, offeringKey, provider, path }): OfferingCommand => ({
    kind: "allowlist.import",
    offeringRouteKey: `${definitionKey}-${offeringKey}`,
    provider,
    path,
  }),
);

const allSelectionParser = map(
  nonEmpty(
    flag("--all", {
      description: message`Apply the request operation to every pending participant request.`,
    }),
  ),
  (): RequestSelection => ({ kind: "all" }),
);

const selectedSelectionParser = map(
  multiple(requestIdOption(), { min: 1 }),
  (requestIds): RequestSelection => ({ kind: "selected", requestIds }),
);

const requestSelectionParser = or(allSelectionParser, selectedSelectionParser);

const requestListParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    status: optional(
      option(
        "--status",
        zod(accessRequestStatusSchema, {
          metavar: "STATUS",
          placeholder: accessRequestStatusSchema.parse("pending"),
        }),
        { description: message`Filter by access-request status.` },
      ),
    ),
    authorization: optional(
      option(
        "--authorization",
        zod(authorizationStatusSchema, {
          metavar: "STATUS",
          placeholder: authorizationStatusSchema.parse("preauthorized"),
        }),
        { description: message`Filter by allowlist authorization status.` },
      ),
    ),
  }),
  ({ definitionKey, offeringKey, status, authorization }): OfferingCommand => {
    if (status === undefined && authorization === undefined) {
      return { kind: "requests.list", offeringRouteKey: `${definitionKey}-${offeringKey}` };
    }
    const filters: AccessRequestFilters = {
      ...(status === undefined ? {} : { status }),
      ...(authorization === undefined ? {} : { authorizationStatus: authorization }),
    };
    return { kind: "requests.list", offeringRouteKey: `${definitionKey}-${offeringKey}`, filters };
  },
);

const requestApproveParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    selection: requestSelectionParser,
  }),
  ({ definitionKey, offeringKey, selection }): OfferingCommand => ({
    kind: "requests.approve",
    offeringRouteKey: `${definitionKey}-${offeringKey}`,
    selection,
  }),
);

const requestRejectParser = map(
  object({
    definitionKey: definitionOption(),
    offeringKey: offeringOption(),
    selection: requestSelectionParser,
    decisionReason: optional(
      option(
        "--reason",
        zod(decisionReasonSchema, {
          metavar: "TEXT",
          placeholder: "Not eligible for this offering.",
        }),
        { description: message`Reason recorded for a rejection.` },
      ),
    ),
  }),
  ({ definitionKey, offeringKey, selection, decisionReason }): OfferingCommand => ({
    kind: "requests.reject",
    offeringRouteKey: `${definitionKey}-${offeringKey}`,
    selection,
    ...(decisionReason === undefined ? {} : { decisionReason }),
  }),
);

const parser = or(
  command(
    "mode",
    command("set", modeSetParser, { brief: message`Set participant enrollment mode.` }),
    {
      brief: message`Manage offering enrollment policy.`,
    },
  ),
  command(
    "requests",
    or(
      command("list", requestListParser, { brief: message`List participant access requests.` }),
      command("approve", requestApproveParser, { brief: message`Approve participant requests.` }),
      command("reject", requestRejectParser, { brief: message`Reject participant requests.` }),
    ),
    { brief: message`Review participant access requests.` },
  ),
  command(
    "allowlist",
    or(
      command("add", allowlistAddParser, { brief: message`Add a participant allowlist entry.` }),
      command("import", allowlistImportParser, {
        brief: message`Import external user IDs from provider JSON.`,
      }),
    ),
    { brief: message`Manage participant allowlist entries.` },
  ),
);

export const program = defineProgram({
  parser,
  metadata: {
    name: "ainigma-offering-admin",
    version: packageVersion,
    brief: message`Authenticated offering administration CLI.`,
    footer: message`Uses SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, and SUPABASE_ACCESS_TOKEN.`,
  },
});

function print(io: CliIo, value: unknown): void {
  io.out(`${JSON.stringify(value, null, 2)}\n`);
}

function requestIds(selection: RequestSelection): readonly string[] | undefined {
  return selection.kind === "all" ? undefined : selection.requestIds;
}

function assertNever(value: never): never {
  throw new Error("Unhandled offering command", { cause: value });
}

async function execute(
  commandValue: OfferingCommand,
  operations: OfferingOperations,
  readTextFile: (path: string) => Promise<string>,
): Promise<unknown> {
  switch (commandValue.kind) {
    case "mode.set":
      return {
        enrollment_mode: await operations.setEnrollmentMode(
          commandValue.offeringRouteKey,
          commandValue.enrollmentMode,
        ),
      };
    case "allowlist.add":
      return operations.addAllowlistEntry(
        commandValue.offeringRouteKey,
        commandValue.identifierKind,
        commandValue.identifierValue,
      );
    case "allowlist.import":
      return importAllowlistJson(
        operations,
        commandValue.offeringRouteKey,
        allowlistImportAdapter(commandValue.provider),
        await readTextFile(commandValue.path),
      );
    case "requests.list":
      return operations.listAccessRequests(commandValue.offeringRouteKey, commandValue.filters);
    case "requests.approve":
      return {
        approved: await operations.approveAccessRequests(
          commandValue.offeringRouteKey,
          requestIds(commandValue.selection),
        ),
      };
    case "requests.reject":
      return {
        rejected: await operations.rejectAccessRequests(
          commandValue.offeringRouteKey,
          requestIds(commandValue.selection),
          commandValue.decisionReason,
        ),
      };
    default:
      return assertNever(commandValue);
  }
}

export async function run(
  argv: readonly string[],
  io: CliIo = defaultCliIo,
  providedOperations?: OfferingOperations,
  environment: Readonly<Record<string, string | undefined>> = process.env,
  readTextFile: (path: string) => Promise<string> = (path) => readFile(path, "utf8"),
): Promise<number> {
  try {
    const commandValue = runCliProgram(program, argv, io, {
      colors: false,
      help: "both",
      version: packageVersion,
      completion: "both",
      errorExitCode: exitCode.usage,
      showChoices: true,
      showDefault: true,
      commandList: "top-level",
    });
    const operations =
      providedOperations ??
      createOfferingOperations(createAuthenticatedSupabaseClientFromEnvironment(environment));
    print(io, await execute(commandValue, operations, readTextFile));
    return exitCode.success;
  } catch (error: unknown) {
    if (error instanceof CliExit) return error.code;
    if (error instanceof OfferingOperationsError) {
      const code = error.code === undefined ? "" : `${error.code}: `;
      io.err(`${code}${error.message}\n`);
      return exitCode.failure;
    }
    const message = error instanceof Error ? error.message : "Offering operation failed.";
    io.err(`${message}\n`);
    return exitCode.failure;
  }
}
