# Compile time for the saved Select.body

These experiments measure the x86_64 selector on the original captured module and the complete `codegen.aarch64.Select.body` function. Each change is compared with its immediate predecessor on the same host. Each timing uses a fresh pinned process. The pair order is reversed for the second comparison. Machine instructions, complete ELF bytes, selection owners and all eight ordered retry outcomes are compared before accepting a result. [Earlier GEP conflict measurement](select_body_gep_20261125.md)

## Scratch-register availability

The original search checked 1,070,378,742 bindings across 41,195 calls. It returned an available register 38,894 times and found a scalar blocker 2,301 times. In every observed call the selector tracked physical bindings and had an empty indexed-address dependency table. Under those conditions its existing scalar and pair counts give the same answer immediately. When either condition fails the selector still searches the bindings, including indexed stack pointers. Focused tests cover both pair limbs, scalar and table aliases, indexed pointers, and restoration after both kinds of transaction. [Selector implementation](../../src/codegen/x86_64/generic_cfg/composed_selector_state.zig)

| Run order | Selection before | Selection after | Block lowering before | Block lowering after |
| --- | ---: | ---: | ---: | ---: |
| Baseline first | 41.916 s | 37.330 s | 24.853 s | 19.944 s |
| Candidate first | 40.974 s | 37.319 s | 24.307 s | 19.568 s |

Across both pairs, selection time fell 9.94% and block lowering time fell 19.63%. The smaller selection gain was 3.655 s. The largest difference between runs of the same binary was 0.942 s. Candidate peak RSS was 48 KiB lower in the first pair and 8 KiB lower in the second. All 396 focused tests passed in both Debug and ReleaseFast. The diagnostic, exact comparisons and raw timings are under `local-state/validations/select-body-scratch-register-20261125/batch-01/`.
