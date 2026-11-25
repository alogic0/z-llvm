# Compile time for the saved Select.body

These experiments measure the x86_64 selector on the original captured module and the complete `codegen.aarch64.Select.body` function. Each change is compared with its immediate predecessor on the same host. Each timing uses a fresh pinned process. The pair order is reversed for the second comparison. Machine instructions, complete ELF bytes, selection owners and all eight ordered retry outcomes are compared before accepting a result. [Earlier GEP conflict measurement](select_body_gep_20261125.md)

## Scratch-register availability

The original search checked 1,070,378,742 bindings across 41,195 calls. It returned an available register 38,894 times and found a scalar blocker 2,301 times. In every observed call the selector tracked physical bindings and had an empty indexed-address dependency table. Under those conditions its existing scalar and pair counts give the same answer immediately. When either condition fails the selector still searches the bindings, including indexed stack pointers. Focused tests cover both pair limbs, scalar and table aliases, indexed pointers, and restoration after both kinds of transaction. [Selector implementation](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

| Run order | Selection before | Selection after | Block lowering before | Block lowering after |
| --- | ---: | ---: | ---: | ---: |
| Baseline first | 41.916 s | 37.330 s | 24.853 s | 19.944 s |
| Candidate first | 40.974 s | 37.319 s | 24.307 s | 19.568 s |

Across both pairs, selection time fell 9.94% and block lowering time fell 19.63%. The smaller selection gain was 3.655 s. The largest difference between runs of the same binary was 0.942 s. Candidate peak RSS was 48 KiB lower in the first pair and 8 KiB lower in the second. All 396 focused tests passed in both Debug and ReleaseFast. The diagnostic, exact comparisons and raw timings are under `local-state/validations/select-body-scratch-register-20261125/batch-01/`.

## Named-type lookup in legalization

Three legalizer passes repeatedly searched the same immutable module table. Of 38,656 lookups, 37,658 repeated the same spelling in the same pass and lookup context. Those repeats took 9.806 s of the diagnostic's 10.078 s of table scanning. The map remembers the original lookup result for the duration of a pass, including an unresolved result for a missing or ambiguous name. The caller still parses a unique definition and applies its own depth and layout checks. The map owns a copy of each query spelling. If it cannot allocate an entry, it returns the result of the search it just performed. Tests cover quoted and escaped names, the numeric namespace, duplicates, misses, changed query buffers, depth and allocation failure. [Named-type lookup](../../src/ir/named_type_lookup.zig)

| Run order | Selection before | Selection after | Three passes before | Three passes after |
| --- | ---: | ---: | ---: | ---: |
| Baseline first | 36.025 s | 27.452 s | 8.610 s | 0.353 s |
| Candidate first | 35.407 s | 26.663 s | 8.490 s | 0.329 s |

Whole selection time fell 24.24% across these pairs. The two savings of 8.573 s and 8.744 s exceeded the 0.789 s largest same-binary difference. Output bytes and retry decisions matched in all four runs. The three legalizers made 1,030 additional allocations totalling 147,574 additional bytes per run. Peak process RSS rose by 184 KiB and 1,132 KiB in the two pairs. All 31 focused tests passed in both build modes. The accepted four runs are under `local-state/validations/select-body-named-types-20261125/batch-01/timing-02/`. The first timing preflight stopped before executing a role when the executable's reported disk allocation changed by one block. Its complete content hash and length matched the production build.

## Value-use transaction snapshots

Before a value-use transaction, the selector reserved storage and copied every value binding in hash-table iteration order so it could restore the original state on failure. In the diagnostic, 6,119 transactions committed without a value write, and 35,686 committed after adding a single new name without growing the table. Those two groups copied 126.37 GB of binding records in 8.831 s.

The selector still reserves the snapshot buffer up front. For a tracked transaction it can defer the copy through one insertion into an available hash-table bucket, because that insertion leaves every original entry in place. Before a rehash, overwrite, removal, second insertion, nested transaction or rollback, it can reconstruct the original snapshot in order, skipping the newly inserted binding. A clean commit releases the unused buffer. At this stage the dedicated accumulator transactions and manually constructed selectors retained their original capture behavior. Tests compare eager and deferred restoration with colliding keys, a tombstone, nesting and allocation failures. [Transaction snapshots](../../src/codegen/x86_64/generic_cfg/value_use/core.zig) · [Binding updates and restoration](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

| Run order | Selection before | Selection after | Block lowering before | Block lowering after |
| --- | ---: | ---: | ---: | ---: |
| Baseline first | 29.671 s | 20.512 s | 20.858 s | 12.078 s |
| Candidate first | 27.632 s | 20.867 s | 19.121 s | 12.574 s |

Across both pairs, selection time fell 27.79% and block lowering fell 38.34%. Both gains in selection time, 9.159 s and 6.766 s, exceeded the 2.039 s largest same-binary difference. Peak RSS was 352 and 344 KiB lower. All four machine and ELF outputs and retry sequences matched. Both focused build modes passed all 624 tests. Raw counts, source identities and ordinary timings are under `local-state/validations/select-body-value-snapshot-20261125/batch-01/`.

## Selector scans, accumulator snapshots and machine verification

The expiry scan traversed 159,248,424 bindings. All 92,429 calls in this replay had expired-register reuse disabled. The production selectors now reset the per-instruction flag and skip this search when it cannot affect a decision. Direct users of the selector can still observe the original result. At call boundaries, a separate loop visited 255,771,870 bindings over 9,169 calls with no accumulator aliases. The selector skips that initial loop when its tracked count is zero. With occupied accumulators the original loop found 869 physical aliases and appended 152 live names. The pair, scalar and XMM spill steps still run in their original order. [Binding and spill logic](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

The earlier value-use optimization left the standalone accumulator transaction eager. In the diagnostic, 5,350 such transactions committed after one insertion and spent 1.205 s copying 16.49 GB of bindings. The accumulator transaction can now use the same deferred snapshot. A successful commit discards its own pending snapshot after finalization. The focused tests exercise nested transactions with different owners, rehashes, allocation failures and rollback order.

The machine verifier checked a 202,927-instruction stream twice during selection. Each invocation made 11,649 direct branch-target queries and 11,267 queries from indirect jump tables. Linear label searches visited 1,478,349,034 instruction slots per invocation. For repeated queries on a long stream, the verifier builds a local set of label names. The first query, short streams and an optional allocation failure use the original search. Tail-call, x87 and EFLAGS checks retain their separate rules for target position, duplicates and diagnostic order. [Machine verifier](../../src/codegen/x86_64/verify.zig)

Each row compares an accepted change with its immediate predecessor. A positive saving means the candidate completed selection sooner. Peak RSS is candidate minus baseline.

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Disabled expiry scan | Baseline first | 21.487 s | 19.279 s | +2.208 s | -640 KiB |
| Disabled expiry scan | Candidate first | 21.011 s | 19.423 s | +1.587 s | +0 KiB |
| Caller alias collection | Baseline first | 19.817 s | 18.056 s | +1.761 s | +644 KiB |
| Caller alias collection | Candidate first | 19.371 s | 18.679 s | +0.692 s | +644 KiB |
| Accumulator transaction snapshots | Baseline first | 16.921 s | 15.533 s | +1.387 s | +444 KiB |
| Accumulator transaction snapshots | Candidate first | 16.465 s | 15.408 s | +1.057 s | +444 KiB |
| Machine branch-label membership | Baseline first | 15.705 s | 13.803 s | +1.902 s | +716 KiB |
| Machine branch-label membership | Candidate first | 15.521 s | 13.759 s | +1.762 s | +716 KiB |

The respective reductions across both run orders were 8.93%, 6.26%, 7.32% and 11.73%. The caller-alias change had the smallest clearance over the decision threshold. Its weaker pair saved 0.692 s against a 0.623 s maximum within-role spread. In the verifier experiment the complete interval through ELF emission fell from 16.694 to 13.817 s and from 16.370 to 13.771 s. All four experiments preserved the complete machine instructions and ELF bytes, owner assignments and seven refusals followed by the accepted attempt.

## Definitions in the read-only table pass

The read-only table offset pass made 904 queries. Each spelling was distinct within its pass, and the searches inspected 29,911,236 instruction slots. On the second eligible name query, the pass now indexes the first nonremoved definition of each decoded identifier. A pass without repeated lookup avoids constructing the index, and allocation failure falls back to the original search. The actual offset and rewrite checks still use the original instructions. [Read-only table offsets](../../src/codegen/x86_64/generic_cfg/readonly_table_offsets.zig)

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Read-only offset definitions | Baseline first | 13.898 s | 13.038 s | +0.860 s | +25536 KiB |
| Read-only offset definitions | Candidate first | 13.928 s | 12.898 s | +1.031 s | +25540 KiB |

The six invocations of this pass fell from 1.014 to 0.162 s and from 1.040 to 0.164 s. None rewrote this input. Focused tests cover successful rewrites and how the original scan handles duplicates, quoted names, forward definitions and allocation failures. Whole selection fell 6.79% across the two run orders. The index added 78 allocations and frees, totalling 26,225,152 additional requested bytes per run. Peak RSS rose by about 25 MiB, or 0.52% of the baseline process footprint. All output bytes and retry decisions matched.

## Address-dependency updates

A source-address profile identified four fixed 149,761-byte copies in the binding writer and remover. An independent replay counted 87,753 updates. All began and ended with an empty dependency table. Only a new indexed stack pointer can introduce an owner into an empty table. For other writes and for removal from an empty table, the selector can update the value map and physical register counts without copying the dependency table. With an indexed pointer or a populated table it still validates the private graph before reserving map capacity and publishes the graph after the binding update succeeds. [Binding publication and removal](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Dependency-table updates | Baseline first | 13.092 s | 12.690 s | +0.402 s | +272 KiB |
| Dependency-table updates | Candidate first | 13.061 s | 12.523 s | +0.538 s | +280 KiB |

Selection fell 3.59% across both pairs. The smaller saving, 0.402 s, exceeded the 0.166 s maximum within-role spread. Peak RSS rose 272–280 KiB. All four outputs and retry sequences matched. The 58 focused tests passed in Debug and ReleaseFast, including populated owners, indexed and unindexed pointers, rollback, borrowed owner names and failures during a map reserve. Results are in `select-body-dependency-copies-20261125/batch-01/timing-01/`.

The raw role times, counters, ordered refusals, allocation summaries and byte comparisons are under `local-state/validations/`. The six per-change families are `select-body-selector-scans-20261125`, `select-body-caller-alias-20261125`, `select-body-accumulator-snapshot-20261125`, `select-body-verifier-labels-20261125`, `select-body-readonly-offsets-20261125` and `select-body-dependency-copies-20261125`. Each accepted comparison is in the family's `batch-01/timing-01/`. The combined source and functional checks are in `select-body-followup-stack-20261125/batch-01/`.
