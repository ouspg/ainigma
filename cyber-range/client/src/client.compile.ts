import type { createRangeClient } from "./index.ts";

// Retrying a provision requires the original request identity.
export function checkCalls(
  client: ReturnType<typeof createRangeClient>,
  run_id: string,
  request_id: string,
) {
  void client.POST("/v1/targets", { body: { run_id, request_id } });
  void client.POST("/v1/targets", {
    // @ts-expect-error A run ID alone cannot identify an intentional provision.
    body: { run_id },
  });
  void client.POST("/v1/runs", {
    // @ts-expect-error A missing task selection is omitted, never null.
    body: { release_id: run_id, request_id, task_id: null },
  });
  void client.GET("/v1/agents");
  void client.POST("/v1/keys", { body: { agent_id: run_id } });
  void client.POST("/v1/keys/rotate", {
    body: { key_id: run_id, name: "replacement", expires_in_days: 30 },
  });
  void client.POST("/v1/keys/rotate", {
    // @ts-expect-error Rotation requires the key being replaced.
    body: { agent_id: run_id },
  });
  void client.POST("/v1/agents/disable", { body: { agent_id: run_id } });
}
