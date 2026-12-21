// Display disposable fixture credentials only in the local operator's terminal.
import assert from "node:assert/strict";
import { lstatSync, readFileSync, readdirSync } from "node:fs";
import { totp } from "../../../../supabase/tests/fixtures/totp.mjs";

assert.ok(process.stdout.isTTY, "Use a private interactive terminal");
const directories = readdirSync("/tmp")
  .filter((name) => /^range-preview-[0-9a-f]{16}$/.test(name))
  .map((name) => "/tmp/" + name)
  .filter((path) => {
    const info = lstatSync(path);
    return info.isDirectory() && info.uid === process.getuid() && !(info.mode & 0o077);
  });
assert.equal(
  directories.length,
  1,
  "Expected one active Range preview. Check ./ainigma dev logs range-preview",
);
for (const name of ["operator", "peer"]) {
  const file = directories[0] + "/" + name + ".json";
  const info = lstatSync(file);
  assert.ok(info.isFile() && info.uid === process.getuid() && !(info.mode & 0o077));
  const { credentials, secret } = JSON.parse(readFileSync(file, "utf8"));
  console.log(name, credentials.email, credentials.password, totp(secret));
}
