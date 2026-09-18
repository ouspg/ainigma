// Internal helper invoked by the Pulumi inventory resource, not an operator
// command. It receives serialized inventory on stdin and its destination in
// AINIGMA_INVENTORY_PATH, then atomically preserves or replaces that file.
import { randomUUID } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { dirname } from "node:path";

// Called by the Pulumi resource with already serialized, typed inventory.
export function writeInventory(path: string, contents: string) {
  if (existsSync(path) && readFileSync(path, "utf8") === contents) return;
  mkdirSync(dirname(path), { recursive: true });
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, contents, { flag: "wx", mode: 0o644 });
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}

if (import.meta.main) {
  const path = process.env["AINIGMA_INVENTORY_PATH"];
  if (!path) throw new Error("AINIGMA_INVENTORY_PATH is required");
  writeInventory(path, readFileSync(0, "utf8"));
}
