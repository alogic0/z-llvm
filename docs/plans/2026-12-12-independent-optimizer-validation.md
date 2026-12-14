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

## Implementation and findings

The [replay and audit commands](../differential_testing.md#optimizer-audit-and-nightly-runs)
and [build targets](../../build.zig) implement the three tasks below.
The original comparison policy remains in force. The cycle adds focused
test evidence and changes no production code, gate membership or cache
contract. Use the existing validation tiers for any compiler fix.

- **Integer results.** The interpreter checks all 102 original invocations,
  six extra observations, 19 deliberate faults and a pass-prefix control.
  It reports 4,294,967,297 for the bit-32 fault where the historical
  truncation reported 1. The injected first change appears after
  `instcombine` with the preceding good result after `early-cse`.
- **Native scope.** The first cycle extracted two witness functions because
  the selector rejected the indexed GEP in `licm_load`. The
  [follow-up](2026-12-13-independent-optimizer-followup.md) enables the
  full module on both routes. The Clang 22 audit checks matching input and
  transformed IR digests, and shows that the original C harness misses
  all six swapped-argument and redirected-store faults.
- **Floating point.** Four cancellation pipelines pass 20,480 observations,
  80 extra halfway observations and 16 exact controls in total. The three
  release pipelines each pass 1,056 negations, 44 conversions and 32,784
  fused or separately rounded results. The reference audit also checks
  the original and transformed cancellation and negation IR with Clang.
- **Historical FMA finding.** The separate `frozen_fma` challenge finds
  2,051 disagreements in 8,192 seeded triples plus one reduced example.
  For 2⁻⁶⁰⁰ × 2⁻⁶⁰⁰ + 1, the exact product 2⁻¹²⁰⁰ lies below half an
  ulp at 1. The rounded result is `3ff0000000000000`. All four combinations
  of Clang and local main and helper objects returned `fff8000000000001`.
  The intrinsic tests pass the example. The [diagnosis and guarded replay](../evidence/frozen_fma_20261213.md)
  explain the overflow and preserve the original failing challenge.
- **Generator.** A local 256-seed run from `0xffffff80` crossed zero in
  232.527 seconds with 256 distinct IR digests, 32 programs per family
  and no failures. The final workspace scan measured 123,346,944 allocated
  bytes after driver cleanup. The signed-comparison control reduced 349
  bytes to 267, four blocks to three, three branches to one and one PHI
  to zero, and reproduced the same mismatch from empty caches.
  The local rehearsal for UTC day 20800 passed 2,048 seeds with 2,048
  distinct IR digests and 256 programs per family. Its eight concurrent
  jobs took 242.844 to 243.832 seconds each using a prebuilt provider.
  With one report omitted or repeated, the checker rejected the run.
- **ABI and objects.** The default native suite checks 35 programs,
  337,212 observations, 36 traps and 30 controls. Separate checks catch
  RBX and R12 clobbers, misaligned stack entry, the wrong relocation
  addend, a damaged call opcode and a nonzero variadic vector count.

The isolated Debian run used Zig 0.17.0 without network access, host
compilers or LLVM utilities. It passed the Zig-only checks and weekly
32-seed range. The GCC-backed checks and Clang audit run on the integration
host separately. The host passed 2,598 unit tests, 81 structural tests,
60 mandatory ABI comparisons and the existing 11-fixture optimizer suite.
The [hosted qualification](https://github.com/alogic0/z-llvm/actions/runs/49128020107)
passed all 11 jobs before enabling the [nightly schedule](../../.github/workflows/optimizer-nightly.yml).

## First change

**Catch an error in the upper half of a 64-bit result.** In
[`unsigned_spelling_mul`](../../test/opt/inputs/optimizer_correctness.ll),
the product of two all-ones values modulo 2⁶⁴ is 1. The
[original interpreter check](../../tools/internal_ir.zig) truncated that result
to 32 bits. In the review probe, both pipelines passed all five checks
with either 1 or `0x0000000100000001` in the folded IR. The
[existing C harness](../../test/opt/optimizer_correctness_harness.c) checks
all 64 bits.

- [x] Add a test that changes only bit 32 of the folded result in a temporary
  copy. Show that the old comparison accepts it and the new one reports the
  exact wrong value. A syntax error or failed compilation cannot satisfy it.
- [x] Return the declared width and all result bits from the interpreter.
  Preserve the existing `i32` entry point for behavioral and generated tests.
- [x] Add the `zig build test-optimizer-internal` target. Start with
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

The unchanged C harness passed both faulty programs in the review. It checks
the observer's call count and sum, and `escaped_pointer` always points to
its original cell. Run two extra checks on each IR version with the
interpreter and a separate native caller. Inject each fault in a temporary
copy and require the specific mismatch below.

- For `sccp_loop_argument(n)`, require exactly `n` calls to `optimizer_observe`
  with arguments `(i, 7)` in order for `i = 0` through `n - 1`. Swapping the
  arguments at `n = 1` must report `(7, 0)` instead of `(0, 7)` even though
  the result stays 7.
- Set the original cell to 1, rebind `escaped_pointer` to a second cell
  initialized to 42, call `global_indirect_write(-3)` and restore the pointer.
  Check the return, original cell and second cell in that order. Expect
  `(1, 1, -3)`. A direct store to `@escaped_cell` must expose `(-3, -3, 42)`.

On a discrepancy, replay pass prefixes in order from the original module.
Record the first changed observable and its preceding good result. If a named
pipeline cannot be expanded faithfully, report the pipeline and leave the
individual pass unresolved. Test this diagnostic with an injected change
between two known passes. Keep invalid inputs, unsupported IR and resource
limits separate from wrong answers.

**Exit check.** Require all 34 original invocations per IR version across
17 functions. Ten functions run once, two run for both branch choices and
five run for each `n` from 1 through 4, with `-3 * n` passed to
`global_indirect_write`. Match all 102 interpreter rows by IR version,
function and input. Reject missing, duplicate or unexpected rows.
Verify returns, observable memory and ordered calls. Report the two extra
checks and their fault controls separately from the 102 rows. Keep the
unchanged C harness as an aggregate comparison on the original inputs.
Report native execution separately and investigate every disagreement.

### 2. Check floating-point results independently

- [x] Start with the [cancellation fixture](../../test/opt/inputs/fast_math_cancellation.ll)
  and [its harness](../../test/opt/fast_math_cancellation_harness.c).
  Reuse the exact finite inputs, expected results and four fault controls.
  Compile the C harness with GCC and link it against locally emitted objects.
  Keep fast math disabled in the harness itself.
  Record any missing object support explicitly.
- [x] Cross-check strict `f32` and `f64` rounding with independent bit
  patterns computed from integer significands and exponents. Cover both
  zero signs, subnormals, halfway cases and the stored intermediate value.
  Keep the project's expected fast-math transformations separate from strict
  arithmetic. Check that partial flags do not authorize the same rewrite.
- [x] Next cover [extended negation](../../test/opt/inputs/extended_fneg.ll),
  conversions and fused multiply-add. Include infinities and NaNs only when
  the operation and flags permit them. Check NaN payloads only where specified.
  Include an input where a fused result differs from two rounded operations.

**Exit check for cancellation.** For `instcombine,dce` and each of the three
accepted Zig release pipelines, first require exit 0, empty stderr and the
exact harness summary for nine functions and 5,120 observations. Rerun each
executable once per fault (16 controls total). Each must exit 1 with empty
stdout and exactly one newline-terminated stderr line matching the harness
format `fastmath-cancellation kind=K input=0 fault=F actual=A expected=E`.

| Fault F | Kind K | Altered observation at positive zero | Actual A | Expected E |
| ---: | ---: | --- | --- | --- |
| 1 | 0 | `fast_cancel64` return | `0000000000000001` | `0000000000000000` |
| 2 | 5 | `strict_cancel64` return | `0000000000000001` | `0000000000000000` |
| 3 | 4 | `fast_shared64` stored sum | `4270000000000001` | `4270000000000000` |
| 4 | 8 | `fast_cancel32` return | `0000000000000001` | `0000000000000000` |

Test that the checker rejects a matching fault number with the wrong kind,
input, bits or extra output. Track later families separately and retain the
existing FMA checks.

### 3. Find and reduce new failures

- [x] Keep the [eight-seed default](../../tools/internal_generated.zig) and
  [weekly 32-seed run](../../.github/workflows/ci.yml) reproducible. Measure
  a 256-seed run before scheduling larger jobs. Record elapsed time, disk
  use, distinct IR digests, operation families and failures by stage.
- [x] Target 2,048 seeds per night in eight disjoint runs of 256. Publish
  each run's starting seed and count before launch. Rotate ranges
  deterministically modulo 2³².
- [x] Measure each hosted job against the 30-minute CI
  budget before scheduling. Split slow jobs while preserving the planned
  seed set and the 256-seed limit per command.
- [x] Count only generated programs toward seed coverage. Report historical
  fixtures, captured samples, fault controls and reduction replays separately.
  Record each seed's start, then its outcome and any failing stage. After
  an interruption, distinguish unfinished seeds from those never started.
- [x] Compare the generator's answer, interpretations before and after
  optimization, and both executable routes. Preserve the first differing
  input, stage, expected and actual results during reduction. Extend reduction
  beyond neutral instruction pairs to branches, PHIs and calls.
- [x] Replay the minimized case from empty caches. Promote confirmed defects
  to fixed tests with an independently reviewed answer. Report support gaps
  by first failing stage and affected programs. Keep expected rejections,
  newly lost support, timeouts and harness failures distinct.

**Coverage check.** Require one terminal outcome per requested seed in its
assigned run. Reject missing, partial, interrupted or failed runs. Reject
duplicate or unexpected seeds. Report repeated IR digests separately. Test
a range that wraps through zero. Removing generated seed 0 must fail even
with both historical fixtures present.

**Reduction check.** Start with a failing multi-block program without neutral
instruction pairs. For example, add two paths that feed the same value into
a PHI before the existing signed-comparison fault. Require a smaller
multi-block reproducer with fewer branches, PHIs or calls. Count these in
both input modules before optimization. Verify that the reduced program is
defined and reproduces the same first differing input, stage and values
from empty caches. Reject invalid IR, crashes, timeouts and other mismatches.

## Integration and the Clang decision

For each case record revision, target, tool identities, case origin,
fixture or seed, function, input index, fault ID, mode, pipeline, stage,
expected and actual observations, process outcome and replay command.
Keep the independent run isolated. Run each existing external comparison
separately on the same candidates. Match the input digest and, for optimized
cases, the transformed IR digest before pairing results. Report observations
that only one harness exposes.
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
The plan review uses these stages in `batch-00`.

| Stage | Producers and consumers |
| --- | --- |
| `docs-01` | The original documentation check used its own build and caches. |
| `integer-plan-review-01` | The interpreter checked the changed product in both pipelines. The C harness and a Zig caller ran the same clean and altered Clang objects for the call and store witnesses. |
| `fp-review-01` | The GCC harness ran all four locally optimized objects without injected faults. |
| `docs-02` | Check the revised plan with `zig build check-docs` and verify its fault table against the GCC harness on all four pipelines. The checker and test runs consume temporary Zig source, IR, objects, executables and private caches. |

Keep commands, tool identities, logs, results and collection receipts. Collect
each workspace on success or after recording a failure's diagnosis. No
retained binaries or replay pins.

For implementation, use separate [managed stages](../development_storage.md)
for each owner, replay, audit and integration. Declare producers, consumers
and exceptions in each stage's `retention.md` before launch. Save compact
reports and unique minimized failures in the evidence root. Use temporary
storage for generated sources, harnesses, executables, objects and caches.
Retain a pipeline only through its named consumers, release it after review,
collect at each idle boundary and record the receipt and remaining holds.

Implementation uses `batch-01` under the same evidence root. Each of
`integer-*`, `floating-*`, `generated-*` and `integration-*` builds its own
test drivers. Their unit tests, native callers and fault controls consume
the temporary modules, objects, executables and caches. The `sweep-*` runs
measure the generated corpus and check the range reports. The `audit-*`
runs pair the independent and external checks on the same inputs. Keep
the command results, compact reports, timing and disk observations, tool
and input identities, failure diagnostics and collection receipts. Each
stage closes after its checks. Use fresh roots for retries and collect
failed work only after diagnosis. No new binary pins or shared pipelines
are planned.
