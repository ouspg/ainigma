# _αἰνίσσομαι_ - _to speak in riddles_

This software tries to effortlessly turn your cybersecurity task dreams into reality—complete with automatic grading.
Think of it as a dynamic CTF challenge generator, but with a twist: every participant gets their own special flag to hunt down. No copy-pasting answers here!
Even the connections need a hall pass: PostgreSQL authorizes each one before our ingress lets it near a sandbox.

Ainigma is **a work in progress**. Courses are authored as code and served through an Astro web app. Supabase handles authentication, enrollment, progress, and task submissions. Dedicated workers build artifacts and run learner-specific challenges.

## Start here

- Use `./ainigma dev help` at the repository root for [local development](infra/dev/README.md), builds and tests.
- [Web app](apps/web/README.md): learner experience, routes, and local development.
- [Tracks](tracks/) and [publisher](packages/publisher/README.md): track content and publication workflow.
- [Supabase](supabase/README.md): local database, authentication, and schema guidance.
- [Artifact builder](crates/ainigma-artifact-builder/README.md), [sandbox worker](crates/ainigma-sandbox-worker/README.md), and [ingress](crates/ainigma-ingress-worker/README.md): challenge generation, execution, and connection handling.
- [Infrastructure](infra/pulumi/README.md) and [NixOS](infra/nix/README.md): deployment and host configuration.
- [Documentation site](docs/README.md): project documentation.

For contributor conventions and validation commands, see [AGENTS.md](AGENTS.md).
