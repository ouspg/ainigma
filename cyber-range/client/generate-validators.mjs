import { writeFile } from "node:fs/promises";
import { Ajv2020 } from "ajv/dist/2020.js";
import { Name } from "ajv/dist/compile/codegen/index.js";
import standaloneCode from "ajv/dist/standalone/index.js";
import addFormats from "ajv-formats";
import document from "../openapi.json" with { type: "json" };

// Compile on the build host so the browser uses the same schemas under a
// script-src 'self' policy. The standalone module needs no dynamic evaluation.
const compiler = new Ajv2020({
  strictSchema: false,
  // Share validators across responses. The client only consumes a boolean
  // and deliberately never exposes diagnostics from credential-bearing data.
  inlineRefs: false,
  messages: false,
  code: { source: true, esm: true, formats: new Name("formats") },
});
addFormats(compiler);
compiler.addSchema({ components: document.components }, "range");
const schemas = {
  checkRunnerLimits: "range#/components/schemas/RunnerLimits",
  checkSandboxLimits: "range#/components/schemas/SandboxLimits",
};
const validators = [];
for (const [path, methods] of Object.entries(document.paths)) {
  for (const [method, operation] of Object.entries(methods)) {
    for (const [status, response] of Object.entries(operation.responses)) {
      const ref = response.content["application/json"].schema.$ref;
      const name = "check" + ref.split("/").at(-1);
      schemas[name] = "range" + ref;
      validators.push(`[${JSON.stringify(`${method.toUpperCase()} ${path} ${status}`)}, ${name}]`);
    }
  }
}

// JSON Schema string limits count Unicode code points. Ajv emits its helper
// as a CommonJS require even in standalone ESM output.
const code = standaloneCode(compiler, schemas).replaceAll(
  'require("ajv/dist/runtime/ucs2length").default',
  "unicodeLength",
);
if (code.includes("require("))
  throw new Error("Unsupported CommonJS dependency in range validators");
await writeFile(
  new URL("./src/validators.generated.js", import.meta.url),
  `// Generated from cyber-range/openapi.json by generate-validators.mjs.
import { fullFormats as formats } from "ajv-formats/dist/formats.js";
function unicodeLength(text) {
  let count = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) i++;
    }
    count++;
  }
  return count;
}
${code}
export const validators = new Map([\n${validators.join(",\n")}\n]);
`,
);
