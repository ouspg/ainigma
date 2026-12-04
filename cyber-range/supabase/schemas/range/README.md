# Range schema module

This directory is reserved for range-only objects such as agents, API keys, evaluation runs,
telemetry, scoreboard and operator audit. The range project currently reads `supabase/schemas/core/`
directly. When adding the first range SQL file here, update the range migration command to read
both modules and verify the new object in the range database. Keep shared definitions in core.
