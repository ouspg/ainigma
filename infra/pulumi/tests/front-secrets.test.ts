import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import test from "node:test";
import {
  createFrontBasicAuth,
  syncFrontBasicAuthSecret,
  validateFrontBasicAuthSecret,
} from "../src/front-secrets.ts";
import { testWorkspace } from "./workspace.ts";

const htpasswd =
  "tester:$2y$05$wJYp/zxOPUpuG4RWvSph.eMT/VQVnVG81GaZMWgVk9EGRBnbqYqzO";

void test("front Basic Auth outputs reject unsafe values", () => {
  assert.deepEqual(
    validateFrontBasicAuthSecret({ environment: "staging", htpasswd }),
    { environment: "staging", htpasswd },
  );
  for (const value of [
    null,
    { environment: "dev", htpasswd },
    { environment: "staging", htpasswd: "tester:plaintext" },
  ])
    assert.throws(() => validateFrontBasicAuthSecret(value), /frontBasicAuth/);
  assert.throws(
    () => createFrontBasicAuth("staging", "bad user", 1),
    /username/,
  );
  assert.throws(
    () => createFrontBasicAuth("staging", "tester", 0),
    /passwordVersion/,
  );
});

void test(
  "front password and bcrypt hash persist until explicit rotation",
  {
    skip: process.env["PULUMI_INTEGRATION_TESTS"] !== "1",
    timeout: 120_000,
  },
  async (t) => {
    const workspace = testWorkspace(t);
    let passwordVersion = 1;
    const stack = await workspace.createStack("front-auth", async () => {
      const auth = createFrontBasicAuth("staging", "tester", passwordVersion);
      return { password: auth.password, secret: auth.secret };
    });
    const first = await stack.up();
    const second = await stack.up();
    assert.deepEqual(first.outputs, second.outputs);
    assert.equal(first.outputs["password"]?.secret, true);
    assert.equal(first.outputs["secret"]?.secret, true);
    const password = String(first.outputs["password"]?.value);
    const secret = validateFrontBasicAuthSecret(first.outputs["secret"]?.value);
    const passwordFile = join(workspace.directory, "htpasswd");
    writeFileSync(passwordFile, `${secret.htpasswd}\n`, { mode: 0o600 });
    execFileSync("htpasswd", ["-vi", passwordFile, "tester"], {
      input: `${password}\n`,
      stdio: ["pipe", "pipe", "pipe"],
    });
    assert.ok(!workspace.cli("stack", "export").includes(password));

    passwordVersion = 2;
    const rotated = await stack.up();
    assert.notEqual(rotated.outputs["password"]?.value, password);
    assert.notDeepEqual(rotated.outputs["secret"]?.value, secret);
  },
);

void test(
  "front htpasswd synchronization is encrypted and idempotent",
  { skip: process.env["SOPS_INTEGRATION_TESTS"] !== "1" },
  (t) => {
    const { directory } = testWorkspace(t);
    const infra = join(directory, "infra");
    const key = join(directory, "age-key.txt");
    mkdirSync(join(infra, "nix"), { recursive: true });
    execFileSync("age-keygen", ["-o", key], { stdio: "pipe" });
    const recipient = readFileSync(key, "utf8").match(
      /# public key: (age\S+)/,
    )?.[1];
    assert.ok(recipient);
    writeFileSync(
      join(infra, ".sops.yaml"),
      `creation_rules:\n  - path_regex: secrets/front/.+\\.yaml$\n    encrypted_regex: ^BASIC_AUTH_HTPASSWD$\n    age: ${recipient}\n`,
    );
    const previousKey = process.env["SOPS_AGE_KEY_FILE"];
    process.env["SOPS_AGE_KEY_FILE"] = key;
    t.after(() => {
      if (previousKey === undefined) delete process.env["SOPS_AGE_KEY_FILE"];
      else process.env["SOPS_AGE_KEY_FILE"] = previousKey;
    });

    const path = syncFrontBasicAuthSecret(
      { environment: "staging", htpasswd },
      directory,
    );
    const encrypted = readFileSync(path, "utf8");
    assert.ok(encrypted.includes("ENC[AES256_GCM"));
    assert.ok(!encrypted.includes(htpasswd));
    syncFrontBasicAuthSecret({ environment: "staging", htpasswd }, directory);
    assert.equal(readFileSync(path, "utf8"), encrypted);
    assert.equal(
      execFileSync(
        "sops",
        ["decrypt", "--extract", '["BASIC_AUTH_HTPASSWD"]', path],
        { encoding: "utf8" },
      ).trim(),
      htpasswd,
    );
  },
);
