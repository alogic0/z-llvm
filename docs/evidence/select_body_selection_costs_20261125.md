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

## Snapshot and lookup costs on the saved function

A hardware profile of the compiler at `8bbbe060`'s runtime source attributed 9.71% of selection cycles to value-snapshot materialization from binding removal. Copying the fixed-size address-dependency table at transaction entry accounted for another 3.03%. Those two costs have different causes. The value snapshot preserves ordered bindings for rollback. The address-dependency snapshot owns an inline table with 192 owner slots and records how many are active. [Selector state](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

The observer followed 54,590 transactions. In 6,380 committed transactions a single original binding was removed before any insertion, followed by either zero or one new binding. Copying the original bindings in these cases moved 20,504,844,416 bytes in 1.567 seconds. The original map can leave a tombstone or reuse that slot for another binding. A rollback still needs the removed key, original value, and original position relative to the surviving keys. Focused tests exercise same-slot reuse, equal keys with different backing storage, nested transactions, growth and failure. Across 48,269 value-use and 6,321 accumulator captures, every address-dependency table was empty. All three restores were empty too. Populated tables require copies of the active owners and their inline names into independently owned storage.

Two register helpers visited 220,101,463 bindings in occupied-register searches. On every one of those 7,900 calls, the queried register had a single scalar binding, no register-pair binding and an empty address-dependency table. The original conflict scans took 0.561 seconds and the scalar-name searches took 0.480 seconds. Correctness for a direct lookup depends on the identity of the key actually stored in the value map. Replacing a binding with an equal spelling can retain the previous key's backing storage. The multiple-alias, ignored-name and populated-dependency cases still have ordering and error behavior to preserve.

All 19,512 aggregate pointer queries returned no view. The recursive searches visited 95,682,668 instructions in 0.804 seconds. Every successful view needs a qualifying pair-of-f32 allocation in that immutable function and module context. Each retry input had 5,938 named default-address-space allocations and none qualified. Checking the necessary root condition on the four inputs that actually received a query took 4.7 milliseconds. Positive, removed and forward roots remain relevant to other functions.

Word-pair legalization requested 380 generated names in its single rewriting invocation. The original collision checks examined 19,517,180 instruction slots and 3,178,700 block names. The resulting serials ran from 0 through 379. Separately, all 21 integer-vector legalization invocations left this input unchanged but requested 213,339,856 bytes and 457,610,000 bytes of allocation growth per complete replay. The candidate defers constructing replacement block arrays until the first rewrite. A late rewrite must still retain preceding instructions and give the resulting function independent arrays.

## Removal rollback, active dependency records and scalar register lookup

On an original binding removal, the selector saves the key and binding in the already reserved snapshot storage. It records the key's original slot position before deletion. If a rollback needs the ordered snapshot, the selector uses that position to place the removed entry among the survivors. A clean commit can discard the saved record. Both transaction kinds keep the eager path for mutations outside the tracked cases. A separate change copies the active address-dependency records into independent inline storage at capture and restore. The destination retains the original fixed capacity.

For scalar registers the selector records a borrowed canonical map key with its occupancy counts. It can answer a conflict query directly when the register has exactly one known scalar binding and no pair binding. A liveness query also checks the dependency state and any ignored spelling. The general search covers ambiguous occupancy and preserves the error order when dependencies are populated. [Selector bindings and rollback](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig) · [Transaction capture](../../src/codegen/x86_64/generic_cfg/value_use/core.zig)

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Removal journal | Baseline first | 12.575 s | 11.174 s | +1.401 s | +4 KiB |
| Removal journal | Candidate first | 12.609 s | 11.174 s | +1.435 s | -4 KiB |
| Domain snapshot, first block | Baseline first | 11.224 s | 11.167 s | +0.058 s | -60 KiB |
| Domain snapshot, first block | Candidate first | 11.196 s | 10.975 s | +0.221 s | -56 KiB |
| Domain snapshot, confirmation | Baseline first | 11.535 s | 11.064 s | +0.471 s | -64 KiB |
| Domain snapshot, confirmation | Candidate first | 11.388 s | 11.184 s | +0.204 s | -64 KiB |
| Sole scalar binding | Baseline first | 11.326 s | 10.095 s | +1.231 s | +68 KiB |
| Sole scalar binding | Candidate first | 10.972 s | 10.096 s | +0.875 s | +72 KiB |

The removal change reduced whole selection by 11.26% across the two run orders. Its smaller saving was 1.401 s, against 0.033 s of same-compiler variation. For the dependency snapshot, the first result triggered the predeclared second block. Across all eight runs the means by order were 264 ms and 213 ms, both above the larger 191 ms spread. The scalar lookup reduced whole selection by 9.45% across its two pairs. Its smaller saving, 0.875 s, exceeded the 0.354 s spread. Machine and ELF bytes, owners, counters and all eight ordered selection and refusal outcomes matched in every run. The three focused suites passed 191, 121 and 41 tests respectively in each of Debug and ReleaseFast.

The word-pair name index was retired on the saved function. The targeted pass improved in both initial pairs, but the initial whole-selection gains were −45.657 ms with baseline first and +227.519 ms with candidate first. The confirmatory block gave +91.469 and +144.623 ms. The pooled mean gains, 22.906 and 186.071 ms, both fell below the predeclared 279.312 ms comparison threshold. All eight runs retained exact machine output, ELF and ordered outcomes. The later snapshot and lookup trials use the accepted dependency-copy compiler as their starting point.

## Aggregate pointer views

On the first named pointer query, each production selector checks for a named allocation of a pair of floats in the default address space. It remembers the answer for its immutable function and module context. If a root is possible, the original recursive search determines the view, including PHI inputs and removed or forward definitions. An absent root rules out all such views for that selector. [Pointer view and root test](../../src/codegen/x86_64/generic_cfg/aggregate_object.zig)

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Aggregate pointer root check | Baseline first | 10.150 s | 9.900 s | +0.249 s | +48 KiB |
| Aggregate pointer root check | Candidate first | 10.100 s | 9.743 s | +0.357 s | -8 KiB |

The two savings were 249.5 and 357.2 ms, above the 157.6 ms same-compiler spread. Whole selection fell 3.00% across the pairs. All four canonical machine outputs, ELF binaries and eight-step selection histories matched. The 16 focused tests passed in both modes, including direct and recursive views, named types and changes of context.

## Integer-vector legalization

The vector legalizer now creates replacement block arrays at the first instruction, parameter or terminator it rewrites. If that first rewrite occurs late, it copies the earlier blocks and preserves the original instruction prefix ahead of the replacement. A scalar function that needs no rewrite can return without allocating output blocks. A late-rewrite test verifies independent ownership for the blocks before and after the changed instruction. [Integer-vector legalizer](../../src/codegen/x86_64/generic_cfg/integer_vectors.zig) · [Focused tests](../../src/codegen/x86_64/generic_cfg/integer_vectors_tests.zig)

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Lazy integer-vector candidate | Baseline first | 9.667 s | 9.393 s | +0.274 s | -642852 KiB |
| Lazy integer-vector candidate | Candidate first | 9.666 s | 9.301 s | +0.365 s | -642836 KiB |

All 21 invocations on this function left the input unchanged. Within this pass, allocation calls fell from 125,912 to zero and requested bytes plus growth fell from 670,949,856 to zero in each replay. Pass time fell from 398 to 157 ms and from 388 to 158 ms. Process peak RSS fell by about 628 MiB in each order. The whole selection gains of 274 and 365 ms exceeded the 92 ms same-compiler spread. Every machine output, ELF and ordered selection decision matched. All 143 focused tests passed in Debug and ReleaseFast.

The five admitted changes and the retired name index have separate evidence under `local-state/validations/` in the `select-body-{removal-snapshot,transaction-dependencies,occupied-registers,aggregate-pointer-views,integer-vector-candidates,word-pair-temporaries}-20261125` families. The dependency snapshot and the retired index each have two complete timing blocks. The other four admissions used their first block. The combined source and functional validation run belongs to `select-body-snapshot-lookup-stack-20261125/batch-01`.

## Register searches and liveness propagation

On the integer-vector compiler, a selection-only hardware sample recorded 42.28 billion user cycles over 11.039 seconds. The original register searches, machine-frame liveness joins and SSA name-set insertions each accounted for a measurable part of that interval. The ordinary compiler selected the same saved function in 9.393 and 9.301 seconds in its last paired comparison.

Four accumulator searches visited 146,329,769 bindings in 6,537 calls where the value table had a single known accumulator binding and no address dependencies. These searches took 1.366 seconds in the observer. A separate scalar lookup during register clobbering visited 70,784,859 bindings in 4,917 calls and took 0.430 seconds. At control-flow boundaries, just 993 of 2,307 searches had a single eligible binding across the accumulator, scalar registers, register pairs and XMM registers. Those calls accounted for 29,463,194 visits and 0.215 seconds. The counts exclude actual spilling, PHI publication, binding removal and rollback. The fixtures also exercise ambiguous aliases, ignored names, populated dependency tables and restored state.

Frame-home coloring solved ten batches over 12,143 machine blocks. In the first batch, 130,680 revisits to blocks with at least three successors read 13,835,264 successor rows. Only 347,478 of those rows had changed since that block's prior read. The proposed join starts with the previous incoming row and adds changed successors before reapplying the block's backward transfer. For each group that transfer either retains a bit or sets it to a fixed value, so the result is the same as rejoining every successor. A self-edge can change at the prior read's own worklist step. A 4,099-group reference solver checks the resulting interval endpoints across full and partial writes, cycles, duplicate edges and a short final batch. A deliberately broken join moved the start of one interval from 24 to 36 and failed the named test in the managed mutation check.

The SSA solver made 19,322,494 raw-name hash queries while propagating 29,139 seed records through four solves. A candidate that carries a seed's hash alongside its spelling retains raw byte equality and the first stored key on duplicate insertion. Its four canonical incoming/outgoing set files total 56,458,886 bytes and match the reference digests, as do all four pressure summaries. The additional pending storage was 12,960 bytes in each small solve and 2,868,184 bytes in each large solve. These figures use the actual capacities after allocator growth.

A separate transaction-construction trial wrote active dependency owners directly to the destination field. Its source passed 123 focused tests in each mode. In the generated code, the original 149,761-byte copies became 149,768- and 149,769-byte copies of enclosing values at the same hot constructors. The trial ended at assembly inspection.

Using one known accumulator name in the four eligible searches saved 1.014 and 0.894 seconds in the two orders, compared with a 0.186-second spread. Both runs reduced block lowering by more than 0.84 seconds. Peak RSS fell by 408 and 424 KiB. The 21 focused tests passed in both Debug and ReleaseFast, including restored physical facts and name aliases.

The scalar clobber lookup reused the selector's existing canonical scalar key. The first two gains were 0.510 and 0.210 seconds against a 0.268-second spread. In the confirmation block they were 0.229 and 0.380 seconds against a 0.223-second spread. The order-specific means across both blocks were 0.369 and 0.295 seconds, both above the larger spread. The 14 focused tests passed in both modes. All eight timed executions reproduced the same output bytes and ordered selection decisions. [Physical register lookups](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

At control-flow boundaries, using the one eligible binding saved 0.251 and 0.123 seconds in the first block. The smaller result missed the 0.124-second spread by 0.8 ms. In the confirmation, the baseline-first saving was 21 ms and the candidate-first run slowed by 77 ms. The candidate passed 22 focused tests per mode and reproduced the correct outputs in all eight timed executions. The speedup failed to repeat, so the later frame and SSA experiments were rebuilt on the admitted scalar lookup.

The frame-home change passed its reference solver and preserved all eight complete machine and ELF outputs across both timing blocks. In the confirmation, the baseline-first pair saved 0.322 seconds and the candidate-first pair slowed by 0.066 seconds. The pooled gains for the two orders were 0.226 and 0.071 seconds, both below the observed 0.235-second spread. The compiler keeps the original frame-home solver. The subsequent SSA comparison uses the admitted scalar lookup as its baseline. [Machine frame-home coloring](../../src/codegen/x86_64/generic_cfg/machine_stack_homes.zig)

Carrying the string hash in each pending SSA entry saved 195 and 73 ms in the first timing block, against a 142 ms spread. In the confirmation the candidate took 16 and 108 ms longer than the scalar-lookup compiler. The pooled results were an 89 ms saving with the baseline first and an 18 ms slowdown with the candidate first. Peak RSS increased by 1,772 to 1,792 KiB over the four pairs. All eight runs reproduced the exact machine and ELF bytes, selector ownership, counters and ordered retry outcomes. The compiler retains its existing string-key representation. [SSA worklist](../../src/codegen/x86_64/generic_cfg/stage2_planning.zig)

The independent ordinary comparisons are in the `select-body-{sole-accumulator,pure-scalar,singleton-boundary,frame-home-joins,liveness-hashes}-20261125` families under `local-state/validations/`. The two admitted register changes are the source of the `select-body-register-and-liveness-20261125/batch-01` core, ABI and integrated suites and the series' `post-wave-03` hardware profile. The final hash-only comparison used `liveness-hashes/candidate-03`, qualified by `focused-03` and `correctness-03` on the scalar-lookup baseline.


## Whole-function comparisons

| Change | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Single accumulator binding | Baseline first | 9.651 s | 8.636 s | +1.014 s | -408 KiB |
| Single accumulator binding | Candidate first | 9.465 s | 8.570 s | +0.894 s | -424 KiB |
| Scalar clobber lookup, first block | Baseline first | 8.715 s | 8.205 s | +0.510 s | -168 KiB |
| Scalar clobber lookup, first block | Candidate first | 8.447 s | 8.237 s | +0.210 s | -168 KiB |
| Scalar clobber lookup, confirmation | Baseline first | 8.497 s | 8.268 s | +0.229 s | -164 KiB |
| Scalar clobber lookup, confirmation | Candidate first | 8.720 s | 8.340 s | +0.380 s | -156 KiB |
| Single boundary binding, first block | Baseline first | 8.432 s | 8.181 s | +0.251 s | -4 KiB |
| Single boundary binding, first block | Candidate first | 8.308 s | 8.185 s | +0.123 s | -8 KiB |
| Single boundary binding, confirmation | Baseline first | 8.228 s | 8.206 s | +0.021 s | +0 KiB |
| Single boundary binding, confirmation | Candidate first | 8.203 s | 8.280 s | -0.077 s | +4 KiB |
| Frame-home successor joins, first block | Baseline first | 8.361 s | 8.232 s | +0.129 s | +236 KiB |
| Frame-home successor joins, first block | Candidate first | 8.308 s | 8.099 s | +0.209 s | +244 KiB |
| Frame-home successor joins, confirmation | Baseline first | 8.315 s | 7.993 s | +0.322 s | +240 KiB |
| Frame-home successor joins, confirmation | Candidate first | 8.162 s | 8.228 s | -0.066 s | +232 KiB |
| Carried SSA hashes, first block | Baseline first | 8.409 s | 8.214 s | +0.195 s | +1784 KiB |
| Carried SSA hashes, first block | Candidate first | 8.267 s | 8.194 s | +0.073 s | +1772 KiB |
| Carried SSA hashes, confirmation | Baseline first | 8.250 s | 8.265 s | -0.016 s | +1792 KiB |
| Carried SSA hashes, confirmation | Candidate first | 8.265 s | 8.372 s | -0.108 s | +1792 KiB |
