import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { project, sql } from "./project.mjs";

assert.match(project, /^range-preview-[0-9a-f]{16}$/);
const password = readFileSync(
  process.env.AINIGMA_DEV_CREDENTIALS_DIR + "/builder/password",
  "utf8",
).trim();
assert.match(password, /^[0-9a-f]{64}$/);

// Attest a disposable fixture inventory with the normal restricted builder
// login. No target, harness, model or external provider is started.
const digest = sql(
  String.raw`
begin;
\o /dev/null
select private.start_worker_process(:'generation');
select private.register_range_inventory(:'generation', jsonb_build_object(
  'track_key', 'preview-results', 'version', '1.0.0', 'duration_seconds', 120,
  'ingress', '{"ticket_ttl_seconds":60,"max_concurrent_sessions":2,"bucket_capacity":20}'::jsonb,
  'tasks', jsonb_build_array(jsonb_build_object(
    'key', 'synthetic-result', 'version', '1.0.0', 'digest', repeat('a',64), 'points', 100,
    'stages', '[{"id":"receipt","weight":1,"required":true,"flag":{"kind":"pure_random"}}]'::jsonb
  ))
)) as digest \gset
select private.heartbeat_worker_process(:'generation');
\o
select :'digest';
commit;`,
  { generation: randomUUID() },
  { user: "ainigma_artifact_builder_dev", password },
);
assert.match(digest, /^[0-9a-f]{64}$/);

const card = readFileSync(
  new URL("../../../../apps/range-web/src/lib/pricing/rate-card.json", import.meta.url),
  "utf8",
);
const fixture = readFileSync(new URL("./preview.sql", import.meta.url), "utf8");
sql(fixture, { digest, card });
