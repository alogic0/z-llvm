# Finding compiler bugs without Clang 22

Proposed December 12, 2026, against `662bda84` for baseline `x86_64-linux-gnu`.
The [validation tiers](../validation_tiers.md) and existing acceptance counts stay in force.

## Implementation status

The [independent checks](../differential_testing.md#independent-executable-checks)
are available with `zig build test-internal -j2`. The daily path needs no
host Clang. The [Debug CI job](../../.github/workflows/ci.yml) runs the
integer checks with only Zig and `env` on PATH, then restores the host tools
for the GCC-backed ABI, optimizer fixture and floating-point checks and the
system libm comparison. The weekly job extends the seed range.
The existing differential gates still decide integration acceptance.
The [follow-up plan](2026-12-12-independent-optimizer-validation.md) covers
optimizer regressions, floating-point results and larger generated runs.

### Comparison on December 12

The isolated run used the local Debian trixie-slim image with networking
disabled, read-only sources, Zig 0.17.0 and fresh caches. It built a stripped
Debug provider with SHA-256 prefix `7e351b6c681b`. The binary had no dynamic
section. The container had no Clang, GCC, LLVM inspection tools or prebuilt
provider. An explicit audit failed with the required missing-Clang diagnostic.

| Evidence from batch-01 | Result |
| --- | --- |
| Isolated behavioral suite | All ten functions in eight programs, 6,528 original observations plus six witnesses on each route. The suite took 11.131 s. A warm nested-only run took 1.679 s. |
| Same candidate objects, Clang audit on the host | All 6,528 original answers matched. The original harness caught 21 of 24 mutations. The two new inputs caught the three nested-call misses. The internal path also caught both optimized-IR mutations. The audited suite took 15.807 s. |
| Deterministic discovery | Eight generated programs and both historical rejections passed 480 checks per route. Five direct calls also passed on the original captured Zig object. The signed comparison control reduced from 539 to 349 bytes with the same input and wrong value. The broader sweep starts at `0x5eed1234` and covers 32 consecutive seeds. |
| Support inventory | The controlled scalable vector fails at parsing. The pinned C capture has five functions. Lowering rejects PHIs in `limb_intrinsics_140`, `limb_intrinsics_200` and `limb_intrinsics_256`, and an allocation in `limb_intrinsics_495`. One remaining function emits in diagnostic mode. No C execution credit is assigned to this capture. |
| Native drivers | The three isolated memory families checked 258,342 values and 36 expected traps. Including the host ABI drivers gives 337,212 observations across 35 runs, with 19 additional negative controls. Count these totals once. |
| Pinned upstream programs | The existing local provider passed the unchanged Zig hello and C quiet/show cases in all three modes. All nine processes matched their manifests. These checks still require the patched emitter at `1c08b09d1` and GCC. |
| Separate Aro route | The pinned preview 2 Aro frontend and the current provider passed all 72 month-to-seconds observations on unchanged musl source. Zig and `env` were the only tools on PATH. |
| Existing tests | The 2,598 unit tests passed. The mandatory ABI differential matched 60 cases across the three harness modes with the matching sparse Zig source checkout and pinned stage4. |
| Held-out toolchain challenge | Stock Zig native Debug produced low bits 4 and overflow flag 0 for the wide input. The expected flag is 1. The explicit challenge failed as designed and contributes no `z_llvm` observations. |

The first batch stopped below the [20 GB admission threshold](../retention_headroom_policy.md#headroom).
The follow-up batch uses the same compiler sources and additional explicit
test cases. No mandatory comparison has been retired.

### Expanded execution checks

The independent [native checks](../differential_testing.md#independent-executable-checks)
are explicit cases under `test-native-internal`. The host-built ReleaseFast
provider at `58a4b0b2` had SHA-256 prefix `67b758bfbc6e`. The follow-up
results below are separate populations. Some overlap the default tests.

| Evidence from batch-02 | Result |
| --- | --- |
| `registry-01` | All 237 named populations ran through direct and optimized objects in each of three modes. All 1,422 executions matched the drivers, covering 69,588 ownership rows and 120,865,908 observations. Twelve extra runs passed 36 guard checks. The runtime PATH contained GCC, the assembler and linker. No Clang object was required. |
| `focused-01`, iteration 12 | Six pinned Zig programs and two C programs passed all 162 executions. Each mode includes 46 JSON inputs, nine with expected errors. The comparator rejected 552 altered results. The five startup-based Zig programs need reachable selection to include their callees. The historical frontend and linker dependencies remain. |
| `focused-01`, iterations 11 and 15 | With the fixed G2 driver and host-built provider, unchanged upstream `cat` matched the six original byte streams, including the second stdin read at EOF. The isolated dry run also passed the behavioral and generated checks. |
| `focused-01`, iterations 16–19 | All 2,598 compiler tests, 81 structural tests, 60 ABI comparisons and the default internal suite passed. The optional paths rejected a changed `cat` source, wrong mode, misplaced filter and unknown population. |

These checks cover the registered driver workloads. The existing differential
suite also tests environment-based module selection, weak aliases, invalid
module inputs and reference substitutions. Retain those checks and periodic
external comparisons. Agreement with a driver alone can miss a faulty expectation.

### Tier 3 comparison

The two serial runs used a clean checkout of `58a4b0b2`, the pinned stage4
and LLVM 22. Both passed all 17 gates. The fresh run took 60 min 30 s with
three real-row cache misses. The cached run took 52 min 37 s with three
hits. The [version 5 comparator](../validation_tiers.md) matched all 1,676
records in the original logs. It accepts each run's own managed report
directory and preserves the case name. Checks with a stale path and a
renamed case both failed as expected.

A server restart interrupted the host launchers for the fresh run and first
provider build. The original containers continued. Separate recovery records
identify both containers and images, confirm exit zero and preserve the
original canceled launcher receipts. Other work ran concurrently, so these
times do not establish a performance difference.

### Rebuilding the provider

Keep the [G2.1 driver and libraries](../install_toolchain.md#build-from-the-pinned-sources)
fixed. Start with the published provider from `b2fc2e87`. Build the provider
from `58a4b0b2` three times, each time using the preceding executable.
Use fresh local and global caches for every generation. The driver, source and
provider paths inside the container stay fixed. The builds use the native
linker and have no host Clang or LLVM tools. Process traces check both
optimization and object emission for the application and compiler runtime.

To repeat one generation, use absolute paths. Set `sdk` to the G2.1 SDK,
`previous` to the incoming provider and `work` to an empty managed workspace.
Build in the pinned backend checkout. Run the tests from the checkout
containing the new cases, with `ZIG_SOURCE_DIR` at Zig revision `bd0e36fa`.

```sh
"$sdk/bin/zig" build install -j1 -Dtarget=x86_64-linux-gnu -Dcpu=baseline \
  -Doptimize=ReleaseFast -Dstrip=true -Dzllvm-object-provider="$previous" \
  --prefix "$work/prefix" --cache-dir "$work/local" --global-cache-dir "$work/global"
```

```sh
export ZLLVM_EXE="$work/prefix/bin/z_llvm" ZLLVM_G2_SDK="$sdk"
zig build test-native-internal -- --case g2_cat
zig build test-behavioral-internal test-generated-internal -j2
```

Each rebuilt provider produced the same `cat` executable from empty caches
(SHA-256 prefix `4eee27c95e5a`). All six I/O cases passed each time.
The `programs-01` through `programs-03` records keep each provider's
behavioral and generated results separate from the host-built results.

The first two builds differed in seven compiler functions and two runtime
routines with aliases. The second and third compiler objects matched byte
for byte, including all 172,118 relocations. The installed executables had
identical loadable segments. Their only differences were 252 bytes in the
names of 28 local runtime symbols in `.strtab`. The full file hashes differ.
This comparison covers the backend with a fixed Zig driver.

### External consumers that still need coverage

| Invocation or consumer | What stays in force |
| --- | --- |
| `behavioral-diff`, also called by `generated-scalar-diff` and the integrated executable runner | `clang-22` at `-O3`, `-O2` and `-Oz`, the original 272 inputs and an identical Zig driver on both sides. The scalar comparisons also use `opt-22` and optional `lli-22`. |
| `memset-diff`, `memcpy-diff`, `byte-loops-diff` | The three original harnesses, direct and release objects, protected storage, bytes, return values and traps. Keep `opt-22` verification and `clang-22` reference binaries during migration. |
| `optimizer-correctness`, `compilation-contract`, `compare-opt` | Optimizer fixtures still use Clang for original and transformed code, including floating point and serialization. The compilation contract uses a Clang `-O0` control. Exact optimizer output and verifier comparisons use `opt-22`. The [follow-up checks](2026-12-13-independent-optimizer-followup.md) cover all 11 fixtures, with test-only IR adaptations in four. |
| `abi-differential`, `execution-breadth-controls`, FMA canary | The ten-function cohort requires patched stage4, `zig cc`, the host linker and LLVM 22 nm, objdump and readelf. Keep substitution, clobber, write, timeout, panic and signal controls. Compiler-core controls still compile deliberately wrong IR with Clang. The FMA driver still links with contraction disabled. |
| `upstream-c-program`, `input-program`, `real-program` and the native registry | Preserve pinned sources and all named modes, byte streams, input sets and statuses. C and JSON-dump use Clang object references, the Zig route uses the stage4 LLVM reference, and the native registry still compares its full population. The optional `upstream_programs` check uses manifest answers for eight programs with the historical frontends. |
| Fixed baselines and whole-compiler diagnostics | Baselines resolve `clang-22` for `-O3` timing. The whole-compiler driver still needs the Clang `-O2` object and a host C linker. [Preopt workloads](../../tools/validation/preopt_program_workloads.zig) also invoke `/usr/lib/llvm-22/bin/clang` directly at `-O3` or `-Oz`. Restricting PATH alone cannot qualify those checks. |

## Original rollout

**Make the eight behavioral programs runnable without Clang first.** Give them
independent expected answers, deliberately break the code they check, then
expand the inputs until the suite detects each fault. This lets us improve
coverage immediately while keeping LLVM 22 available to audit the new checks.

The [isolated CI checks](../../CONTRIBUTING.md) already work without a host
LLVM installation. The next investment is executable testing. Spend the first
two cycles on the behavioral suite and on finding new failures. Build a small
IR interpreter once we know which cases need it. Switch each integration
check only when its replacement demonstrates what it can detect.

## What to deliver first

Start with [nested calls](../../test/behavioral/nested_calls.ll). The result is
`(trunc(x / 16) XOR y) + trunc(y / 16)`, with division toward zero and a
wrapping 32-bit sum. The [harness](../../test/behavioral/harness.zig) restricts
`y` to 0 through 15 to keep a different program's loop short. The second call
therefore contributes zero on every input. Even a perfect reference compiler
would miss a dropped result here.

| Input | Correct result | Result if the second term is lost | What the case checks |
| --- | ---: | ---: | --- |
| `x = 0, y = 15` | 15 | 15 | Existing upper boundary |
| `x = 0, y = 16` | 17 | 16 | First positive nonzero quotient |
| `x = 0, y = -17` | -18 | -17 | Negative quotient with a remainder |

To reproduce the gap, change `%sum = add i32 %a, %b` to
`%sum = add i32 %a, 0` in a temporary copy. Keep both calls. Compare the
original and altered objects through the same harness, then add the two new
inputs **only to the nested-call case**. Keep the loop bound and the original
input order intact. Count new observations separately.

**Pilot result.** With the existing local provider (`7ae3dd4b…` SHA-256) and
a native Zig 0.17.0 Debug harness, the original and altered programs agreed on
all 272 existing inputs. Both extra inputs exposed the change exactly as
shown above. This demonstrates a gap in test inputs. The fault was deliberately
introduced in the fixture. The run covers one harness configuration and earns
no release-mode credit. See `batch-00/example-02/probe.log` under the evidence
root below. An earlier capture overwrote part of the first line and was discarded
from the comparison.

## 1. Give the behavioral suite independent expected values

Add `zig build test-behavioral-internal` to [`build.zig`](../../build.zig)
using Zig 0.17.0. Keep the current
[`behavioral-diff`](../../tools/run_behavioral_diff.zig) entry point and its
callers in the generated scalar and integrated executable suites unchanged.
Start with `--case nested_calls`. Once the new check detects the dropped
result, expand to the remaining seven cases.

1. **Separate execution from the source of expected values.** Share fixture
   selection, input order, object emission, ownership checks and process
   capture. Preserve `--case` for reproducing a single failure. The internal
   path must work without looking up Clang or reading a previous Clang run.
2. **Write small Zig models for the four fixed programs and four generated
   seeds.** Compute each expected value in the test runner, outside the
   executable under test. Use explicit bit widths, wrapping operations and
   signed division toward zero. Check the models against hand-worked boundary
   cases. Keep production folding, lowering and encoding helpers out of them.
3. **Test the checker with deliberate faults.** Change only the candidate
   in temporary copies. Drop the second call's contribution, replace division
   by eight with an arithmetic shift on `-9`, lose a loop store, omit a live
   operand and corrupt the upper bits of a zero-extended result. Give each
   fault a named witness input. Require a successful build and a specific
   wrong value on that input. A crash, timeout or unrelated compilation error
   fails the control.
4. **Prove both paths cover the original cases.** Compare ordered results
   for each input, exit status, stderr, function identities and selection
   owners. Check that removing or duplicating a row fails. On disagreement
   save the input, both answers, IR, pipeline and tool identities for diagnosis.

**Exit test.** Preserve all 8 programs × 3 harness modes × 272 inputs =
6,528 original observations, with zero fallback functions. Detect every named
fault and report the extra witnesses separately. Measure elapsed time for a
single case and the suite. Add the internal target to isolated CI after it
passes on a clean host. These modes build the harness around a direct object.
Testing the local release optimizer requires a separate run.

## 2. Find new bugs and missing support

Build a deterministic generator and a reducer together. Grow the
[existing generated tests](../../tools/run_generated_scalar_diff.zig) from
fixed identities to short, typed programs. Start with integer widths near
byte and word boundaries, signed comparisons, casts, carry and overflow.
Then combine branches, simultaneous PHIs, nested calls, initialized stack
memory and register pressure. Generate valid shifts, safe division, bounded
loops and initialized reads. Initially generate combinations with simple
known answers. For example, split an unsigned integer into two halves and
reconstruct it across a call. Compare with the original bits. Vary which
half survives in a register and which spills, and verify the emitted code
actually exercises each intended case.

Keep two lists of results for the same pinned corpus.

| Question | What to record | What to do next |
| --- | --- | --- |
| Did accepted code produce the right answer? | Input, seed, mode, actual pass list, result bits, observable bytes, termination and owner. | Reduce the first mismatch and add a permanent executable regression. |
| Where does support stop? | First failure at parsing, verification, optimization, lowering, object emission, linking or execution. Separate unsupported features, invalid input, insufficient model coverage and runner failures. | Group by operation, type and diagnostic. Rank by affected real functions and programs. |

Replay the [retained rejections](../../test/behavioral/rejections/) on the
current build before classifying them. Add a fixed sample of actual Zig and C
inputs. Keep expected rejections visible. Fail on a newly lost accepted case,
an unexpected fallback or an unaccounted input. Report the number of distinct
programs executed separately from the number of values checked. Rank silent
wrong answers ahead of explicit rejections. Keep test infrastructure failures
separate from compiler defects. One [earlier i65 fixture](../evidence/runtime_integer_storage.md)
needed a corrected store before it could test the compiler.

**Exit test.** Replay a seed and obtain the same program and result. Reduce a
deliberately failing multi-block case to a smaller, defined program that still
fails for the same reason. Demonstrate that an injected unsupported operation
appears at the right stage in the report. Use a fixed, quick set on each edit
and a broader recorded seed range in scheduled runs. Promote discoveries into
the fixed set.

## 3. Check optimization independently of machine code

Build a small interpreter in Zig once generated programs outgrow hand-written
models. Start with the operations in the eight behavioral programs. Read a
restricted typed representation with an independent decoder for the accepted
textual subset. For generated cases, also evaluate the original typed program
before printing IR. This gives a check on parsing and serialization. Keep the
interpreter independent of the production parser, constant evaluator, optimizer
and backend. Check its results against the models from step 1 and exhaustively
enumerate small integer domains.

For each supported input and pipeline, save four observations.

| Observation | Comparison that narrows the failure |
| --- | --- |
| Interpret the original IR | Compare with the hand model or the generator's expected result. Resolve disagreements before blaming the compiler. |
| Interpret the serialized optimized IR | Compare with the original result. Replay pass prefixes to find the first change. |
| Execute the direct object | Compare with the original interpretation to test lowering and execution. |
| Execute the optimized object | Compare with the optimized interpretation to catch code generation errors exposed by a transformation. |

Run the [IR verifier](../ir/verifier.md) before and after optimization. Add
rejection tests for malformed PHIs, non-dominating uses and mismatched operand
types. Keep those results separate from execution. Model memory as bounded
objects with initialized bytes. Include a step limit and explicit outcomes
for unsupported semantics, invalid inputs and exhausted limits. Restrict
equality checks to deterministic, defined cases. Leave poison, undef,
atomics and floating-point exceptions outside the initial subset.
If a required case leaves the subset, keep its
existing reference and report the gap.

**Exit test.** Catch a wrong signed comparison and a wrong PHI incoming value
in optimized IR even when no native code runs. Catch an independently altered
object result with both interpretations unchanged. Reuse the
[optimizer regressions](../roadmap/optimizer_review_repairs.md) as the next
inputs. Extend the interpreter only for recorded gaps that recur.

## 4. Migrate the remaining checks by purpose

Inventory each actual invocation, including absolute paths, nested build steps
and negative controls. Record the fixture, mode, consumer, observable behavior
and remaining tool dependencies. Start with rows that already calculate their
own answers. Keep the existing [differential suites](../differential_testing.md)
running during migration.

| Order | Existing coverage | Investment and condition for switching |
| --- | --- | --- |
| 1 | [Native canaries](../../tools/validation/native_canaries.zig), memcpy, memset and byte loops | Run each local route against the driver's independently computed values. Preserve protected pages, exact bytes, return pointers, traps, clobber checks and all existing fault controls. Audit how the C driver is built. |
| 2 | [Optimizer correctness](../../tools/run_optimizer_correctness.zig) and generated scalar tests | Replace Clang execution one supported fixture at a time using step 3. Keep structural expectations for required transformations. Track `opt-22` verification and exact output comparisons separately. |
| 3 | [ABI differential](../../tools/run_abi_differential.zig), [object checks](../../tools/validation/object_contract.zig) and [negative controls](../../src/distribution_execution_breadth_gate.zig) | Extend the existing ELF reader. Use independent assembly callers and callees to check registers, stack alignment, returns and relocations. Require the intended rejection for corrupt objects and wrong symbols. Add instruction decoding only for specific uncovered checks. |
| 4 | [C programs](../../tools/validation/upstream_c.zig), upstream Zig behavior and self-rebuild | Preserve pinned sources, named outcomes including skips, process streams and exit status. Qualify the [Aro C route](../evidence/direct_c_sdk_x86_64.md) separately from the historical emitter. Run both rebuilt generations on the same real workloads with independent expected outputs. |

Defer a complete LLVM interpreter, general disassembler and broad floating-point
model. Keep specialist comparisons such as the [FMA bitwise check](../../tools/codegen_canary_shared.zig)
until an independent replacement handles their full contract. A reproducible
self-build can still reproduce the same compiler error.

## 5. Decide when Clang can become optional

Distinguish three milestones. The first removes the host `clang-22` executable
from daily checks. The second makes all required correctness decisions from
project-owned expectations. The third verifies that the entire validation
toolchain can run without LLVM or Clang. A stock Zig backend, `zig cc`, a host
`cc` alias, LLVM inspection utilities or a pinned stage4 emitter may still
carry those dependencies after the first milestone.

For each suite, compare the old and proposed checks on the same source, target,
fixtures, modes, seeds and deliberately faulty candidates. Publish the case
identities, missing checks, faults caught by each side, unexpected passes,
elapsed time and remaining tools. Investigate disagreements with a reduced case
and an independently derived answer. A previously caught fault that escapes,
a missing row or an unexplained disagreement blocks that switch.

Use a separate set of historical failures to challenge the replacement after
its models are written. Include [the signed wide-multiply case](../evidence/native_debug_correctness_20261203.md)
as a Zig toolchain regression. Its low 128 bits were correct even though the
overflow flag was wrong. Check both fields and keep the Zig native backend
result separate from `z_llvm` coverage.

Run the proposed path in an isolated environment containing only declared
tools and fresh caches. Check actual subprocesses and linked dependencies,
including absolute paths. Verify that the explicit external comparison still
fails clearly when its tools are absent. Never report skipped comparisons as
passes.

Keep `zig build test` and all 17 `distribution-all` gates intact during the
pilot. Follow the [change-impact rules](../validation_tiers.md#change-impact-routing)
throughout. Gate infrastructure changes require the fresh and cached Tier 3
comparison. Review the paired results before switching defaults. Update the
validation policy, build targets, CI and contributor instructions together.
Keep historical reference records separate. Retain opt-in LLVM comparisons
for periodic audits and new feature families. If an audit finds a missed bug,
restore the affected comparison until an internal regression catches it.

## Evidence and storage

Use `local-state/validations/independent-compiler-validation-20261212/<batch>/<stage>`.
For this proposal, `batch-00` covers a small nested-call example and the
documentation check in separate stages. The example uses the existing local
provider, Zig 0.17.0 and temporary copies of the fixture. The comparison consumes
both executables and their output. The documentation check consumes its own
temporary checker and caches. Only the plan and its index entry are source changes.

For implementation, give each attempt a fresh stage and record the producers,
consumers and exceptions in its `retention.md` before running
[`tools/run-validation`](../development_storage.md). Use `--command` for scripts.
Keep commands, outcomes, timings, input and tool identities, coverage differences
and minimized failures under `ZLLVM_RUN_ROOT`. Generate temporary sources,
objects, harnesses, executables and private caches under `ZLLVM_TEMP_ROOT`.
Use pipeline retention only across named consumers such as replay and reduction.
Keep failed work through diagnosis and record its disposition. Release successful
work after its last consumer, collect at each boundary and retry deferred
collection when idle. Record the collection receipt and reasons for remaining
roots. No new replay pins are planned. Existing baselines and holds keep their terms.

Implementation uses `batch-01` under the same suite. The inventory stage
records current rejections and optimized inputs for the test authors. Focused
development uses private compiler caches and disposable harnesses shared by
each suite's compile, test, diagnosis and replay steps. Qualification uses
fresh builds, independent executions, fault injections and reference comparisons.
Each stage keeps its commands, results and diagnostics, releases its temporary
products after the last comparison and records the collector outcome. Existing
installed compilers remain inputs. The temporary sparse checkout supplies the
pinned upstream sources for ABI, Zig and C execution. The Aro comparison
uses a temporary extraction of the previously accepted C SDK preview 2.
Its frontend and calendar source are inputs to the three temporary builds.
The clean container
uses an already available local image, a read-only Zig distribution and
read-only project inputs. No new retained binary or cross-stage
dependency is planned.

In `batch-02`, retain the first serial workspace for the cached pass, the
focused and registry consumers of the local provider and the log comparison.
Use isolated source trees so the stage4 fixture matches its pinned Zig revision.
Keep the G2.1 driver fixed and retain three successive provider builds
through the execution checks and ELF comparisons. Preserve their build
commands, process traces, program results, hashes and comparison records.
The comparison tool tests, documentation checks and unit tests each use
private scratch space. Release temporary compilers, objects and caches
after their last consumer. Record the disposition of failed attempts and
collection receipts in the batch directory.
