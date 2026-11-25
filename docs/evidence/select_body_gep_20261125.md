# GEP lowering on the saved Select.body function

The x86_64 selector at `2b63fc33` lowered 20,117 LLVM getelementptr (GEP) instructions across eight attempts on `codegen.aarch64.Select.body`. Four attempts refused before block lowering and three lowered part of the function before refusing at a memcpy. The final attempt lowered 19,500 GEPs. This replay used the complete captured module and the original function, parameters and blocks. The baseline emits 202,927 machine instructions.

## Where the time went

| Address form | Instructions | Time inside GEP lowering |
| --- | ---: | ---: |
| Constant byte offset | 19,363 | 9.115 s |
| Named byte offset | 149 | 0.207 s |
| Global data address | 605 | 0.301 s |

These calls accounted for 9.623 s of the diagnostic's 25.635 s of block lowering. Register-request planning took 3.333 s. Copying value bindings into transaction snapshots took another 3.269 s for 526.25 million records, or 58.94 GB of logical copies. The timers partitioned each lowering, including cleanup. The raw results for each attempt are in `local-state/validations/select-body-gep-20261125/batch-01/diagnostic-01/gep.jsonl`.

## Register conflicts

Register planning and address emission consult the same helper to decide whether a physical register has conflicting bindings. A second diagnostic ran the original search to completion, recording what the selector's existing occupancy counters said before each search.

| State of the queried register | Scans | Bindings examined | Search time | Original result |
| --- | ---: | ---: | ---: | --- |
| Tracked, zero scalar and pair occupants | 9,852 | 292,247,178 | 1.230 s | No conflict on every scan |
| Other observed searches | 4,560 | 124,862,268 | 0.521 s | Only expired conflicts on every scan |

The eight retry outcomes, refusal locations, input context, selection owners and machine and ELF identities matched the accepted replay in both diagnostics. The second diagnostic measured only searches issued during GEP lowering. The helper has additional callers elsewhere in the selector. Per-form counts and clocks are in `local-state/validations/select-body-gep-20261125/batch-01/diagnostic-02/gep.jsonl`.

The optimized helper returns immediately when tracking is active and neither a scalar nor a pair occupies the queried register. Register-backed table pointers count as scalars, and either limb of a pair counts as occupied. Selectors with a plan and an occupied or untracked register still run the original scan. It distinguishes an expired occupant from a live occupant or a missing interval. The regression test runs the same cases with and without tracked counts, changes two bindings in a transaction and checks the restored conflicts after rollback. All 375 focused tests passed in Debug and ReleaseFast. [Conflict lookup](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig) · [Regression tests](../../src/codegen/x86_64/generic_cfg/composed_selector_state_tests.zig)

## Matched performance

Each cell reports a fresh, pinned ReleaseFast process on CPU 6. Both versions used the same coarse observer. The detailed GEP instrumentation was absent from both timing binaries.

| Run order | Baseline block lowering | Guarded block lowering | Baseline whole selection | Guarded whole selection |
| --- | ---: | ---: | ---: | ---: |
| Baseline then guard | 25.801 s | 24.318 s | 42.777 s | 41.170 s |
| Guard then baseline | 25.798 s | 24.421 s | 42.718 s | 41.503 s |

Across the two pairs, block lowering fell 5.54% and whole selection fell 3.30%. The smaller whole-selection gain was 1.215 s, compared with a maximum within-binary difference of 0.333 s. Peak resident memory rose by 512 KiB and 516 KiB. Live comparisons found identical canonical machine instructions, complete ELF bytes, owners and input context. All eight ordered selection attempts, refusal locations and legalizer outcomes matched. These timings cover the saved function. The shared helper can also save work outside GEP lowering.

The four raw runs, paired comparison and host observations are under `local-state/validations/select-body-gep-20261125/batch-01/timing-01/`.
