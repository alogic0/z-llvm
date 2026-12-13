# Independent optimizer tests and nightly bug discovery

Proposed December 12, 2026, against `430b0a6d` for Zig 0.17.0 on
`x86_64-linux-gnu`. The [first cycle](2026-12-12-independent-compiler-validation.md)
made daily executable checks possible without host Clang. This plan extends
what those checks can detect. The [validation tiers](../validation_tiers.md),
mandatory ABI differential and 17 integration gates stay in force.

Budget the first 80% of the effort for optimizer checks (30%), floating
point (25%) and generated programs (25%). Reserve 15% for ABI and machine
code checks and 5% for auditing Clang dependencies. Revisit these estimates
after the first five functions, cancellation fixture and 256-seed timing run.

## First change

**Catch an error in the upper half of a 64-bit result.** In
[`unsigned_spelling_mul`](../../test/opt/inputs/optimizer_correctness.ll),
the product of two all-ones values modulo 2⁶⁴ is 1. The
[current interpreter check](../../tools/internal_ir.zig) truncates that result
to 32 bits. Both 1 and `0x0000000100000001` pass that comparison. The
[existing C harness](../../test/opt/optimizer_correctness_harness.c) checks
all 64 bits.

- [ ] Add a test that changes only bit 32 of the folded result in a temporary
  copy. Show that the old comparison accepts it and the new one reports the
  exact wrong value. A syntax error or failed compilation cannot satisfy it.
- [ ] Return the declared width and all result bits from the interpreter.
  Preserve the existing `i32` entry point for behavioral and generated tests.
- [ ] Add the proposed `zig build test-optimizer-internal` target. Start with
  the five existing functions, the original IR and both current pipelines.
  Keep the existing structural fold checks and exercise the target in an
  isolated environment without Clang or LLVM utilities.

## Three parallel tasks

Start with three owners. The optimizer owner maintains the integer interpreter
and decoder. The floating-point owner works in separate test modules. The
generator owner maintains seed selection, execution and reduction. One
integrator owns build targets, CI and comparison reports. Agree on the result
fields below before sharing code. Each owner supplies a replay command,
passing examples and a deliberately failing example.

### 1. Cover the complete integer regression fixture

The [optimizer runner](../../tools/run_optimizer_correctness.zig) checks
11 fixtures. The first target is **17 functions in one fixture**. Compare
the input, `early-cse,instcombine,licm,sccp,globalopt` and `release-o3`
against explicit answers for every input from the C harness. Run the
interpreter independently of production parsing, folding and code generation.

| Cumulative functions | Work | Deliberate fault to detect |
| ---: | --- | --- |
| 5 | Preserve signed division, remainder, both bit-pattern comparisons and the full 64-bit product. | Change only bit 32 of the product. |
| 9 | Add `wide_mul`, `wide_add`, `wide_sub` and `unsigned_compare_wide`. Support widths through 128 bits with explicit wraparound. | Lose bit 127 or compare unsigned operands as signed. |
| 14 | Add `cse_sibling`, `cse_join`, `cse_loop`, `licm_counter` and `licm_load`. Model bounded objects, initialized bytes, aliases and indexed loads. | Reuse a stale load or drop the final store while preserving the return value. |
| 17 | Add `sccp_loop_argument`, `global_indirect_write` and `global_local_name_collision`. Track global storage and the observer's arguments and call count. | Suppress a call, redirect a write or confuse local and global names. |

On a discrepancy, replay pass prefixes in order from the original module.
Record the first changed observable and its preceding good result. If a named
pipeline cannot be expanded faithfully, report the pipeline and leave the
individual pass unresolved. Test this diagnostic with an injected change
between two known passes. Keep invalid inputs, unsupported IR and resource
limits separate from wrong answers.

**Exit check.** Require the 17 named functions on all three IR versions,
including both branch choices and loop counts 1 through 4 where applicable.
Verify returns, observable memory and calls. Reject missing or duplicate
rows. Compare the same inputs against the existing harness and account for
every disagreement. Report native execution separately from interpretation.

### 2. Check floating-point results independently

- [ ] Start with the [cancellation fixture](../../test/opt/inputs/fast_math_cancellation.ll)
  and [its harness](../../test/opt/fast_math_cancellation_harness.c).
  Reuse the exact finite inputs, expected results and four fault controls.
  Compile the C harness with GCC and link it against locally emitted objects.
  Keep fast math disabled in the harness itself.
  Record any missing object support explicitly.
- [ ] Cross-check strict `f32` and `f64` rounding with independent bit
  patterns computed from integer significands and exponents. Cover both
  zero signs, subnormals, halfway cases and the stored intermediate value.
  Keep the project's expected fast-math transformations separate from strict
  arithmetic. Check that partial flags do not authorize the same rewrite.
- [ ] Next cover [extended negation](../../test/opt/inputs/extended_fneg.ll),
  conversions and fused multiply-add. Include infinities and NaNs only when
  the operation and flags permit them. Check NaN payloads only where specified.
  Include an input where a fused result differs from two rounded operations.

**Exit check for cancellation.** Match nine functions and 5,120 observations
per pipeline for `instcombine,dce` and the three accepted Zig release
pipelines. Detect all four altered results for the intended reason. Track
the later families separately and retain the existing FMA checks.

### 3. Find and reduce new failures

- [ ] Keep the [eight-seed default](../../tools/internal_generated.zig) and
  [weekly 32-seed run](../../.github/workflows/ci.yml) reproducible. Measure
  a 256-seed run before scheduling larger jobs. Record elapsed time, disk
  use, distinct IR digests, operation families and failures by stage.
- [ ] Target 2,048 seeds per night in eight disjoint runs of 256. Publish
  the starting seed for each run. Rotate ranges deterministically and verify
  coverage across wraparound. Respect the existing per-command limit and
  measure whether each job fits the current 30-minute CI budget before
  enabling the schedule. Split slow jobs into smaller ranges if needed.
- [ ] Compare the generator's answer, interpretations before and after
  optimization, and both executable routes. Preserve the first differing
  input, stage, expected and actual results during reduction. Extend reduction
  beyond neutral instruction pairs to branches, PHIs and calls.
- [ ] Replay the minimized case from empty caches. Promote confirmed defects
  to fixed tests with an independently reviewed answer. Report support gaps
  by first failing stage and affected programs. Keep expected rejections,
  newly lost support, timeouts and harness failures distinct.

**Exit check.** Account for every requested seed exactly once, report
duplicate programs separately and reject a missing run. Reproduce the same
failure on a smaller multi-block program. A reduction that changes the
failure into a crash, invalid IR or a different mismatch must fail.

## Integration and the Clang decision

For each case record revision, target, tool identities, fixture or seed,
input digest, mode, pipeline, stage, expected and actual observations,
process outcome and replay command. Keep the independent run isolated.
Run the existing external comparison separately on the same candidates.
Review every missed fault and every unaccounted row before changing defaults.

| When | Proposed use after qualification |
| --- | --- |
| Editing and review | Run focused internal checks and the existing gates required by change impact. |
| Nightly | Run the measured seed ranges and replay fixed regressions. |
| Weekly | Audit eligible suites against Clang 22 on a host with the integration tools. |
| Milestones and releases | Run full integration and the required ABI checks. Repeat backend rebuilds when relevant. |

Next, extend ABI and object checks for clobbered registers, stack alignment,
relocations and instruction constraints. Challenge each with a bad object or
assembly caller and require the specific diagnostic. Track each
[remaining external consumer](2026-12-12-independent-compiler-validation.md#external-consumers-that-still-need-coverage).
Move a comparison to audit-only status individually, after equivalent coverage
and fault detection, review of the paired results and a separate policy change.
Gate changes require fresh and cached Tier 3 qualification. Restore a comparison
if an audit exposes a missed defect. Removing host Clang from a check leaves
any dependencies on GCC, the patched Zig emitter or LLVM utilities to account for.

## Evidence and storage

Use `local-state/validations/independent-optimizer-validation-20261212/<batch>/<stage>`.
For this plan, `batch-00/docs-01` runs `zig build check-docs` and checks the
documentation inventory's formatting. The checker consumes its private build
and caches. Keep its command, result and log. Collect the workspace on
success or after recording a failure's diagnosis. No retained binaries.

For implementation, use separate [managed stages](../development_storage.md)
for each owner, replay, audit and integration. Declare producers, consumers
and exceptions in each stage's `retention.md` before launch. Save compact
reports and unique minimized failures in the evidence root. Use temporary
storage for generated sources, harnesses, executables, objects and caches.
Retain a pipeline only through its named consumers, release it after review,
collect at each idle boundary and record the receipt and remaining holds.
