# Integer legalization on the saved Select.body function

On commit `0bcfb491`, the x86_64 integer legalizer searched the entire function for the source of each eligible zero extension. It was looking for a truncation from 64 bits whose result was extended back to 64 bits. Finding such a pair lets the compiler replace the extension with a mask of the original word. The saved `codegen.aarch64.Select.body` function exercised the case where the search finds no match. [Integer legalizer](../../src/codegen/x86_64/generic_cfg/integer_forms.zig)

## Search cost

In two ordinary replays, integer legalization took 7.64 s and 7.70 s. A separate diagnostic counted each lookup, the instruction slots it examined, and time spent inside the search. All 17 invocations of the pass made 173 searches each, totaling 2,941 misses and 156,914,114 instruction visits. All passes left the input unchanged. Search time accounted for 8.384 s of the 8.425 s spent in the instrumented pass, or 99.5%. The diagnostic reproduced the accepted machine instruction and ELF identities, owner manifest, input context and ordered retry outcomes.

The per-invocation counts and search clocks are in `local-state/validations/select-body-truncated-word-20261124/batch-01/diagnostic-02/searches.json`.

## Implementation and correctness

On the first eligible extension in a pass, the candidate walks the original function once. It indexes named truncations from a 64-bit word by result name and destination width. Later extensions reuse this table. Keeping the first qualifying definition preserves the original lookup order, including when the definition is in a later block. The table uses LLVM identifier equality for quoted names, escaped characters and numeric slots, and expires when the pass returns.

Focused tests check the source operand and mask for successful rewrites and the cast operands and types for misses. They also exercise removed definitions, duplicate spellings, quoted numeric names, mismatched widths and allocation failure during table growth. [Lookup tests](../../src/codegen/x86_64/generic_cfg/integer_forms_tests.zig)

The original scanner and the index both passed the same fixture with four expected masks and three unchanged casts. The candidate passed all 22 focused tests in Debug and ReleaseFast.

## Matched performance

Each row compares a fresh baseline process and a fresh candidate process built with the same pinned Zig 0.17.0 ReleaseFast settings. All four ran on CPU 6 with the ordinary replay profiler.

| Run order | Baseline integer pass | Indexed integer pass | Baseline whole selection | Indexed whole selection |
| --- | ---: | ---: | ---: | ---: |
| Baseline then index | 8.402 s | 0.046 s | 56.188 s | 46.150 s |
| Index then baseline | 8.380 s | 0.048 s | 55.438 s | 46.419 s |

The index reduced total integer-pass time by 99.4% and whole-selection time by 17.1% across the two pairs. The smaller whole-selection gain was 9.018 s. The largest difference between runs of the same binary was 0.751 s. All four runs agreed on the canonical machine instructions, complete ELF bytes, selection owners, input context, all eight ordered retry outcomes and refusal locations.

Across the 17 integer-pass invocations, the index made 102 allocations totaling 353,736 bytes and released all 102. Peak resident memory rose by 424 KiB and 412 KiB in the two pairs. An initial post-run assertion also required identical allocation counts in every other legalizer. One allocation and its release shifted between the integer-vector and pointer-value passes, with equal and opposite byte differences. Both runs of each binary agreed on the counts. Independent readback compared the original timings and live products and checked all legalizer outcomes.

The four replay records are under `local-state/validations/select-body-truncated-word-20261124/batch-01/timing-01/`. The independent review records the allocation difference and the result of comparing the original and indexed compilers on the same inputs.
