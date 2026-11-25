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

The selector still reserves the snapshot buffer up front. For a tracked transaction it can defer the copy through one insertion into an available hash-table bucket, because that insertion leaves every original entry in place. Before a rehash, overwrite, removal, second insertion, nested transaction or rollback, it can reconstruct the original snapshot in order, skipping the newly inserted binding. A clean commit releases the unused buffer. The dedicated accumulator transactions and manually constructed selectors retain their original capture behavior. Tests compare eager and deferred restoration with colliding keys, a tombstone, nesting and allocation failures. [Transaction snapshots](../../src/codegen/x86_64/generic_cfg/value_use/core.zig) · [Binding updates and restoration](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

| Run order | Selection before | Selection after | Block lowering before | Block lowering after |
| --- | ---: | ---: | ---: | ---: |
| Baseline first | 29.671 s | 20.512 s | 20.858 s | 12.078 s |
| Candidate first | 27.632 s | 20.867 s | 19.121 s | 12.574 s |

Across both pairs, selection time fell 27.79% and block lowering fell 38.34%. Both gains in selection time, 9.159 s and 6.766 s, exceeded the 2.039 s largest same-binary difference. Peak RSS was 352 and 344 KiB lower. All four machine and ELF outputs and retry sequences matched. Both focused build modes passed all 624 tests. Raw counts, source identities and ordinary timings are under `local-state/validations/select-body-value-snapshot-20261125/batch-01/`.
