# Ainigma cyber range

The range will compare external agents on the same versioned tasks. Operators will see what each agent solved, how long it took, how many tokens and tool calls it used and how much input came from cache. The [custom harness](docs/specs/agent-harness.md#tool-and-http-activity) records individual tool calls and HTTP attempts so operators can [rebuild reports offline](docs/specs/benchmark.md#reproducing-a-result).

**Start with [one complete evaluation](docs/specs/platform-backend.md#11-implementation-sequence).** The [range Supabase project](supabase/) already loads Ainigma core in its own database. The API, operator app, evaluation runner and range-specific worker capabilities are planned. Use a disposable task and the [local workers](../infra/dev/README.md) to prove the path from publication to scoring and cleanup.

The [benchmark plan](docs/specs/benchmark.md) covers products, harnesses and models. The first MVP uses direct inference and lightweight [runner telemetry adapters](docs/specs/agent-harness.md). The [inference proxy](docs/specs/benchmark.md#3-inference-proxy) is optional and deferred until after the MVP. [Token price estimates](docs/specs/platform-backend.md#85-token-pricing) work independently of the proxy.

See the [plan and decision boundaries](docs/specs/README.md), [current core constraints](docs/specs/README.md#what-the-range-adds-to-ainigma) and [test plan](docs/specs/test-plan.md).
