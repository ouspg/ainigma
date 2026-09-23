import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const webRoot = fileURLToPath(new URL("../", import.meta.url));
const require = createRequire(import.meta.url);
const tsc = join(dirname(require.resolve("typescript/package.json")), "bin/tsc");

// TypeScript 7.1's experimental Astro mapper also checks Astro's bundled
// component sources. These diagnostics are outside this project; keep the
// allowlist exact so new upstream or local errors still fail the check.
const knownAstroDiagnostics = new Set([
  "ClientRouter.astro:68:TS2322",
  "Code.astro:119:TS2379",
  "Debug.astro:5:TS2538",
  "Font.astro:2:TS2307",
  "Image.astro:30:TS2412",
  "Image.astro:34:TS2412",
  "Image.astro:35:TS2412",
  "Picture.astro:58:TS2412",
  "Picture.astro:62:TS2412",
  "Picture.astro:63:TS2412",
  "Picture.astro:78:TS2339",
  "Picture.astro:80:TS2339",
]);

export function classifyTypecheckOutput(output) {
  const blocks = [];
  let current = [];
  for (const line of output.trimEnd().split(/\r?\n/)) {
    if (/^(?:.+\(\d+,\d+\): )?error TS\d+:/.test(line)) {
      if (current.length) blocks.push(current.join("\n"));
      current = [line];
    } else if (line || current.length) {
      current.push(line);
    }
  }
  if (current.length) blocks.push(current.join("\n"));

  const ignored = [];
  const unexpected = [];
  for (const block of blocks) {
    const match = /^(.+)\((\d+),\d+\): error TS(\d+):/.exec(block);
    const astroFile = match?.[1]
      .replaceAll("\\", "/")
      .match(/(?:^|\/)node_modules\/astro\/components\/([^/]+\.astro)$/)?.[1];
    if (astroFile && knownAstroDiagnostics.has(`${astroFile}:${match[2]}:TS${match[3]}`)) {
      ignored.push(block);
    } else {
      unexpected.push(block);
    }
  }
  return { ignored, unexpected };
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const result = spawnSync(
    process.execPath,
    [tsc, "--noEmit", "--runExternalCode", "--pretty", "false"],
    {
      cwd: webRoot,
      encoding: "utf8",
      maxBuffer: 16 * 1024 * 1024,
      timeout: 120_000,
    },
  );
  if (result.error) throw result.error;
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`;
  const { ignored, unexpected } = classifyTypecheckOutput(output);
  if (unexpected.length) process.stderr.write(`${unexpected.join("\n")}\n`);
  if (ignored.length) {
    process.stderr.write(
      `TypeScript 7.1: ${ignored.length} known Astro package diagnostics ignored; local diagnostics are not ignored.\n`,
    );
  }
  if (unexpected.length || (result.status !== 0 && (result.status !== 2 || ignored.length === 0))) {
    process.exitCode = result.status || 1;
  }
}
