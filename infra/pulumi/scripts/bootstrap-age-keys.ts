import { randomUUID } from "node:crypto";
import * as fs from "node:fs";
import { execFileSync } from "node:child_process";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { parseArgs } from "node:util";
import * as paths from "../src/project-paths.ts";

const usage = "Usage: age-keys:bootstrap <deployment> [key-root] [--apply-paths]";
const hosts = ["ainigma-data", "ainigma-front", "ainigma-worker"] as const;
type Host = (typeof hosts)[number];
type RecipientAnchor = "ainigma-data" | "ainigma-recover";
type Deployment = string & { readonly __brand: "Deployment" };
type Recipient = string & { readonly __brand: "Recipient" };
const fail = (message: string): never => {
  throw new Error(message);
};
function deployment(value: string | undefined): Deployment {
  if (value !== "staging" && value !== "production")
    fail("deployment must be staging or production");
  return value as Deployment;
}
function recipient(value: string, source: string): Recipient {
  const result = value.trim();
  if (!/^age1[0-9a-z]+$/.test(result)) fail(`invalid age recipient from ${source}`);
  return result as Recipient;
}
function run(command: string, args: string[]): string {
  return execFileSync(command, args, {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "inherit"],
    timeout: 30_000,
  });
}
function inside(parent: string, path: string): boolean {
  const part = relative(parent, path);
  return part === "" || (part !== ".." && !part.startsWith(`..${sep}`) && !isAbsolute(part));
}

const shellQuote = (value: string): string => `'${value.replaceAll("'", "'\\''")}'`;
function writeIfUnchanged(path: string, contents: string, mode: number): void {
  if (fs.existsSync(path)) {
    if (!fs.lstatSync(path).isFile()) fail(`${path} is not a regular file`);
    if (fs.readFileSync(path, "utf8").replace(/\n$/, "") !== contents)
      fail(`${path} contains different material; use a new deployment directory`);
  } else {
    fs.writeFileSync(path, `${contents}\n`, { flag: "wx", mode });
  }
  fs.chmodSync(path, mode);
}
function sshAlias(deployment: Deployment, host: Host): string {
  const environment = deployment === "production" ? "prod" : "staging";
  return host.replace("ainigma-", `ainigma-${environment}-`);
}

function hostKeys(
  host: Host,
  alias: string,
  directory: string,
  temporary: string,
): Recipient {
  const response = run("ssh", [
    "-o",
    "IgnoreUnknown=UseKeychain",
    "-o",
    "StrictHostKeyChecking=accept-new",
    alias,
    "cat /etc/ssh/ssh_host_ed25519_key.pub",
  ]);
  const publicKey = response.trim();
  if (
    publicKey.split(/\r?\n/).length !== 1 ||
    !/^ssh-ed25519\s+[A-Za-z0-9+/]+={0,3}(?:\s+.*)?$/.test(publicKey)
  )
    fail(`${alias} returned an invalid SSH ed25519 public key`);
  const publicKeyFile = join(directory, `${host}.ssh-host-ed25519.pub`);
  const recipientFile = join(directory, `${host}.age-recipient`);
  const temporaryKey = join(temporary, basename(publicKeyFile));
  fs.writeFileSync(temporaryKey, `${publicKey}\n`, { mode: 0o600 });
  const ageRecipient = recipient(run("ssh-to-age", ["-i", temporaryKey]), host);
  writeIfUnchanged(publicKeyFile, publicKey, 0o644);
  writeIfUnchanged(recipientFile, ageRecipient, 0o644);
  return ageRecipient;
}
function replaceRecipient(contents: string, anchor: RecipientAnchor, value: Recipient): string {
  const pattern = new RegExp(`^([ \\t]*-[ \\t]*&${anchor}[ \\t]+)age1[0-9a-z]+([ \\t]*)$`, "gm");
  if ([...contents.matchAll(pattern)].length !== 1) fail(`expected one &${anchor} recipient`);
  return contents.replace(
    pattern,
    (_line, before: string, after: string) => `${before}${value}${after}`,
  );
}
function saveWithBackup(path: string, updated: string): void {
  const mode = fs.statSync(path).mode & 0o777;
  const temporary = join(dirname(path), `.${basename(path)}.${randomUUID()}`);
  fs.copyFileSync(path, `${path}.bak`);
  try {
    fs.writeFileSync(temporary, updated, { flag: "wx", mode });
    fs.renameSync(temporary, path);
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}
function main(): void {
  const args = process.argv.slice(2);
  if (args.length === 1 && ["--help", "-h"].includes(args[0] ?? "")) {
    process.stdout.write(`${usage}\n`);
    return;
  }
  const { positionals, values } = parseArgs({
    args,
    options: { "apply-paths": { type: "boolean" } },
    allowPositionals: true,
    strict: true,
  });
  if (positionals.length < 1 || positionals.length > 2) fail(usage);
  const name = deployment(positionals[0]);
  if (name === "production" && values["apply-paths"])
    fail("--apply-paths currently updates staging-only SOPS and NixOS files");
  const config = process.env["XDG_CONFIG_HOME"] || join(homedir(), ".config");
  const keyRoot = resolve(positionals[1] ?? join(config, "sops", "age", "ainigma"));
  const repo = fs.realpathSync(paths.repositoryDirectory);
  if (inside(repo, keyRoot)) fail(`key directory must be outside the repository: ${keyRoot}`);
  const directoryInput = join(keyRoot, name);
  fs.mkdirSync(directoryInput, { recursive: true, mode: 0o700 });
  const directory = fs.realpathSync(directoryInput);
  if (inside(repo, directory)) fail(`key directory must be outside the repository: ${directory}`);
  fs.chmodSync(keyRoot, 0o700);
  fs.chmodSync(directoryInput, 0o700);

  const oldUmask = process.umask(0o077);
  const temporary = fs.mkdtempSync(join(tmpdir(), "ainigma-age-"));
  try {
    const keyFile = join(directory, "ainigma-recover.txt");
    const recipientFile = join(directory, "ainigma-recover.age-recipient");
    if (fs.existsSync(keyFile)) {
      if (!fs.lstatSync(keyFile).isFile()) fail(`${keyFile} is not a regular file`);
      fs.chmodSync(keyFile, 0o600);
    } else {
      if (fs.existsSync(recipientFile)) fail(`${recipientFile} exists without its private key`);
      const generated = join(temporary, "ainigma-recover.txt");
      run("age-keygen", ["-o", generated]);
      writeIfUnchanged(keyFile, fs.readFileSync(generated, "utf8").replace(/\n$/, ""), 0o600);
    }
    const recovery = recipient(run("age-keygen", ["-y", keyFile]), keyFile);
    writeIfUnchanged(recipientFile, recovery, 0o644);
    const exports: Record<string, string> = {
      AINIGMA_DEPLOYMENT: name,
      AINIGMA_AGE_KEY_DIR: directory,
      SOPS_CONFIG: join(
        paths.infrastructureDirectory,
        name === "staging" ? ".sops.yaml" : `.sops.${name}.yaml`,
      ),
      SOPS_AGE_KEY_FILE: keyFile,
      AINIGMA_RECOVER_AGE_KEY_FILE: keyFile,
      AINIGMA_RECOVER_AGE_RECIPIENT_FILE: recipientFile,
      AINIGMA_RECOVER_AGE_RECIPIENT: recovery,
    };
    let dataRecipient: Recipient | undefined;
    for (const host of hosts) {
      const alias = sshAlias(name, host);
      const ageRecipient = hostKeys(host, alias, directory, temporary);
      const envHost = host.slice("ainigma-".length).replaceAll("-", "_").toUpperCase();
      exports[`AINIGMA_${envHost}_SSH_HOST_PUBLIC_KEY_FILE`] = join(
        directory,
        `${host}.ssh-host-ed25519.pub`,
      );
      exports[`AINIGMA_${envHost}_AGE_RECIPIENT_FILE`] = join(directory, `${host}.age-recipient`);
      exports[`AINIGMA_${envHost}_AGE_RECIPIENT`] = ageRecipient;
      if (host === "ainigma-data") dataRecipient = ageRecipient;
    }
    exports["AINIGMA_SUPABASE_SOPS_FILE"] = resolve(
      paths.pulumiDirectory,
      `../nix/supabase.${name}.env`,
    );
    exports["AINIGMA_WORKER_SOPS_FILE"] = resolve(
      paths.pulumiDirectory,
      `../nix/secrets/ainigma-${name}-worker.yaml`,
    );
    const environment =
      Object.entries(exports)
        .map(([key, value]) => `export ${key}=${shellQuote(value)}`)
        .join("\n") + "\n";
    const envFile = join(directory, "environment.sh");
    const envTemp = join(directory, `.environment.${randomUUID()}`);
    fs.writeFileSync(envTemp, environment, { flag: "wx", mode: 0o600 });
    fs.renameSync(envTemp, envFile);

    process.stdout.write(`Created ${directory}. Source ${shellQuote(envFile)} for exports.\n`);

    const sopsPath = join(paths.infrastructureDirectory, ".sops.yaml");
    const nixPath = resolve(paths.pulumiDirectory, "../nix/hosts/ainigma-data.nix");
    const workerName = `ainigma-${name}-worker`;
    const sopsOriginal = fs.readFileSync(sopsPath, "utf8");
    const nixOriginal = fs.readFileSync(nixPath, "utf8");
    const data = dataRecipient ?? fail("ainigma-data key was not collected");
    const sopsUpdated = replaceRecipient(
      replaceRecipient(sopsOriginal, "ainigma-data", data),
      "ainigma-recover",
      recovery,
    ).replaceAll("ainigma-test-worker", workerName);
    const nixUpdated = nixOriginal.replaceAll("ainigma-test-worker", workerName);
    process.stdout.write(
      `Review: recipients ${data} and ${recovery}; paths use ${workerName}.\n`,
    );
    if (values["apply-paths"]) {
      saveWithBackup(sopsPath, sopsUpdated);
      saveWithBackup(nixPath, nixUpdated);
      process.stdout.write("Applied policy/path updates; .bak files retained.\n");
    }
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
    process.umask(oldUmask);
  }
}
if (import.meta.main) {
  try {
    main();
  } catch (error) {
    process.stderr.write(`Error: ${error instanceof Error ? error.message : String(error)}\n`);
    process.exitCode = 1;
  }
}
