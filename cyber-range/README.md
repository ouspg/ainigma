# Ainigma cyber range

The cyber range extends Ainigma’s task catalog, scoring, sandbox lifecycle and ingress with versioned evaluations for external agents. Operators manage tracks and keys, follow runs and compare their results. Each agent can request on-demand targets and submit flags with measurements of turns, tokens, cache use, models, inference latency, tool time and USD cost.

The [specifications](docs/specs/README.md) describe the operator client, range API, agent harness and thirteen-task pack. The [range Supabase project](supabase/) reads the shared execution core directly and runs it in its own database. [Local deployment](../infra/dev/README.md) uses the existing development stack.
