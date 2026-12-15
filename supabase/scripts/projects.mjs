// The Supabase projects in this repository and the schema modules each loads.
import { fileURLToPath } from "node:url";

export const repository = fileURLToPath(new URL("../../", import.meta.url));

/** Authored module directories, relative to the repository root. */
export const modules = {
  core: "supabase/schemas/core",
  teaching: "supabase/schemas/teaching",
  range: "cyber-range/supabase/schemas/range",
};

/** Each project's working directory (the folder holding `supabase/`) and its modules. */
export const projects = {
  ainigma: { workdir: ".", modules: ["core", "teaching"] },
  range: { workdir: "cyber-range", modules: ["core", "range"] },
};

/** The project named by `--project <name>`, defaulting to Ainigma. */
export function selectedProject(argv = process.argv) {
  const index = argv.indexOf("--project");
  const name = index === -1 ? "ainigma" : argv[index + 1];
  if (!(name in projects)) {
    throw new Error(`unknown project ${name}; expected one of ${Object.keys(projects).join(", ")}`);
  }
  return name;
}
