import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import test from "node:test";

// Each provider registers resources through the copy of @pulumi/pulumi it
// loads. A second copy fails at runtime with "Request message serialization
// failure", so every provider must resolve the program's own copy.
void test("Pulumi providers share the program's single SDK copy", () => {
  const manifest = JSON.parse(
    readFileSync(new URL("../package.json", import.meta.url), "utf8"),
  ) as {
    readonly dependencies: Readonly<Record<string, string>>;
  };
  const require = createRequire(import.meta.url);
  const sdk = require.resolve("@pulumi/pulumi");
  const providers = Object.keys(manifest.dependencies).filter(
    (name) => name.startsWith("@pulumi/") && name !== "@pulumi/pulumi",
  );
  assert.ok(providers.length > 0, "the program declares its providers");
  for (const provider of providers) {
    const providerRequire = createRequire(require.resolve(provider));
    assert.equal(providerRequire.resolve("@pulumi/pulumi"), sdk, `${provider} loads its own SDK`);
  }
});
