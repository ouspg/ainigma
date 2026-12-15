// The development console proxies /v1 to this loopback API. This supervisor
// holds the browser sign-in callback and private catalog socket for its lifetime.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { rangeApiBinary } from "./chatgpt-vault.ts";
import { openCatalog } from "./catalog.ts";

function setting(name: string) {
  const value = process.env[name];
  if (!value) throw new Error(name + " is required");
  return value;
}

process.umask(0o077);
const binary = rangeApiBinary();
const api = {
  RANGE_ORIGIN: "http://localhost:55410",
  RANGE_LISTEN: "127.0.0.1:55411",
  RANGE_DATABASE_URL: setting("RANGE_DATABASE_URL"),
  RANGE_PUBLISHABLE_KEY: setting("RANGE_PUBLISHABLE_KEY"),
  RANGE_SUPABASE_URL: setting("RANGE_SUPABASE_URL"),
  RANGE_CATALOG_OWNER: setting("RANGE_CATALOG_OWNER"),
  RANGE_COMPATIBLE_FILE: process.env["RANGE_COMPATIBLE_FILE"],
};
const catalog = await openCatalog(tmpdir());
try {
  const child = spawn(binary, [], {
    stdio: ["ignore", "inherit", "inherit"],
    env: { ...api, RANGE_CATALOG_FILE: catalog.file, RANGE_CATALOG_SOCKET: catalog.path },
  });
  const stop = () => child.kill("SIGTERM");
  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"] as const) process.once(signal, stop);
  const [code, signal] = await once(child, "close");
  process.exitCode = code ?? (signal === "SIGTERM" ? 0 : 1);
} finally {
  await catalog.close();
}
