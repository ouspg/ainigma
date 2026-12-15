import { fileURLToPath } from "node:url";
import { rolldown } from "rolldown";

// Separate bundles let the sandbox mount only the runner and harness.
// Provider code and the host's dependency tree stay outside.
export async function buildEvaluation(entries) {
  for (const name of ["runner", "harness", "host"]) {
    const input = fileURLToPath(new URL(name + ".ts", entries));
    const file = fileURLToPath(new URL("./dist/" + name + ".mjs", import.meta.url));
    const bundle = await rolldown({ input, platform: "node" });
    try {
      await bundle.write({ file, format: "esm", codeSplitting: false });
    } finally {
      await bundle.close();
    }
  }
}
