# Block lowering on the saved Select.body function

On `cf5ebcf3`, x86_64 instruction selection spent about 41 of 66 seconds lowering the blocks of `codegen.aarch64.Select.body`. The largest individual instruction kind was address calculation (`getelementptr`, or GEP). A single helper shared by several branch terminators took even longer. It searches the selector's value table for a live register to spill before leaving a block. [Block traversal](../../src/codegen/x86_64/generic_cfg/composed_selector_impl.zig) · [Register search](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

## Lowering time by attempt

Both focused runs selected the intact definition in the same captured Zig module on CPU 6. Each row measures from entry into the block loop through its refusal or completion. Attempts 18, 19 and 20 refused the memcpy source at instruction index 35 of block `6036`. Four earlier inspection refusals ended before entering the loop.

| Selection iteration | Outcome | First run | Second run |
| ---: | --- | ---: | ---: |
| 18 | Refused | 0.437 s | 0.460 s |
| 19 | Refused | 0.463 s | 0.429 s |
| 20 | Refused | 0.712 s | 0.619 s |
| 21 | Accepted | 39.174 s | 39.533 s |
| **All block traversals** | | **40.786 s** | **41.042 s** |

Timing individual instructions, terminators and block operations accounted for all but 0.021 s and 0.022 s of those traversal totals. Legalization took another 20.35 s and 20.34 s outside the block loop.

## Lowering time by operation

These are the five largest instruction or terminator totals across attempts. Each includes work done by its helpers. The call counts matched across runs.

| Operation | Calls per run | First run | Second run |
| --- | ---: | ---: | ---: |
| GEP | 20,117 | 10.268 s | 10.280 s |
| Conditional branch | 2,915 | 8.020 s | 8.109 s |
| Unconditional branch | 2,970 | 5.974 s | 6.076 s |
| Call | 10,186 | 3.969 s | 4.053 s |
| Load | 9,646 | 3.484 s | 3.515 s |

The branch totals include `liveRegisterValueName`. Across all terminators, this helper took 13.662 s and 13.854 s. Each run made 6,523 searches, examined 185,091,011 value entries and returned a register-backed name 217 times. A boundary can search more than once because each successful spill is followed by another search. The GEP definition lookup, by comparison, accounted for less than one second of the GEP total in the first run.

## Searches eligible for an early return

A fifth replay counted the physical register bindings and address dependencies at the start of each search. All 6,523 searches had active binding counts and an empty address-dependency table. The counts split the work into two groups.

| Physical register bindings | Searches | Entries examined | Register-backed names returned |
| --- | ---: | ---: | ---: |
| Zero | 4,216 | 117,275,345 | 0 |
| One or more | 2,307 | 67,815,666 | 217 |

The zero-binding group accounts for 63.4% of entry visits. The selector already maintains counts for the accumulator, scalar registers, register pairs and XMM registers. The scalar counts include register-backed read-only table pointers. When these counts are active and all zero, and the address-dependency table is empty, the search can return immediately. Inactive counts require a scan to determine whether a register needs spilling. A populated dependency table also requires the scan to validate bindings and report errors. [Physical binding accounting](../../src/codegen/x86_64/generic_cfg/selector_types.zig)

## Replay and output checks

The replay used the pinned Zig 0.17.0 ReleaseFast build for x86_64 Linux and loaded the 291,591,339-byte module before timing selection. Four fresh processes ran on the same core. A focused trace took 66.067 s in selection, a trace with ordinary retry events took 66.092 s, an aggregate-only run took 66.370 s and the second focused trace took 66.190 s. The focused timers recorded elapsed time around lowering calls and accumulated counts in memory. The block loop took 0.77% and 1.40% longer than with ordinary retry events. These differences include run-to-run variation.

Both focused traces and the count-only replay matched the ordinary event trace on all eight retry outcomes and refusal locations. All five processes produced byte-identical canonical machine instructions, selection-owner manifests and flushed ELF objects. The selected machine had 202,927 instructions. Against the earlier liveness experiment, the two changed bounded memory fills account for 92 more bytes of machine code and an 80-byte increase in ELF size, including layout changes.

The local evidence is under `local-state/validations/select-body-block-lowering-20261124/batch-01/`. The per-attempt timings and observer comparisons are in `analysis-01/`, the search counts are in `boundary-count-01/summary.json`, and the independent review is in `reviewer/verdict.md`.

## Register guard benchmark

The early return reduced block-lowering time by **23.0%** and whole-selection time by **14.2%** on the saved function. The comparison used four fresh processes on CPU 6, with the unchanged compiler at `22431f1a` and the candidate built with the same pinned Zig and ReleaseFast flags. Both roles recorded ordinary retry events with detailed profiling disabled. Block times include the three refused attempts and the accepted attempt.

| Run order | Baseline block lowering | Guard block lowering | Baseline selection | Guard selection |
| --- | ---: | ---: | ---: | ---: |
| Baseline then guard | 40.989 s | 31.326 s | 66.607 s | 56.902 s |
| Guard then baseline | 39.954 s | 31.020 s | 65.641 s | 56.553 s |

Percentages compare the summed times across both pairs. The guard saved 8.93–9.66 s in block lowering and 9.09–9.71 s in whole selection. The largest difference between runs of the same binary was 1.04 s for lowering and 0.97 s for selection. Peak resident memory was 408 KiB lower with the guard in each pair.

All four runs matched on canonical machine instructions, the complete ELF object, selection owners and input context. All eight retry outcomes and their refusal locations matched the original replay. Focused Debug and ReleaseFast tests cover actual spills for every register class and register-backed table pointers, dead bindings, inactive counts, rollback, and errors in populated dependency tables. The comparison and validation records are under `local-state/validations/select-body-register-guard-20261124/batch-01/`.

## Checking storage before liveness

The 2,307 searches that remained after the register guard visited 67,815,666 entries. Only 3,707 of those visits reached register-backed values. When the address-dependency table is empty, the selector now checks the storage location first and queries liveness only for a register-backed value. This preserves the iteration order and skips the liveness query on the other 67,811,959 visits in the profile. With address dependencies present, the selector still checks liveness first on every visited entry, including memory-backed values that can expose a dependency error. [Boundary search](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

Against `28297141`, which already includes the register guard, the change reduced block-lowering time by **14.1%** and whole-selection time by **9.9%** on the same saved function. Four fresh CPU 6 processes ran with matched ReleaseFast builds and the same coarse timers.

| Run order | Baseline block lowering | Candidate block lowering | Baseline selection | Candidate selection |
| --- | ---: | ---: | ---: | ---: |
| Baseline then candidate | 30.839 s | 26.454 s | 57.317 s | 51.437 s |
| Candidate then baseline | 32.428 s | 27.892 s | 58.736 s | 53.160 s |

The percentages compare summed times across the two pairs. The smaller paired savings were 4.38 s for block lowering and 5.58 s for whole selection. The largest differences between runs of the same binary were 1.59 s and 1.72 s respectively. Peak resident memory increased by 188 KiB and 196 KiB in the two pairs.

The four runs matched the accepted machine and ELF bytes, owner manifest, input context, selection counters and all eight retry outcomes and refusal locations. A focused spill-order test mixes live and dead values, both storage forms of a read-only table pointer, and an index kept live by an address dependency. The local timing and validation records are under `local-state/validations/select-body-location-first-20261124/batch-01/`.
