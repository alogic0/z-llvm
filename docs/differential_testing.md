# Differential testing and generated coverage

The project has separate optimizer and backend comparisons. Their populations
and transformation owners must remain explicit; see [current architecture](architecture.md)
and [pipelines](passes/pipelines.md).

The compiler-core execution cohort now includes `ascii.isAscii` within the
unchanged 100-row selector-v3 population. Its independent bit-mask oracle checks
all 256 byte inputs and the entire ordered result transcript in each release
mode. The [focused evidence](evidence/ascii_execution_20261102.json) records 768
matching observations and six rejected constant-result implementations.
Schema-3 cohort records distinguish five executed functions from their input
observations: 256 for ASCII and one for each retained constant method. Accepted
counters retain five in the
[current acceptance](evidence/scalar_startup_acceptance_20261103.json): the serial
run passes all 17 subgates on the unchanged 100-row selection. The earlier
fresh/cached infrastructure pair remains separate evidence.

| Runner | Local path | Independent reference and boundary |
| --- | --- | --- |
| `zig build compare-opt` | Named optimizer fixture/pass pairs. | Normalized LLVM `opt-22` output for equivalent rows; local golden output for explicitly conservative/preservation rows. |
| `zig build optimizer-correctness` | 11 fixtures, including 17 integer functions checked after the focused optimizer pipeline and `release-o3`. | LLVM 22 reference execution plus explicit expected values. LLVM verifies the transformed IR and Clang compiles it at `-O0` to isolate optimizer behavior from local codegen. |
| `zig build behavioral-diff` | Local object emission from unoptimized LLVM IR; every function must have composed selector ownership. | LLVM objects from the same source with independent optimization, linked with the same harness. Reference/harness modes do not select local optimizer passes. |
| `zig build generated-scalar-diff` | Six scalar identity comparisons, two rejection cases, optional execution smoke, then the behavioral suite. | `opt-22`, optional `lli-22`, and the behavioral suite's independent LLVM reference. |
| `zig build real-program -- --output-root=local-state/validations/<new-run>` | An unchanged, hash-pinned upstream Zig program through local preopt optimization and object emission in three release modes. | The pinned Zig LLVM route, exact stdout, stderr and exit status. IR construction, the system linker/CRT and libc remain external dependencies. A failed stage earns no execution credit. |
| `zig build upstream-c-program -- --output-root=local-state/validations/<new-run>` | Zig's unchanged C compiler fixture, local memory/release pipelines, local objects, two argument cases per mode. Separate pointer/length memory canaries use direct and release routes. | LLVM 22 compiles the identical inputs; exact stdout/stderr/status, integer-call/heap checks and pointer/length field/guard checks. C sanitizers are disabled; this does not establish Zig startup support. |

## Independent executable checks

Use `zig build test-internal -j2` on Linux x86-64. The controller checks
answers outside the program under test. Unit, generated, behavioral and
integer optimizer checks run with Zig 0.17.0 and `env` on PATH. The additional
optimizer fixtures, floating-point and native ABI suites also need GCC,
GNU binutils, development headers, libm and libc for C and assembly drivers.
They reject Clang posing as GCC.

| Command | What a passing run establishes |
| --- | --- |
| `zig build test-internal-unit` | Boundary answers, exhaustive four-bit arithmetic, invalid SSA and memory, resource limits, replay, transcript and reduction checks. |
| `zig build test-optimizer-internal` | The original module and two optimized versions agree on all 34 original invocations per version. The interpreter checks nine folds, full-width results, calls and memory, six extra checks, 19 fault controls and a pass-prefix diagnostic. |
| `zig build test-optimizer-native` | A Zig caller runs all 17 functions before and after both transformations. It checks full-width results, ordered arguments, memory and a rebound global pointer, including six altered modules. |
| `zig build test-optimizer-fixtures` | The unchanged GCC harnesses run eight additional fixtures. The [coverage table](plans/2026-12-13-independent-optimizer-followup.md#fixture-coverage) separates 16 direct programs from 19 using temporary IR adaptations. Both routes check eight injected faults. |
| `zig build test-floating-internal` | Four cancellation pipelines each pass 5,120 harness observations, 20 extra observations and four exact fault diagnostics. Three accepted release pipelines check extended negation, conversions, fused and separately rounded results. |
| `zig build test-behavioral-internal` | All eight cases agree with independent models and the [bounded interpreter](ir/README.md#independent-integer-interpreter) before and after `release-o3`. Direct and optimized objects each run 6,528 original inputs and six extra witnesses across three harness modes. |
| `zig build test-generated-internal` | Eight seeded programs and two historical rejections each execute 48 input pairs per route. Five more direct calls check the captured Zig alias. The C inventory and injected scalable vector must fail at their recorded stages. |
| `zig build test-native-internal` | Memory, checked calls, variadic arguments, narrow and wide values, checked multiplication, stack alignment, ELF definitions and call relocations pass their own drivers and fault controls. |

Reproduce a case with `-- --case nested_calls`, or a generated program with
`-- --seed 0x5eed1234 --count 1`. The seed increments modulo 2³². The low
three bits choose a program family. The seed also controls constants, neutral
instruction pairs and register pressure. Every generated row records the
input count, pipeline names, ownership, stack slots saved across a
call, process status and a digest of the ordered results. The signed-comparison
control must shrink while retaining the first differing input, failure stage
and both values. The reducer removes neutral pairs, simplifies branches
and PHIs or inlines calls, then replays the smaller program with empty
caches. Historical fixtures are kept intact.

The optional `zig build test-behavioral-internal -- --audit` builds Clang 22
references and runs the original harness on them and on the same faulty
objects. The original input domain misses the dropped nested result in all
three modes. The internal checks require the specific wrong result at each
named witness, successful process termination, empty stderr and every expected
row in order. Each program must emit exactly the expected function identities
with composed ownership. The audit fails if Clang 22 is unavailable.

Use `-- --case memcpy --mode ReleaseSafe` on the native target to narrow a
memory check. Memory cases run direct and `release-o3` objects in each selected
harness mode. ABI cases run direct and accepted per-mode pipelines with GCC
drivers. The variadic check uses its fixed pass list once. Five additional
native cases run only when explicitly selected.

- `native_registry` compiles the C drivers with GCC and checks the direct
  and optimized objects for all 237 [registered populations](../test/real_programs/native_canaries.json)
  in each selected mode. For one population, use
  `zig build test-native-internal -- --case native_registry --population large_frame --mode ReleaseSafe`.
  Each object must have the registered function owners, link with its declared
  dependencies and pass its driver with exact output. The storage and frame
  cases also run guard probes. Some populations overlap the default checks.
  Count them separately. The existing integration suite still checks Clang
  references and additional module, symbol and fault controls.
- `upstream_programs` requires `ZIG_SOURCE_DIR` and `ZIG_EMITTER` matching
  the [reference identity](../test/abi_diff/reference_identity.env). Each
  mode runs six Zig programs, both C compiler cases and 46 JSMN JSON inputs.
  The [manifests](../test/real_programs) supply both output streams and exit
  status, including nine expected JSMN errors. The pinned stage4 uses libLLVM,
  its bundled C frontend and compiler-rt. Linking also uses GCC.
- `g2_cat` uses the [G2 or G2.1 driver](install_toolchain.md) in
  `ZLLVM_G2_SDK`, the selected `ZLLVM_EXE` provider and the unchanged
  `test/standalone/simple/cat/main.zig` under `ZIG_SOURCE_DIR` (default
  `../ziglang`). It checks the source and driver digests and builds using
  empty caches, the external object provider and Zig's native linker in
  ReleaseFast. Six cases check exact bytes, empty diagnostics and exit
  status, including binary stdin crossing a buffer boundary and reading stdin
  again at EOF. Set `ZLLVM_EXE` separately for each rebuilt provider. This
  case tests the supplied provider and leaves the driver unchanged.
- `aro_calendar` uses `ZLLVM_C_SDK` pointing to the extracted
  [C SDK preview 2](install_toolchain.md#local-c-development-sdk).
  It verifies the frontend and musl source digests. Aro emits IR for
  `__month_to_secs.c` at `-O0`, `-O3` and `-Os`. The current provider emits
  the direct, `release-o3` and `release-oz` objects. Native Zig callers check
  all 12 months in leap and ordinary years, with expected seconds calculated
  from month lengths in the controller.
- `zig_debug_i128` runs the [wide multiplication regression](evidence/native_debug_correctness_20261203.md)
  with stock Zig's native Debug backend. Its status is independent of
  `z_llvm`. A wrong overflow flag fails even when the low bits agree.

For persistent evidence use the [managed launcher](development_storage.md)
with `--command`. It records the log and result under `ZLLVM_RUN_ROOT`.
On failure the runner also prints the directory containing the candidate IR
and scratch products. Diagnose it before releasing the workspace. Standalone
runs use unique directories under `tmp/` and remove them only on success.
The [implementation plan](plans/2026-12-12-independent-compiler-validation.md)
tracks remaining external comparisons and the qualification boundary.

## Optimizer audit and nightly runs

For weekly comparison on an integration host, save each independent run's
stdout separately. The following commands use the managed evidence root.
The two audits require Clang and `opt` 22. They reject incomplete logs,
duplicate entries and changed input or optimized IR digests.

```sh
set -e
zig build test-optimizer-internal > "$ZLLVM_RUN_ROOT/integer.log"
zig build test-floating-internal > "$ZLLVM_RUN_ROOT/floating.log"
zig build test-optimizer-fixtures > "$ZLLVM_RUN_ROOT/fixtures.log"
zig build test-optimizer-native -- --audit \
  --integer-log "$ZLLVM_RUN_ROOT/integer.log" --floating-log "$ZLLVM_RUN_ROOT/floating.log"
zig build test-optimizer-fixtures -- --audit --independent-log "$ZLLVM_RUN_ROOT/fixtures.log"
```

The audit runs the unchanged C harness and the additional Zig caller on
the same full integer objects. Swapping the observer arguments and storing
directly to the original cell escape the C checks on all three versions.
The caller must observe the exact wrong arguments and memory. The floating
audit repeats the four cancellation pipelines, three extended negation
pipelines and original Clang references, including all cancellation fault
controls. Supply a `--case cancellation` log to pair just that floating
fixture. The fixture audit pairs the original candidate and any derived
local IR by digest. Clang compiles the unadapted candidate and the same C
harness. To attribute both runs to one compiler build, compare the provider
digests in the two `fixture-run` headers separately. Keep `zig build optimizer-correctness`
for the complete external suite.

Select a floating family with `-- --case cancellation`, `extended_fneg`,
`conversions`, `fma` or `corrected_fma`. The separate challenge
`zig build test-floating-internal -- --case frozen_fma` currently **fails**.
The frozen compiler-rt module returns NaN for 2⁻⁶⁰⁰ × 2⁻⁶⁰⁰ + 1 with
both backends. The independent answer is 1. The default intrinsic tests
include this input. The default `corrected_fma` case tests a guarded copy
on all 8,193 inputs and 39 boundary cases. Run
`zig test tools/internal_floating_review.zig -lc` on Linux with glibc for
the independent system libm comparison. See the [diagnosis and replay](evidence/frozen_fma_20261213.md).

The [nightly workflow](../.github/workflows/optimizer-nightly.yml) publishes
eight ranges of 256 seeds for the UTC day and separately runs the fixed
regressions. It runs daily at 03:17 UTC and supports manual dispatch.
The [hosted rehearsal](https://github.com/alogic0/z-llvm/actions/runs/49128020107)
passed all 2,048 seeds with 2,048 distinct IR digests. The longest range took
about 5 minutes 48 seconds against the 30-minute limit. If a range is too
slow, halve `RANGE_SIZE` and requalify. The
matrix partitions the same 2,048 seeds down to eight seeds per job.

To replay one range, append `--report NEW.ndjson` after the seed and count.
The path must be unused. The journal records starts and outcomes in order.
Only generated programs count. Use `zig run tools/internal_nightly.zig -- one SEED COUNT NEW.ndjson`
to check a range, `matrix DAY COUNT` to recover the assignments and
`check DAY COUNT reports/*/*.ndjson` to check the downloaded reports
from a single attempt. Use the day number printed by the planning job.
The checker rejects partial, failed, duplicated or unexpected rows and
reports repeated IR separately. A failing generated input and its verified
reduction are saved alongside the report under the run root.

## Current generated inputs

The scalar generator still covers `add x, 0`, `sub x, 0`, `mul x, 1`,
`and x, -1`, `or x, 0`, and `xor x, 0`. It also checks unsupported scalable
vectors and invalid atomic ordering. Its optional `lli-22` smoke checks an
expected return value.

The [behavioral suite](../test/behavioral/README.md) adds four fixed composed
programs and four deterministic generated programs. It covers branches,
initialized memory and loops, nested calls, register pressure, wrapping integer
operations, and supported conversions/division/shifts. It checks 272 inputs per
program/mode pair, for 24 pairs and 6,528 observations in the recorded population.
This bounded deterministic generator is not an unrestricted fuzzer.

The new [optimizer regression cases](roadmap/optimizer_review_repairs.md) cover
changing SCCP call arguments, integer bitpattern comparisons, and escaped globals
alongside the earlier memory and LICM regressions. These tests are complementary
to the composed-codegen suite.

## Evidence and failure handling

Record the input, selected pass list, selector owner, reference/harness mode,
and tool identities. Keep compiler-core, compiler-rt, and standalone behavioral
counters separate. Do not interpret a native link as execution or an LLVM-compiled
optimizer result as local-codegen coverage.

Keep generated artifacts in temporary or validation directories. Minimize a
reproduced failure before promoting it into a named tracked regression. Broader
generated compositions, minimization, and performance baselines are proposed in
the [refactor plan](roadmap/architecture_refactor_plan.md); they are not completed
capabilities.

## Review regressions and reference identity

[Native checkpoint tests](../src/tests/correctness_checkpoint_native.zig) execute
aggregate snapshots with alias mutations under seed `0x5eed1234`, optional pointer
and tagged scalar checks including non-null zero, wrapped zero, typed GEP strides,
127/128/255/256 byte displacements, and a scaled sret load. They also check that
volatile optional reads retain their flag and unsupported optional signatures
reject. They are bounded regressions, not evidence for arbitrary aggregate or
optional ABI coverage.

The [ABI reference contract](../test/abi_diff/reference_identity.env) must agree
with the tracked Zig pin and emitter version. Migrating it requires auditing
the cohort source and upstream file hashes; environment variables cannot override
these expected identities. At revision `1c08b09d1c847f4f02c8216e3b62df323861a437`,
the shift and multiplication source files and extracted integer algorithms are
unchanged. The half/double wrappers now call the upstream float ABI adapters;
the cohort retains those wrappers and their identity adapters under compile-time
x86_64 Linux hard-float assertions. Historical accepted body hashes in the cohort
manifest remain historical; a new pin must still pass the native differential
gate with the same ten rows and the existing provenance and ABI checks.

The unchanged hello-world program is an end-to-end canary. Its runner
requires a new evidence directory inside the project, checks the program against
both its manifest hash and pinned Git contents, and never patches the source.
It exits unsuccessfully when any mode fails, preserving its report and exact
process streams. Command wall times and object sizes are diagnostic measurements;
they do not establish runtime performance or a speedup.

The mandatory integrated-executable gate invokes this runner in all three
release modes. It verifies that Zig's relocatable link preserves the local
object's allocated bytes, symbols and relocations, allowing ELF table repacking.
The local C variadic envelope admits one or two fixed pointers and at most one
unnamed i32; floating, aggregate, stack and indirect variadic calls still reject.
Constant `strlen` folding and a second CFG cleanup remove the statically
unreachable length panic without changing the upstream source.

The [C fixture](evidence/upstream_c_program_20261102.json) adds one separate
program in three local pipeline modes, with six paired argument-case executions.
Its mandatory native canary contributes 48 integer-varargs and 18 heap-call
observations across those modes. Assembly shims check AL directly, and boundary
integers and a register permutation exercise the caller. These observations do
not advance compiler-core or compiler-rt function counts.

The mandatory [pointer/length memory canary](evidence/startup_word_pair_memory_20261102.json)
checks two functions through direct and release routes in all three modes.
Four pointer values and eight full-width lengths give 384 local observations,
compared with 192 LLVM-reference observations reused across routes and independent
expected fields. It checks copy independence after source mutation, exact pointer
and length bits, output guards and composed lowering ownership. These are separate
from the C fixture cases and its 66 call/heap observations.

The mandatory [scalar frame-store canaries](evidence/scalar_frame_acceptance_20261103.json)
add two standalone populations. Four pointer functions contribute 768 local
observations against 384 references, checking argument spills across a C callee
that clobbers caller-saved registers, returned RAX pointers, frame-object addresses,
live values and output guards. Three scalar functions contribute 486 local
observations against 243 references: 64 value/live combinations, 16 constant-field
checks and one literal-null check per executable. Both populations use direct and
release routes in three modes, reusing references across routes.

A native before/after reproducer confirms the existing i64 immediate-store bug:
positive `4294967295` was sign-extended to all ones. Full-width intent now preserves
the required `00000000ffffffff` bits. Unit rejection checks cover non-default
address spaces, 32-bit default pointer layouts, invalid frame kinds/widths,
misalignment and frame bounds.

The [scalar startup canaries](evidence/scalar_startup_acceptance_20261103.json)
add four integer-to-pointer functions and four signed nonnegative-compare
functions. Each population checks 1,536 local observations against 768 LLVM
references through direct/release routes in three modes. Casts cover full-width
patterns, register/spill/returned-RAX inputs and pointer returns; comparisons
cover i32/i64 signed extrema and exact zero-extended booleans. Native C callees
clobber caller-saved registers, independent expected fields check every result,
and output guards detect overwrites. Unit tests cover live EFLAGS, aliases,
rollback and the deliberately unsupported forms.

The unchanged Fibonacci retry passes frame stores, pointer casts and the signed
comparison but remains blocked in `start.main` at
`unsupported_value:composed-block-memcpy-dst`, on a constant-offset global
copy destination. Its reference executes once and local execution remains
zero; this program is not accepted.
