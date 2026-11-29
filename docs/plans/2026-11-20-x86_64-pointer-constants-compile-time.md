# Reduce x86-64 compile time for pointer constants

**Proposed experiment, November 20, 2026.** Does the next generation of the
x86-64 helper reproduce the published toolchain's slowdown on
`pointer_constants.ll`, and can it meet the normal deadline by skipping a
lookup that must fail? The Implementer owns the selector change and
measurements. The Reviewer independently checks correctness and timings
before deciding whether to measure cold builds.

## Outcome reviewed November 21

The patched G3 at `ae42492b` met the 120-second deadline on all 12 focused commands. The median direct-object time fell from 195.196 s to 15.937 s, and both G3s agreed on the objects, selection owners and native observations. Selector Tier 2 passed. [Focused measurements](../../local-state/validations/pointer-constants-compile-time-20261120/batch-01/review-packet-01/review.md)

All four cold ReleaseFast builds passed. With patched G3, the single `z_llvm` build took 4,763.724 s versus 4,541.624 s with unchanged G3 (+4.89%). Zig took 29,571.737 s versus 28,237.853 s (+4.72%). Zig application object emission accounted for an additional 1,478.001 s. The application objects and installed loadable segments matched within both pairs. These runs shared the host with other project work. A release proposal still requires milestone Tier 3. [Cold measurements](../../local-state/validations/pointer-constants-compile-time-20261120/batch-01/cold-comparison-01/review.md) · [Reviewer decision and host overlap](../../local-state/validations/zig-object-emission-20261121/batch-01/plan.md#cold-comparison-and-provider-transfer)

The 200.59-second opening profile of unchanged G3 on the saved Zig input found 3,800 of 11,932 post-marker samples in the quoted-identifier validation loop. A reduced test traced 4,905 byte loads in that loop to identifier validation, hashing and equality. A separate parser test measured 2,096,128 duplicate-label comparisons in a function with 2,048 distinct explicit labels. The reviewer authorized isolated prototypes for the quoted scan and the parser's label lookup. The opening profile leaves the whole-module cost attributable to each caller unresolved. [Independent profile review](../../local-state/validations/zig-object-emission-20261121/batch-01/plan.md#opening-profile-reviewed-november-21) · [Quoted-name review](../../local-state/validations/zig-object-emission-20261121/batch-01/incremental-plan.md#quoted-identifier-validation) · [Parser review](../../local-state/validations/zig-object-emission-20261121/batch-01/incremental-plan.md#parser-duplicate-label-check)

## What the profile shows

On the same 32-definition module, the first-generation helper (G1), its
self-built successor (G2) and an LLVM-built copy of the same source
emitted the same 240,912-byte direct object. G1 took 19.1 seconds and
the LLVM-built helper took 1.42 seconds. Each of the four commands below
has its own 120-second deadline in the harness. All four needed a longer
deadline on G2. [Recorded G2 command timings](../../local-state/validations/llvm-dependency-removal-20261119/rebuild-01/preservation-pointer-timeout-g2/commands.json) · [Native canary runner](../../tools/validation/native_canaries.zig)

| G2 emission route | Object | Selection-owner manifest |
| --- | ---: | ---: |
| Direct | 209.2 s | 216.9 s |
| ReleaseFast | 212.9 s | 204.8 s |

In the G2 profile, 1,885 of 2,117 samples were in byte equality. In a
separate run, all 400 verified call chains went through `pointerViewDepth`
and `findInstruction`. This lookup searches for an originating two-float
stack allocation. The input contains zero stack allocations. [Input](../../test/real_programs/pointer_constants.ll) · [Profile and 16 original body/probe pairs](../evidence/llvm_free_self_rebuild_20261119.md#pointer-constants-emission-time)

## Experiment and decision

1. **Build two third-generation (G3) helpers.** Verify the published G2
   SDK archive, Zig driver and helper against the release manifest. Use
   that driver and helper to build unchanged `z_llvm` at `8c91f09e` and
   the same source with the selector patch. Use the same ReleaseFast flags and
   baseline `x86_64-linux-gnu` target with fresh caches for each build.
   Record the source revisions, commands and both G3 binary hashes. Use
   published G2 as a separate control and the recorded G1 and LLVM-built
   timings as historical references. Report the paired timing change for
   G3. A G2-specific improvement claim requires a matched pair built with
   an identified G1 driver and helper.
   [Release manifest](../evidence/artifacts/zig-z_llvm-releasefast-x86_64-linux-gnu-20261119.json) · [Generation record](../evidence/llvm_free_self_rebuild_20261119.md#accepted-g2-package)
2. **Skip the byte-GEP lookup only on proven absence.** In the existing
   frame-planning scan, inspect the exact function supplied to
   `findInstruction`. Check for any `alloca` before the
   `instruction.removed` filter so the scan includes removed definitions
   visible to the lookup. Keep this fact separate from live frame demand.
   Record absence after the complete scan and before the frameless early
   return. When any allocation exists, or the result is unknown, byte-GEP
   lowering uses the existing pointer traversal. [Frame planner](../../src/codegen/x86_64/generic_cfg/composed_selector_frame.zig) · [Byte GEP lowering](../../src/codegen/x86_64/generic_cfg/composed_selector_memory.zig) · [Definition lookup](../../src/codegen/x86_64/generic_cfg/aggregate_object.zig)
3. **Check the guard and emitted code.** Cover a frameless function with
   no allocation, an unrelated `i64` allocation, a named pair marked
   removed as the only allocation, and an unknown scan result. Exercise
   literal and named pairs, byte offsets, and PHIs joining equal offsets.
   Verify the existing rejections for unequal PHI offsets and out-of-bounds
   accesses. For the whole fixture, compare unchanged and patched G3
   object bytes and selection-owner manifest bytes separately on the
   direct and ReleaseFast routes. Link each object to the same C driver
   and require all 10,240 observations
   per route to match the reference. Run the selector Tier 2 checks.
   [Existing pair and PHI tests](../../src/codegen/x86_64/generic_cfg/composed_selector_aggregate_object_tests.zig) · [C driver](../../test/real_programs/pointer_constants_driver.c) · [Validation tiers](../validation_tiers.md#change-impact-routing)
4. **Time the whole module and the original 16 body/probe pairs**, including
   both 64-lane cases. Alternate uninstrumented baseline and candidate
   runs with the same inputs, flags and host conditions. Give the baseline
   an extended deadline so each command can finish. For the whole-module
   candidate, require three consecutive rounds in which all four commands
   in the table finish individually in under 120 seconds with the default
   watchdog. Report individual command times, outcomes and per-command
   medians for each helper. Compare direct emission with G1's 19.1 seconds.

### When to run cold builds

| Focused result | Reviewer decision |
| --- | --- |
| Unchanged G3 consistently finishes all four commands under 120 seconds | Report the paired timings and any speedup or slowdown. End the experiment after the focused comparison. |
| Unchanged G3 times straddle 120 seconds | Repeat the focused pairs before classifying the baseline. |
| The same command reproducibly overruns on unchanged G3, and the candidate passes the correctness checks, Tier 2 and all three timed rounds | Proceed to the cold builds below. |
| Correctness differs, Tier 2 fails or the candidate misses the timing gate | Record the first differing output, failing check or remaining hotspot. Stop before cold builds. |

For each G3 helper, time an ordinary ReleaseFast build of `z_llvm`, then
of Zig, for baseline `x86_64-linux-gnu`. Use the same pinned workload
sources (`z_llvm` at `8c91f09e`, Zig at `bd0e36fa`), G2 driver, SDK and
flags for both helpers. Start each project build with empty caches and
select its G3 helper by absolute path. Record the executed child path and
binary hash for both the application and `compiler_rt`. Report total build
wall time and native object-emission time separately where available.
Apply the milestone Tier 3 checks before proposing a successor release.
[Published source revisions](../evidence/llvm_free_self_rebuild_20261119.md#accepted-g2-package) · [Prior child-process and link evidence](../evidence/llvm_free_self_rebuild_20261119.md#ordinary-g2-helper-build)

## Evidence and storage

Use `local-state/validations/pointer-constants-compile-time-20261120/batch-01/`
with a fresh run directory for each documentation check, build, comparison
and review. Declare producers, consumers and release conditions in each
run's `retention.md`. Use `tools/run-validation` and its `--command` mode
for scripts. Keep private caches, extracted SDKs, both G3 helpers, objects
and driver executables in `ZLLVM_TEMP_ROOT`. Use `--retain-products` when
shared inputs must survive for comparisons, independent review or cold
builds. Keep commands, source and binary identities, oracle results, timings
and the review decision in `ZLLVM_RUN_ROOT`.
The published G2 archive is the maintained toolchain input. Release each
pipeline after its last consumer, collect at stage boundaries and after
release, and record the final receipt and disposition of any remaining
temporary roots. Retain failed work through its recorded diagnosis.
[Development storage contract](../development_storage.md)
