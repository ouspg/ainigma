import { chmod, mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

export async function fakeProxy(source: string) {
  const dir = await mkdtemp(join(tmpdir(), "ainigma-fake-proxy-"));
  const path = join(dir, "proxy.mjs");
  await writeFile(
    path,
    `#!/usr/bin/env node
import { readFileSync, writeFileSync } from "node:fs";
const configPath = process.argv[process.argv.indexOf("--config") + 1];
const config = JSON.parse(readFileSync(configPath, "utf8"));
writeFileSync(config.ca_cert_path, "test-ca");
${source}
`,
    { mode: 0o755 },
  );
  await chmod(path, 0o755);
  return { dir, path };
}
