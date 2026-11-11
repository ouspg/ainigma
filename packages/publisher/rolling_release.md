I’ll frame this as a lightweight release model: immutable assignment/runtime metadata, while lesson pages keep resolving from the currently deployed web bundle. I’m checking the project’s Supabase conventions so the proposal fits the existing publication contract without introducing commit branches.

The clean simplification is to stop treating “web content version” and “challenge contract version” as the same thing. A release can pin only the operational assignment/generator contract; the offering can still render whatever MDX is in the currently deployed web app. No Git branch is required.

Yes. I would use a **rolling release** model:

```text
main/web deployment N
        ↓
immutable course release N
        ↓
active offering pointer advances to N
```

A release is a content-addressed snapshot, not a Git branch. You can keep one linear `main` history and have every successful web deployment automatically publish and activate its corresponding release.

### Recommended MVP

- Web pages always come from the latest deployed bundle, selected by `courseDefinitionKey`. That is effectively how the web works already in [catalog.ts](/Users/nicce/teaching/ainigma/apps/web/src/lib/learning/catalog.ts:69).
- Every deployment generates one small release manifest from the same source.
- The manifest contains assignment/runtime contracts and digests; prose remains in the web bundle, not Supabase.
- The offering gets a concrete `course_definition_release_id`, allowing assignments and challenge generation to work.
- Publishing another deployment advances the offering to the new immutable release.
- Existing generations and grading evidence remain pinned to their original release.

This distinction is useful:

- **Course release:** generated for every deployed course change, including new prose/weeks.
- **Assignment version:** changes only when that assignment’s grading, generator, runtime or points contract changes.
- Presentation-only releases can reuse all existing assignment versions.

### One-command workflow

The operator experience could be:

```bash
ainigma course publish \
  --target software-security-staging \
  --artifact dist/course-release.json
```

Internally it would:

1. Validate the generated course manifest.
2. Compute its deterministic SHA-256 digest.
3. Upload or reference the immutable artifact.
4. Register or reuse the course release.
5. Register/reuse assignment versions.
6. Publish the assignment mapping.
7. Compare-and-swap the offering from its expected release to the new release.
8. Return the release ID and changed assignments.

Repeated execution would be a no-op.

The web build and publisher should consume the same generated manifest, as already anticipated in the compiler design at [course-compiler.md](/Users/nicce/teaching/ainigma/docs/src/content/docs/architecture/course-compiler.md:198). That prevents the web navigation and database assignments from drifting.

### Small database adjustment

I would add one constrained publisher RPC that combines release registration and assignment publication atomically. The existing building blocks are already present:

- Release registration: [24_course_offering_operations.sql](/Users/nicce/teaching/ainigma/supabase/schemas/24_course_offering_operations.sql:4)
- Assignment publication: [42_assignment_publication.sql](/Users/nicce/teaching/ainigma/supabase/schemas/42_assignment_publication.sql:4)
- Advancing open offerings: [24_course_offering_operations.sql](/Users/nicce/teaching/ainigma/supabase/schemas/24_course_offering_operations.sql:55)

The new operation should explicitly support:

```text
expected release = NULL → first real release
expected release = UUID → normal advancement
```

That first transition should be intentional rather than relying on PostgreSQL’s `NULL` comparison behaviour.

Only `ainigma_publisher` would receive execute permission. It would not need table-write privileges.

### Deployment integration

Eventually, deployment can run this automatically:

```text
build web and release manifest
→ upload immutable artifacts
→ deploy web
→ health check
→ publish/activate database release
```

If activation fails, the deployment reports a partial rollout and the challenge UI should say that the assignment is not yet published. Prose can continue working.

No separate `release_tracking_mode` is needed yet. Treat all non-archived offerings as rolling. Add `pinned` versus `latest` only when there is a real requirement to serve different historical web content to different offerings.

One caveat: no special release branch is needed, but shared staging releases should still originate from an ordinary committed revision or immutable deployment artifact. Publishing an uncommitted working tree to shared staging would make reproduction and generator debugging unreliable.
