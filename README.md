# _αἰνίσσομαι_ - _to speak in riddles_

This software tries to effortlessly turn your cybersecurity assignment dreams into reality—complete with automatic grading.
Think of it as a dynamic CTF challenge generator, but with a twist: every participant gets their own special flag to hunt down. No copy-pasting answers here!

It may or may not be completed. Heavily work-in-progress.

- `apps/web`: Astro frontend. Astro renders the mostly static site and MDX course material, while
  dynamic behavior is isolated to small interactive islands.
- `crates/ainigma`: dormant assignment generation/grading prototype, currently outside the active Rust workspace.
- `courses`: course source code, authored content, and MDX presentation.
- `supabase`: backend database, authentication, authorization, configuration, and tests.
- `infra/pulumi`: CSC cPouta infrastructure.
- `infra/nix`: NixOS images and host configuration.
- `docs`: independent, fully static Astro/Nimbus documentation site and its Markdown sources.
- `fixtures`: safe compiler and runtime test courses (some day).

The overall goal is to define courses as code and publish them through a verified build pipeline. The
compiler parses course content and front matter, checks that required fields and interactive worker
contracts match, and produces immutable build artifacts. Deployment then serves those artifacts through
Astro while Supabase provides the runtime user, enrollment, progress, and authorization state. Later,
the same verified course model should power a CLI and automation tools for instructor workflows such
as validation, publishing, course setup, and operational maintenance.

## Course and worker contract

The intended design is for course MDX to register reusable Astro interactive islands against
versioned workers. A worker would declare its capabilities and state/evaluation contract. An island
would declare the worker kind and version it supports, along with the required capabilities and a stable
`assignmentKey` (the assignment's build-time configuration). The compiler would resolve these declarations and
reject incompatible courses before deployment.

| Contract item           | Build-time requirement                                          |
| ----------------------- | --------------------------------------------------------------- |
| Worker kind and version | A registered island supports that exact contract                |
| Capabilities            | Required capabilities are a subset of the worker's capabilities |
| `assignmentKey`         | The assignment exists in the immutable course manifest          |
| State and evaluation    | The island uses the worker's declared interfaces                |

For example, a reverse-engineering assignment would register an `ArtifactGenerator` island with an
`artifact-generator` worker and an assignment-specific `assignmentKey`. Each learner-started worker build would
produce a fresh artifact and inject a new flag bound to that authenticated learner. The worker would
then evaluate submissions against that run-scoped state. The flag would never be a shared course
constant.

## Primary dependencies

A lot of thought went into choosing project dependencies that are both suitable for the job and likely to remain viable over time.

Could the business models of the companies maintaining these tools eventually limit their use? For now, these companies have substantial resources and rely heavily on their own ecosystems, which makes the tools seem reasonably stable:

- Astro - bought by Cloudflare in [January 2026](https://www.cloudflare.com/press/press-releases/2026/cloudflare-acquires-astro-to-accelerate-the-future-of-high-performance-web-development/)
- Vite+ toolchain - originally developed by VoidZero, later aquired by Cloudflare in [June 2026](https://www.cloudflare.net/news/news-details/2026/Cloudflare-Acquires-VoidZero-to-Build-the-Future-of-the-AI-Native-Web/default.aspx)
- [Nimbus for docs](https://nimbus-docs.com/) used and developed by Cloudflare
- React, Astryx and Stylex by Meta for interactive parts of the web and allowing wide access to existing components with 100% accessebility and easy customisation.

## Agent skills

Repository-managed agent skills are pinned in [`skills-lock.json`](skills-lock.json). After
updating the project or checking out a newer lockfile, refresh the installed skill copies with:

```sh
npx skills update
```

Do not edit the lockfile hashes by hand. The Skills CLI updates them together with the installed
skill content. Workspace-only skills under `.agents/skills/` that are not listed in the lockfile are
maintained directly in the repository.
