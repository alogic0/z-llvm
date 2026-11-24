# Select.body incremental liveness

## Authorization and ownership

On November 23, 2026, Oleg authorized implementing the reviewed Select.body
liveness plan using these existing agent threads:

- Implementer: `01a20bb4-28de-75d2-82eb-4b09c5429cc1`.
- Independent reviewer: `01a20bb4-0ac2-7f41-b97f-57907329fc0a`.
- Primary coordinator: `01a20bb3-ec28-7c20-b638-44e56b7b2672`.

This current user instruction selects the milestone. Older worker-inbox and
memory-fill priorities do not authorize unrelated work during it. Do not edit
`docs/worker_inbox.md`. Preserve the existing changes in AGENTS.md,
docs/jqz-and-zigrep-workflow.md, docs/working-cycle.md, docs/next_steps.md and the
two November 20 investigation plans. The primary owns this plan, the new
current-action paragraph in next_steps.md and the ABI gate-routing clarification
in validation_tiers.md. Only the primary stages and commits the final shared-tree
change.

The implementer owns compiler changes, focused regression tests, measurement
instrumentation and the performance schedule. The reviewer independently
checks the measurements, algorithm, tests, output equivalence and storage
closure. Review checks use distinct files/roots; agree with the implementer
before editing any shared source. Neither agent launches competing builds or
measurements while a timing pair is active. Do not create additional agents.

Read AGENTS.md and its linked tool, storage and validation policies. Use the
pinned Zig 0.17.0 for project work, Zig for custom checks and instrumentation,
jqz for JSON queries, zigrep for searches, and zig-file-audit for identities.
Shell is for transparent orchestration. No Python or Node validation helpers.

## Baseline and scope

Starting HEAD is `045587d6c794a610ac9b4357b7969a9a1dbffc60`.
The diagnostic source was `d5364dc0`; the liveness source is unchanged between
it and starting HEAD. Record actual compiler, source, full captured module,
intact function, target, mode and runtime settings for every comparison.

The starting solver rebuilt each block's outgoing set in
`src/codegen/x86_64/generic_cfg/stage2_planning.zig`, near line 275.
The historical diagnostic measured 2,679.424 seconds in its fixed-point loops,
71.29% of traced original-form retry time. Sampled outgoing-set reconstruction
accounted for 18.733 of 20.989 seconds. Each slow attempt made 2,632,668,839
insertions of a value already present in that pop; this establishes overlap,
not the amount of reusable work across pops.

Evidence:

- [Independent review](../../local-state/validations/zig-object-emission-20261121/batch-01/select-body-current-attempts-review-01/review.md)
- [Timing breakdown](../../local-state/validations/zig-object-emission-20261121/batch-01/select-body-current-attempts-report-01/report.md)
- [Producer readback](../../local-state/validations/zig-object-emission-20261121/batch-01/select-body-current-attempts-01/readback-01/report.md)

Keep the experiment on this intact function and shared liveness mechanism.
Do not change compiler semantics, retry policy or register-allocation policy
to manufacture a performance gain. Block lowering is a possible subsequent
measured target, not an automatic expansion of this implementation.

## Measurement and implementation

1. Recover and verify the retained replay inputs and baseline identities.
   Use the existing replay tools and retained module context; do not build
   another general receipt, archive or orchestration framework.
2. Measure first visits separately from revisits. For each predecessor/successor
   relation, count unchanged live-in versions and their entry counts, and count
   newly added entries when a successor changed. Group by predecessor fan-out.
   Record versions on actual live-in growth instead of comparing or hashing
   whole sets merely to detect change. Account for initial PHI contributions.
   Separate clearing, PHI seeding and successor-merge clocks, and check a second
   sampling offset. Aggregate counters in Zig rather than logging each entry.
3. Before an expensive timing pair, have the reviewer check the measurement and
   the proposed mechanism. Low unchanged-successor reuse alone is not a reason
   to reject incremental propagation: changed successors may grow only slightly.
4. If reuse is promising, implement the smallest shared change. Within a solve,
   the CFG, defs, uses and PHI contributions are fixed and live sets grow from
   empty. Preserve accumulated outgoing contributions and propagate additions;
   reset all incremental state for each new solve. Preserve PHI/definition
   semantics, self-loop safety, worklist correctness and deterministic output.
   Avoid a full copied live set per CFG edge. Review iterator invalidation and
   allocation failure cleanup explicitly.
5. Use the existing independent full-sweep liveness oracle and focused cases
   for loops, self-loops, PHIs, overlapping successor sets, high fan-out,
   indirect successors and unreachable blocks. Compare exact sets, not just
   cardinalities. Keep correctness instrumentation out of performance runs.

## Performance decision and acceptance

The initial adoption target is at least 20% less liveness-solve time and at
least 10% less total selection time, with peak RSS no more than 10% above the
matched baseline. Record allocations and metadata size to explain the memory
cost. The reviewer may refine these criteria with the primary before candidate
timing begins; do not relax them retrospectively to fit a result.

Pre-timing clarification accepted from the reviewer: the solve boundary includes
block construction, PHI/use/def seeding and all incremental metadata setup,
including work moved outside the worklist loop. Report loop time separately.
For the completed matched pairs, use sum(candidate time) / sum(baseline time):
at most 0.80 for the full solve and 0.90 for total selection. Peak RSS must be
at most 110% of baseline in each pair. Keep all individual observations visible.

Use two completed pairs in alternating baseline/candidate order on the same
quiet host and CPU, with matched build settings and fresh processes. Detailed
diagnostic tracing is off for qualification. If the pairs disagree in direction
or the gain is close to observed variation, obtain a third pair before deciding.
Report each pair, the aggregate comparison, liveness time, total selection time,
through-ELF time and peak RSS. Historical traced/aggregate timings are context,
not a substitute for the matched baseline.

Qualification binaries must have equivalent timing-only observers. A runtime
guard around baseline-only per-pop diagnostic calls does not establish that
their cost is absent. Use a timing-only overlay for both roles or verify
compile-time removal of the detailed probes before accepting a timing pair.

The reviewed timing-only overlays contain matched aggregate clocks for the
complete solver and the worklist loop. The complete solver remains the adoption
metric; the loop clock supplies the separately requested subtime. Neither role
contains per-pop diagnostic or exact-snapshot hooks during qualification.

Compare exact live-in/live-out sets and pressure summaries within every attempt,
the complete refusal/success sequence and locations, owner output, canonical
machine instructions/labels and flushed ELF bytes. Preserve the original
diagnostic and any failed comparisons. An unexplained output difference is
not an accepted optimization.

The one-function result decides whether this mechanism is worth adopting.
Before final shared-compiler acceptance, run the selector/register-allocation
checks required by [validation tiers](../validation_tiers.md), including focused
tests, executable canaries, the standalone ABI differential gate, captured-row
object smoke and the real-program boundary. Closing this milestone also
requires the serial Tier 3 once on the
final relevant source state. Reuse valid unchanged-input results rather than
duplicating full runs. The reviewer checks the final patch and evidence before
the primary accepts and commits it. If the experiment does not justify adoption,
report that result without silently expanding into block-lowering changes.

## Evidence and storage

Evidence family:
`local-state/validations/select-body-liveness-20261123/batch-01/`.
Each build, diagnostic, timing, correctness check and integration stage gets a
fresh run root and a retention.md. Coordinate stage names before launching.
The implementer maintains `implementer/status.md`; the reviewer maintains
`reviewer/status.md`, including current activity, run roots, findings and next
handoff. Each status directory has its own retention note.

Use tools/run-validation for every producer and --command for custom commands.
Write evidence under ZLLVM_RUN_ROOT and scratch under ZLLVM_TEMP_ROOT. Baseline
and candidate executables and exact comparison products use pipeline retention
until timing and independent review finish. Declare reconstructed source trees,
private caches, objects, executables and profiling products as temporary.

Keep commands, terminal results, compact measurements, exact comparison reports,
source/input identities and unique failure reproductions as evidence. Existing
accepted archives and replay inputs keep their independent retention contracts.
Raw compiler event traces remain evidence until their semantic audit and explicit
retirement. Record each retained exception's path, purpose, consumer and release
condition; do not turn ordinary output identities into acceptance pins.

Release each completed pipeline immediately after its last consumer, collect at
stage boundaries, and retry deferred collection at the next idle boundary.
Keep failed scratch until diagnosis and disposition are recorded. Completion
requires the removal receipts and an explanation of any remaining task-owned
temporary roots, holds or pipelines.

## Results and qualification

Both diagnostic offsets passed independent counter, retry/refusal, context,
machine, owner and full ELF comparisons. Each slow solve reconstructed
2,743,974,792 successor entries versus 6,111,865 first-plus-delta entries.
That measured reuse justified the incremental implementation. The solver now
seeds the fixed uses and PHI contributions once, preserves accumulated sets,
and sends each newly discovered live-in name to its predecessors once.
Per-block pending lists reset for every solve; no full set is copied per edge.

The focused independent full-sweep oracle and allocation-failure tests passed
41/41 checks in Debug and ReleaseFast. Coverage includes self-loops, PHIs,
unreachable blocks, indirect and high-fan-out successors, late arrivals,
overlapping sets, repeated solves and populated-list reallocation failures.
The exact replays and independent correctness audit matched all four IN/OUT
snapshots and pressure summaries, complete retry/refusal order and locations,
context, machine instructions/labels, owners and ELF bytes. Full units passed
2482/2482 in both modes, and structural smoke passed 75/75.

Two quiet alternating pairs, built with installed pinned Zig 0.17.0 in
ReleaseFast for x86_64-linux-gnu and baseline CPU, passed independent review.
Each role ran in a fresh process on CPU 6 with matched timing-only observers.

| Metric | Baseline mean | Candidate mean | Reduction |
| --- | ---: | ---: | ---: |
| Complete liveness solve | 54.5311 s | 1.0745 s | 98.0296% |
| Total selection | 119.9873 s | 66.3617 s | 44.6927% |
| Selection through flushed ELF | 121.0376 s | 67.4498 s | 44.2737% |

Peak RSS increased by 0.0906% and 0.0910% in the two pairs, below the 10%
limit in each. The separate correctness run measured 53,528 additional
allocation calls and 18,560,288 additional cumulative allocated bytes, with
at most 4,736,696 bytes of pending-list capacity and descriptors per slow solve.
Both pairs improved well beyond observed variation, so no third pair was
required. The primary accepts this one-function result; historical traced
times and broader compiler workloads are not this comparison's baseline.

Pair 01's outer executor reported exit 143 after its managed child and terminal
collector completed. The cause remains unknown and the original anomaly is
preserved. The reviewer independently verified both timed exits were 0,
complete clocks and products, native completion and collection; those records
establish the measurement boundary. Pair 02's child and outer executor exited 0.
See the [independent performance decision](../../local-state/validations/select-body-liveness-20261123/batch-01/reviewer-performance-audit-01/review.md).
Documentation validation passed its checker test, 28 current documents,
653 internal links, 40 heading links and two accepted-status blocks.
The final serial Tier 3 passed all 17 gates with actual return code 0 and
`local_fail=0`. All three fresh strict real-row modes passed 100 lowered,
emitted and native-linked rows, with 12 execution/program checks per mode.
The original clean upstream branch and commit were restored, and the emitter
identity was unchanged. The separate ABI differential run passed all 60 paired
cases, 30 function/mode matches and seven negative controls; controlled-panic
termination also matched. Its managed child and outer executor exited 0, and
the original clean upstream state and emitter identity were restored again.
The ABI gate is wired to `test` and `abi-differential`; `test-unit` and the
17 serial gates omit it. It ran once on the final compiler, with no serial-suite
repetition. The independent final audit verified all 685 source files against
the final build, accepted the source and complete required populations, and
closed its product consumers. On November 24, the reviewer accepted the full
milestone, including storage closure. The primary adopts the implementation.

The serial runner used the retained ReleaseFast compiler for integrated checks
and rebuilt a Debug compiler from the same final source for several boundary
checks. Both build identities are recorded in the final evidence. Serial
validation temporarily used the unchanged tracked upstream source/emitter pin,
with checked restoration of the original clean branch and commit after the gate.

Final compiler, serial and ABI pipelines were removed in native transaction
`1795508921964553920-2314760`, reclaiming 5,077,803,008 allocated bytes. The
ordinary Debug install was removed separately after exact identity and active-use
checks. Its first cleanup attempt stopped before deletion because installed
fuser rejected the command syntax; that failure and its diagnosis are preserved.
The corrected cleanup passed, and an active-reader collection deferral was
resolved at an idle boundary. Final transaction `1795510366071852791-2403143`
removed the last 4,096-byte fixture workspace. Independent storage readback of
the task's temporary family found 82 routing directories and zero files, links
or special entries.
All task consumers, producers, holds and pipelines are closed. Existing accepted
replay dependencies and raw event traces retain their separate contracts.
Final acceptance is recorded in the evidence family's
`reviewer-final-audit-01/review.md` and `reviewer/review.md`.
