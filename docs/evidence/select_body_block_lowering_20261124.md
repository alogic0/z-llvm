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

## Next experiment

A fifth replay counted the physical register bindings and address dependencies at the start of each search. All 6,523 searches had active binding counts and an empty address-dependency table. The counts split the work into two groups.

| Physical register bindings | Searches | Entries examined | Register-backed names returned |
| --- | ---: | ---: | ---: |
| Zero | 4,216 | 117,275,345 | 0 |
| One or more | 2,307 | 67,815,666 | 217 |

Test returning immediately from `liveRegisterValueName` when the address-dependency table is empty and the active counts for the accumulator, scalar registers, register pairs and XMM registers are all zero. This would skip 63.4% of entry visits on the saved function. The timing benefit still needs measurement. A populated dependency table must keep its validation and error behavior, and inactive binding counts require the existing search. The scalar counts include register-backed read-only table pointers. [Physical binding accounting](../../src/codegen/x86_64/generic_cfg/selector_types.zig)

Exercise the guard and its fallback with focused tests, including a populated dependency table and register-backed values that need spilling. Then alternate baseline and candidate runs on the saved function with the detailed observers disabled. Compare whole selection and block-lowering time, and verify the ordered retry decisions, refusal locations, machine instructions, selection owners and ELF bytes.

## Replay and output checks

The replay used the pinned Zig 0.17.0 ReleaseFast build for x86_64 Linux and loaded the 291,591,339-byte module before timing selection. Four fresh processes ran on the same core. A focused trace took 66.067 s in selection, a trace with ordinary retry events took 66.092 s, an aggregate-only run took 66.370 s and the second focused trace took 66.190 s. The focused timers recorded elapsed time around lowering calls and accumulated counts in memory. The block loop took 0.77% and 1.40% longer than with ordinary retry events. These differences include run-to-run variation.

Both focused traces and the count-only replay matched the ordinary event trace on all eight retry outcomes and refusal locations. All five processes produced byte-identical canonical machine instructions, selection-owner manifests and flushed ELF objects. The selected machine had 202,927 instructions. Against the earlier liveness experiment, the two changed bounded memory fills account for 92 more bytes of machine code and an 80-byte increase in ELF size, including layout changes.

The local evidence is under `local-state/validations/select-body-block-lowering-20261124/batch-01/`. The per-attempt timings and observer comparisons are in `analysis-01/`, the search counts are in `boundary-count-01/summary.json`, and the independent review is in `reviewer/verdict.md`.
