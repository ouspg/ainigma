## Verdict on the fix (not cleaning completed assignemt)

It's the right _immediate_ repair, not the best possible design. It is minimal, preserves the documented drain-before-stop invariant, is covered by tests (including a mutation-checked wiring test), and puts the resume in the actor loop where it belongs. But it repairs the symptom of a design gap, and two related hazards remain.

## The root cause class

The bug wasn't "a missing call" — it was **pending state with no owner, no timer, and a one-shot resume precondition**:

- the decision to defer lives in the supervisor thread (`ChallengePins.draining`), the claim written twice (`StoredCleanupBinding` — write-only until now), the wait lives in the DB worker (`ActiveWork::Cleanup{Stopping}`), and the resume trigger lives in a `Drop` impl sending an unpin command.
- nothing re-derives "should this stop now?" from observation; it only happens if one specific event arrives. Any lost/never-emitted trigger = parked forever, while the claim is _silently renewed_ so nothing (lease age, PGMQ, attempt counters) ever surfaces it.
- Related: this coordinator never runs the supervisor's `tick()`, so the stop backstop/liveness machinery that would catch wedged transitions in the standalone worker is disabled here.
- Second instance of the same class: `is_fence_loss` conflating "process fenced" (fatal) with "this work item was superseded" (local) — which turns a routine supersession into `stop_all()` of the whole host.

## Architectural options

| Option                                    | What changes                                                                                                                                                                                            | Removes the state class?              | Cost/risk                                                                                                 |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| **A. Keep deferral, make it first-class** | One `deferred_cleanups: {claim, cancelled_at, deadline}` field owned by the supervisor actor; the pump re-derives every iteration: pins == 0 → stop; deadline passed → stop anyway (bounded drain)      | Mostly — no event dependency, bounded | Small, testable; keeps drain semantics                                                                    |
| **B. Invert the dependency**              | Stop immediately on cleanup; instead of gating the _stop_ on pins == 0, gate the _loopback port release / binding clear / DB completion_ on "termination confirmed **and** pins == 0" (with timeout)    | Yes — no deferral state at all        | Changes documented ordering; relay sees a reset instead of a clean revoke; needs Linux-level verification |
| **C. Reconciliation-only actor**          | All external inputs (commands, claims, pins, timers) only set desired state; a single loop converges (issue stop, wait for termination + drain, complete). Add bounded `tick()` to this coordinator too | Yes, generally                        | Larger refactor of the DB-worker actor                                                                    |

## Rules that would prevent the whole class

1. **No pending state without a deadline and a re-derivation trigger.** Every "wait for X then Y" must be readable from durable/observable state each iteration; a resume must never depend on one event being delivered.
2. **Never renew a claim that isn't progressing.** Bound lease renewal by "progress observed"; when a claim stalls, let it expire and redeliver — that converts silent parks into visible churn (`attempt_count`), which is what ops needs.
3. **No write-only durable state.** `StoredCleanupBinding` existing but never read was the tell that the transition graph had an unmodelled edge.
4. **One owner per decision.** The supervisor currently decides stop-execution; the DB worker decides completion; pins live in relay tasks. Rational: the actor that owns the durable manifest should own the whole deferred work item.
5. **Separate error taxonomies.** Process-generation fence → fatal. Work-item contention/lease conflict → release that item. Never one list for both.
6. **Test invariants at the actor boundary**: "a deferred stop is issued within D of the last pin dropping, or at its deadline" is a much better contract than "the unpin command resumes it".

## Recommendation

1. Keep the resume fix (it ends the outage; it's a strict improvement).
2. Immediately after: add the **deadline** to the deferral (Option A) — today, a relay that never drops still parks the cleanup; that's cheap defence in depth.
3. Then fix `is_fence_loss` (rule 5) — a routine learner stop must not stop the whole host.
4. Longer term, evaluate **Option B**: it deletes the deferral instead of managing it, and the port-release gate is a one-line improvement on the existing port allocator ownership. If it holds up on a Linux worker (relay closure quality, session bookkeeping), it's the smallest _architecture_, not just the smallest patch.
5. If more lifecycle features land here, **Option C** is the principled target: this coordinator is already an actor with a durable manifest — make it a reconciler, and stop adding transition logic outside its loop.

Nothing changed yet — say the word and I'll do 2 (bounded drain + its test) next, or draft Option B as a design note first.
