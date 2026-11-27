# Compile time for the saved Select.body

## Original compiler and final compiler

Across the two orders, whole-function selection time fell 84.09% and block-lowering time fell 89.95%. Each row is a fresh CPU-pinned process. The elapsed column ends after the single-function relocatable ELF has been flushed. Peak RSS covers the process.

| Pair | Compiler | Selection | Block lowering | Elapsed through ELF | Peak RSS |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 | Original `2b63fc33` | 42.885 s | 25.693 s | 43.829 s | 4908228 KiB |
| 1 | Final | 6.844 s | 2.635 s | 6.857 s | 4142380 KiB |
| 2 | Final | 6.806 s | 2.541 s | 6.825 s | 4142380 KiB |
| 2 | Original `2b63fc33` | 42.925 s | 25.824 s | 43.785 s | 4908192 KiB |

Each process uses the complete saved module context and selects `codegen.aarch64.Select.body` through the x86_64 backend. The measured selection interval starts at selector entry and ends before writing the single-function relocatable ELF. The run also records elapsed time through the ELF flush and process peak RSS. Every accepted compiler emits the same 202,927 machine instructions, 8,375 labels, 8,877,621-byte machine snapshot and 1,427,792-byte ELF. The comparison checks the complete live outputs, selected owner, semantic counters and eight ordered outcomes, including the partial refusals and final success.

The performance claim applies to this saved function and compiler configuration. The integrated suites exercise programs and distribution rows for correctness. The follow-up study measured complete Zig application-object emission and fresh-cache ReleaseFast builds of both projects. [Whole-object and cold-build measurements](whole_object_transfer_20261126.md)

The cumulative baseline is `2b63fc33`, which already includes the word-truncation index and the earlier CFG liveness improvements. Its matched comparison covers the compiler changes after that commit. Earlier historical selection times are available in their respective per-change reports.

The final comparison used the original and accepted ordinary executables in baseline–candidate, candidate–baseline order. Each role's allocation records matched its own earlier verified replay. The machine snapshot SHA-256 was `a127573ba03e922afc12cbacf16669938de9ea6f50b964071f796485e906615f` and the ELF SHA-256 was `3d92be35dfbb863ef5c18558a56d58bce0708efe1a724e7727190b9ffc69628d`. The four raw clocks and live byte comparisons are in `local-state/validations/select-body-selection-series-20261125/batch-01/timing-01`. A post-run reporting command required a jqz syntax correction. The corrected reader used the same four retained results.

## Validation

The final private source archives reproduced the nine admitted patches on top of `dd083f72`. The core and serial gates checked the same compiler and test trees as the final hardware profile. The final group passed 2,549 unit tests in each of Debug and ReleaseFast, 77 structural checks, 38 captured-object cases and 27 executable cases.

The standalone ABI differential used the 44,829,496-byte ReleaseFast CLI with SHA-256 `58f865c7c04056a2e6425ebc3e5619d7c7aef7e6791199d674476115773f326b`. All 60 reference and candidate stdout pairs matched, all 120 stderr streams were empty, and all 30 function/mode matches and seven negative controls passed. The stage authenticated the pinned upstream source and stage4 emitter.

All 17 serial distribution gates passed. Fresh exports in ReleaseFast, ReleaseSafe and ReleaseSmall each lowered 100 functions, emitted and linked 100 objects, and passed 12 execution checks. All 237 native canary populations matched their registry across the three modes and both local routes. The six small unchanged Zig programs passed in each mode. The migration program passed 87 matched executions and 603 negative controls, the JSON input program passed 138 executions and 552 controls, and the breadth suite passed 22,788 observations and 54 controls. The upstream C cases matched all six reference and six local executions, including 66 native calls. The private source and install mounts preserved the shared compiler installation, emitter and upstream checkout.

The final source and gate records are under `local-state/validations/select-body-seed-and-operand-stack-20261125/batch-01`. The serial run, direct timing, hardware profiles and storage index are under `local-state/validations/select-body-selection-series-20261125/batch-01`.

## Remaining selection costs

The final selection-only hardware window on the admitted type-proof source lasted 6.900079128 seconds and recorded 24,499,260,586 user cycles across 1,360 samples, with zero lost samples. The sample matched the ordinary compiler across 26 source deltas, both emitted products, owners, semantic counters and the eight ordered attempts. Sample weights describe where this run spent cycles. The separate paired runs supply the performance comparisons.

- Memory copies accounted for 16.21% of sampled cycles across 268 samples. A 149,761-byte transaction-domain transfer remained visible. Writing the active prefix into the enclosing destination had left a full aggregate move in the generated code. A separate empty-domain constructor emitted a 149,761-byte memset in both constructors and a subsequent full memcpy in the value transaction. The GEP caller's successful copy removal was already present. Other large transfers came from distinct call sites, including a load and a scalar cast where the tested change still moved the enclosing aggregate.
- SSA outgoing-set insertion accounted for 1.377 billion cycles at two source lines. The four-solve replay had already skipped 8,225,934 repeated deliveries. It retained 3,975,183 fresh insertions, 151,152 other nonfull duplicates and 3,536 full-table duplicates. Skipping the full-table operation can change growth and allocation-failure behavior. The remaining duplicate count limits the scope for extending the same shortcut.
- Frame-home interval extension took 6.25% self. The changed-successor join had passed the complete solver checks and failed the eight-run whole-selection rule. The global lookup and narrow-ABI return checks accounted for 3.51% and 2.71% inclusive. Each also had a focused candidate and two timing blocks. Word-pair temporary naming took 1.20% self after its separate index trial had failed qualification.
- Four additional type-related passes together took 91–94 ms in the two ordinary candidate runs. That is a ceiling on their complete cost. Extending a type guard requires establishing all the original triggers for each pass, including scalar intrinsics and aggregate or attribute spellings.

This closed the series on the type-proof compiler. The fresh rank and completed trials supplied no further specific change with evidence for a reproducible whole-selection gain on this input. The hardware evidence is under `select-body-selection-series-20261125/batch-01/post-wave-07` in the local validation records.

## Incoming liveness, commit readiness and byte-pointer lowering

The SSA solver now keeps each block’s initial incoming names, the outgoing set and a count. A propagated name that survives the block’s definitions adds to the count on its first outgoing insertion unless the initial incoming set already contains it. Enumerating the initial keys first preserves the original backing when equal spellings come from different buffers. The four saved solves reproduced every incoming and outgoing set, all pressure summaries and 3,984,809 canonical incoming-key pointers. The ordinary four-solve totals fell from 1.005 and 0.923 seconds to 0.621 and 0.625 seconds. The two complete selection runs saved 1.172 and 0.683 seconds, and peak RSS fell by 145 and 144 MiB. [SSA planner](../../src/codegen/x86_64/generic_cfg/stage2_planning.zig)

The accumulator commit check scanned 48,555,414 value bindings across 1,722 calls where one tracked binding occupied the accumulator and its canonical name matched the reused value. Checking the canonical map entry saved 172 and 217 ms of selection against an 83 ms same-compiler spread. The original scan still handles manual selectors and multiple aliases. A separate byte-pointer GEP change keeps its transaction in the constructor’s original success payload through execution and cleanup. Disassembly verified that the caller’s 269,952-byte copy disappeared on both constant and dynamic paths. The whole selection saved 157 and 251 ms against a 115 ms spread. [Selector state](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig) · [Byte-pointer GEP](../../src/codegen/x86_64/generic_cfg/composed_selector_memory.zig)

## Word-pair operand validation

On the only attempt that rewrites word pairs, the original validator traversed 51,361 instructions and 8,365 terminators once for each of 100 named pair values. Of 5,972,600 membership queries, 230 matched. The outer loop took 512 ms inside a 790 ms rewrite pass. The admitted implementation visits each instruction’s and terminator’s named operands once and looks up matching names in the pass’s existing pair-value map. The public name-membership helpers keep their existing behavior. [Word-pair legalizer](../../src/codegen/x86_64/generic_cfg/word_pair_values.zig)

The first timing block reduced that pass by 493 and 454 ms. All runs removed 4,839,200 allocations and 774,326,400 allocated bytes. Whole-selection savings averaged 635 ms with the baseline first and 452 ms with the candidate first over the two blocks, both above the 390 ms threshold. All eight runs matched the same machine and ELF bytes, owners, semantic counters and ordered refusals. An earlier preflight stopped before running either compiler. The completed comparisons verified both executable identities and compared private source copies before and after reapplying the profiling patch.

Three other candidates improved individual pass costs. They each received the same four-process comparison and one reversed confirmation. None passed the whole-selection rule.

| Retired candidate | Observed effect | Pooled selection savings, baseline first / candidate first | Required spread |
| --- | --- | ---: | ---: |
| Single-spelling operand visitor | Removed 4,839,200 allocations while retaining the 100 function traversals | +135 / −23 ms | 238 ms |
| Named-definition table index | Saved 228–233 ms across three passes in the first block and added 3.65–3.84 MiB peak RSS | +325 / +45 ms | 352 ms |
| Lazy read-only offset output | Six unchanged passes used 73 allocations instead of 36,686 and peak RSS fell about 218 MiB | +599 / −120 ms | 985 ms |

Later trials used the actual accepted predecessor after each retirement. The per-process clocks and identities are in the `select-body-{seed-liveness,operand-membership,commit-readiness,named-definition-index,readonly-candidates,transaction-return,word-pair-validation}-20261125` families under `local-state/validations/`.

## Register liveness at control-flow and call boundaries

When the selector crosses a control-flow edge, it can prove that no tracked register needs spilling if every occupied register has a known binding and each of those bindings is dead. On the saved function this covered 1,082 searches with multiple bindings and 986 with one binding. The original searches visited 64,021,323 slots and took 278.505 ms. A live binding, missing witness, alias, pair, XMM value or populated dependency table retains the original ordered scan. Tests exercise those paths and both transaction restores. Whole-function selection fell from 7.929 to 7.663 seconds with the baseline first and from 8.110 to 7.609 seconds with the candidate first. Both gains exceeded the 181 ms within-compiler spread. Peak RSS rose 88 and 100 KiB. [Boundary spill logic](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

The caller-clobber collector can use the original map entry when exactly one known binding occupies EAX or RAX. It still evaluates that binding's inclusive liveness, appends the live alias through the same fallible operation and performs spills in the original order. In the original-loop census, 811 such calls inspected 25,494,427 entries and appended 130 live aliases. The other 33 occupied calls lacked a sole known key and retain the ordered scan. Tests cover both widths, both transaction restores, populated dependencies, alias preference and allocation failure. The two whole-function comparisons saved 259 and 210 ms against a 147 ms spread. Block lowering saved 207 and 180 ms, and peak RSS fell 132 and 128 KiB. [Caller spill logic](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

## Outgoing SSA liveness and transaction overwrites

Across four SSA solves, 8,225,934 outgoing-set lookups delivered the same original seed to a destination for a second time while its hash table still had insertion capacity. The planner uses a bit per seed and multi-successor destination to detect those repeats. A first delivery still performs the map operation. A full table also performs it, preserving growth, failure behavior and iteration order. The optional index has a 4 MiB budget and the ordinary worklist handles larger cases and allocation failure. Tests cover distinct equal-spelling keys, a full table and partial index allocation failure. [SSA planner](../../src/codegen/x86_64/generic_cfg/stage2_planning.zig)

The exact replay compared every incoming and outgoing set, every first stored key, outgoing-map capacity and iteration order, and all four register-pressure summaries. With the original compiler first the four solves fell from 792.809 to 612.482 ms. In the reverse order they fell from 788.470 to 601.899 ms. Whole selection saved 53.721 and 96.906 ms against a 41.067 ms spread, a 0.95% reduction across the two pairs. Peak RSS fell 1,020 and 1,008 KiB. Actual index storage ranged from 2.57 to 3.81 MB per solve and pending entries shrank from 16 to 4 bytes. These are allocation capacities within the solver. The RSS figures measure each entire process.

A transaction that first overwrites one original value binding now retains the original canonical entry in its existing snapshot buffer. If the transaction rolls back, reconstruction restores that entry at its previous slot and skips any later new binding. Further original changes, growth, nested transactions and foreign restores retain the prior materialization behavior. The observed historical scope contained 644 clean commits with one original overwrite and at most one subsequent insertion. The 167 ms copy time for their seven observation groups also includes two transactions that overwrote twice. Focused tests cover first, middle and last slots, equal spelling with different backing, both transaction owners, full tables and allocation failure.

Against the admitted outgoing-liveness compiler, the candidate reduced selection from 7.659 to 7.237 seconds and from 7.664 to 7.220 seconds. The 422 and 444 ms gains exceeded the 17 ms same-compiler spread. Block lowering saved 175 and 337 ms. Peak RSS rose 768 and 760 KiB. The first focused build stopped on an ambiguous expected union type in a test. Typing the expected value explicitly preserved both production files, and all 12 named tests passed in Debug and ReleaseFast. [Value journal](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

## Shared type checks, global lookup and narrow ABI

A complete negative limb-integer scan can also establish the absence of vector and floating types for the rest of that optional-legalization invocation. The selector uses this proof for the binary128, floating-payload and integer-vector passes. An incomplete scan, opaque operand or potentially matching type takes the original path. Each pass still records its attempt in the original order. Fifteen focused tests passed in each of Debug and ReleaseFast, including positive rewrites, opaque calls and allocation failures. [Optional legalization](../../src/codegen/x86_64/generic_cfg/optional_legalization.zig)

Across the 63 attempts in each ordinary replay, those three passes took 380.0 and 378.5 ms on the baseline, and 5.0 and 7.0 microseconds on the candidate. Collecting the extra type information increased the donor scan by 5.2 and 2.9 ms. Whole selection fell from 7.213 to 6.898 seconds and from 7.386 to 6.863 seconds. Both gains exceeded the 173 ms within-compiler spread. Peak RSS fell by 520 and 92 KiB. The eight ordered outcomes and the full machine and ELF outputs matched.

The original global lookup made 1,662 raw-spelling searches in the same 48,817-entry table. Repeated spellings accounted for 1,393 searches, 44,453,746 table visits and 220.344 ms in the instrumented run. A per-invocation memo of first raw exact hits preserved emitted bytes and all ordered retry outcomes in eight ordinary runs. Its baseline-first and candidate-first whole-selection savings averaged 312.668 and 103.869 ms across both blocks. Each fell below the 346.539 ms largest within-block spread. The global memo was retired. The narrow-ABI trial used the admitted type-proof compiler as its predecessor.

Two of the ten narrow-integer ABI passes rewrote the function. Their original detection scans continued for 50.959 ms after the first positive answer. Emission spent another 74.559 ms repeating a return-policy check on the same original calls. The trial stopped each pure detection scan at its first match and carried the return policy into emission. All 19 focused tests passed in Debug and ReleaseFast. The four candidate processes spent 83–90 ms on the two rewrites, compared with 182–209 ms in the four matching baseline processes. Every process produced identical machine and ELF bytes. Whole-selection savings averaged 151.158 and 84.193 ms by order, below the 195.289 ms spread. The final source retains the original narrow-ABI implementation.

## Paired timings for the final group

Each candidate runs against its admitted predecessor. The comparison repeats once in reverse order when the first block is inconclusive. For a repeated comparison, each order must save more on average than the largest within-role spread from either block. RSS changes are candidate minus baseline.

| Candidate | Run order | Baseline selection | Candidate selection | Saving | Peak RSS change |
| --- | --- | ---: | ---: | ---: | ---: |
| Derived incoming liveness | Baseline first | 9.277 s | 8.105 s | +1.172 s | -148104 KiB |
| Derived incoming liveness | Candidate first | 8.766 s | 8.083 s | +0.683 s | -147712 KiB |
| Operand membership, first block | Baseline first | 8.668 s | 8.555 s | +0.113 s | -8 KiB |
| Operand membership, first block | Candidate first | 8.588 s | 8.661 s | -0.072 s | -60 KiB |
| Operand membership, confirmation | Baseline first | 8.748 s | 8.592 s | +0.156 s | -56 KiB |
| Operand membership, confirmation | Candidate first | 8.855 s | 8.829 s | +0.026 s | +124 KiB |
| Accumulator commit readiness | Baseline first | 9.098 s | 8.926 s | +0.172 s | +704 KiB |
| Accumulator commit readiness | Candidate first | 9.060 s | 8.843 s | +0.217 s | +428 KiB |
| Named definition table, first block | Baseline first | 8.636 s | 8.274 s | +0.362 s | +3924 KiB |
| Named definition table, first block | Candidate first | 8.537 s | 8.494 s | +0.043 s | +3928 KiB |
| Named definition table, confirmation | Baseline first | 8.476 s | 8.187 s | +0.289 s | +3744 KiB |
| Named definition table, confirmation | Candidate first | 8.587 s | 8.539 s | +0.048 s | +3736 KiB |
| Read-only offset output, first block | Baseline first | 9.347 s | 8.695 s | +0.652 s | -222804 KiB |
| Read-only offset output, first block | Candidate first | 8.362 s | 8.677 s | -0.315 s | -223584 KiB |
| Read-only offset output, confirmation | Baseline first | 8.875 s | 8.330 s | +0.545 s | -223316 KiB |
| Read-only offset output, confirmation | Candidate first | 8.486 s | 8.410 s | +0.076 s | -223308 KiB |
| GEP transaction return | Baseline first | 9.075 s | 8.918 s | +0.157 s | +492 KiB |
| GEP transaction return | Candidate first | 9.190 s | 8.939 s | +0.251 s | +500 KiB |
| Word-pair validation, first block | Baseline first | 9.304 s | 8.714 s | +0.590 s | -480 KiB |
| Word-pair validation, first block | Candidate first | 8.914 s | 8.846 s | +0.068 s | -556 KiB |
| Word-pair validation, confirmation | Baseline first | 9.278 s | 8.597 s | +0.680 s | -12 KiB |
| Word-pair validation, confirmation | Candidate first | 9.404 s | 8.567 s | +0.837 s | +108 KiB |
| Boundary spill check | Baseline first | 7.929 s | 7.663 s | +0.267 s | +88 KiB |
| Boundary spill check | Candidate first | 8.110 s | 7.609 s | +0.501 s | +100 KiB |
| Caller-clobber alias | Baseline first | 8.163 s | 7.904 s | +0.259 s | -132 KiB |
| Caller-clobber alias | Candidate first | 8.016 s | 7.806 s | +0.210 s | -128 KiB |
| Outgoing liveness | Baseline first | 7.873 s | 7.819 s | +0.054 s | -1020 KiB |
| Outgoing liveness | Candidate first | 7.914 s | 7.817 s | +0.097 s | -1008 KiB |
| Transaction overwrite | Baseline first | 7.659 s | 7.237 s | +0.422 s | +768 KiB |
| Transaction overwrite | Candidate first | 7.664 s | 7.220 s | +0.444 s | +760 KiB |
| Shared type proof | Baseline first | 7.213 s | 6.898 s | +0.315 s | -520 KiB |
| Shared type proof | Candidate first | 7.386 s | 6.863 s | +0.523 s | -92 KiB |
| Global lookup memo, first block | Baseline first | 7.169 s | 6.660 s | +0.510 s | -244 KiB |
| Global lookup memo, first block | Candidate first | 6.823 s | 6.745 s | +0.078 s | -228 KiB |
| Global lookup memo, confirmation | Baseline first | 6.943 s | 6.827 s | +0.116 s | -248 KiB |
| Global lookup memo, confirmation | Candidate first | 6.838 s | 6.708 s | +0.130 s | -240 KiB |
| Narrow ABI checks, first block | Baseline first | 6.842 s | 6.728 s | +0.114 s | +308 KiB |
| Narrow ABI checks, first block | Candidate first | 6.847 s | 6.793 s | +0.054 s | +324 KiB |
| Narrow ABI checks, confirmation | Baseline first | 7.047 s | 6.859 s | +0.188 s | +304 KiB |
| Narrow ABI checks, confirmation | Candidate first | 6.851 s | 6.737 s | +0.114 s | +312 KiB |

## Earlier qualification rounds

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
