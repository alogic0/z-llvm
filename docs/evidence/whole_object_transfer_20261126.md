# Whole-object emission and cold ReleaseFast builds

On the complete saved Zig module, the `a710e01d` object provider saved **104–107 minutes** against `2b63fc33` and produced the same relocatable ELF in all four runs. Cold ReleaseFast builds saved **99.95 minutes for Zig** and **14.25 minutes for `z_llvm`**. Each project used a fixed workload source and one matched pair. The two commits identify the providers used to build those sources.

## Complete Zig application object

| Run order | Baseline elapsed | Candidate elapsed | Minutes saved | Reduction | Peak RSS, baseline / candidate |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline first | 10,898.393 s | 4,476.246 s | 107.036 | 58.93% | 5,194,564 / 5,180,340 KiB |
| Candidate first | 10,733.871 s | 4,486.704 s | 104.119 | 58.20% | 5,984,228 / 5,184,272 KiB |

The **58.57% pooled reduction** uses the sums of the elapsed times. Both orders cleared the prespecified floors of one minute and 2%. The smaller saving of 6,247.167 seconds exceeded the largest difference between repeat runs of the same provider, 164.522 seconds. Each clock ran from launch through process exit. Polling the output size separately bounded the saving through the last ELF byte becoming visible to 6,419.944–6,420.145 seconds in the first order and 6,246.661–6,246.863 seconds in reverse order. [Timing protocol](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/protocol.md) · [Cross-order measurements](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/whole-object-verdict.md)

Both ordinary G3 providers were built with the same published G2 SDK, driver and object provider, using fresh private caches, `-j1`, stripped ReleaseFast and baseline x86_64-linux-gnu. The builds took about 77 minutes each before replay. Each replay used a fresh process on CPU 6, the warmed 291,591,339-byte `zig.optimized.ll` (SHA-256 `e8ce049048c137d8722ae3f07606c2136ca7fe8d590f2dd4ef0d1a01df9218a1`) and the captured reachable-codegen arguments. [Provider and input identities](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/provenance.md) · [Build checks](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/builds-ready.md)

Every run selected and emitted all 65,078 functions with zero failures and reported 48,817 globals. The independent ELF walk matched the definitions and all three aliases to their target addresses and sizes. All four live objects and all 161 diagnostic lines were byte-identical. The 102,821,656-byte object had SHA-256 `4003bba66d64975f52fd4a3c6a68c590640f90e0d86a1bd7b47455e86463dccd`. [Four-object comparison](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer-pair-ba-01/cross-order.txt)

Host paging varied. The baseline had 131,898 major faults in the first order and the candidate had zero. In reverse order they had 15 and 12, and the baseline still used 6,244 more CPU seconds. The table reports raw wall time. The baseline’s peak RSS also varied substantially across orders. [Host and process counters](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/whole-object-verdict.md#host-and-child-observations)

## Cold builds

Each project used one matched build pair. Each arm started with empty private compiler caches and installation directories. The host used its normal filesystem cache. Both providers used the same guest executable path with the pinned G2 driver, SDK, sources and project flags. The end-to-end clock includes the entire container build invocation. Native emission and optimization times come from the four actual application and compiler-runtime provider processes. Their intervals are part of the end-to-end clock. [Cold-build protocol](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/cold-protocol.md)

| Project and clock | Baseline | Candidate | Minutes saved |
| --- | ---: | ---: | ---: |
| `z_llvm` whole build | 3,042.044 s | 2,187.252 s | **14.247** |
| `z_llvm` application emission | 2,197.871 s | 1,345.275 s | 14.210 |
| `z_llvm` compiler runtime emission | 53.179 s | 52.731 s | 0.007 |
| Zig whole build | 14,114.435 s | 8,117.548 s | **99.948** |
| Zig application emission | 10,637.130 s | 4,484.311 s | 102.547 |
| Zig compiler runtime emission | 50.912 s | 52.960 s | −0.034 |

For `z_llvm` at `8c91f09e`, the baseline ran first. Total build time fell **28.10%**. The two emission calls accounted for 99.8% of the observed saving. The builder and optimized IR matched across providers for both the application and runtime. The linked application object, runtime object, runtime archive and 100,083,380-byte installed executable also matched byte for byte. [Phase clocks, linked products and input comparisons](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer/zllvm-verdict.md)

For Zig at `bd0e36fa`, the candidate ran first. The full build fell from 3h 55m 14s to 2h 15m 18s, a **42.49% reduction**. The candidate saved 102.55 minutes in application emission. Application optimization took 134.74 seconds longer, and runtime emission took 2.05 seconds longer. Both builds supplied the exact saved `zig.optimized.ll` to the emitter and linked the exact object from the four standalone replays. [Baseline input](../../local-state/validations/whole-object-transfer-20261126/batch-01/cold-zig-baseline-01/zig-capture-comparison.json) · [Candidate input](../../local-state/validations/whole-object-transfer-20261126/batch-01/cold-zig-candidate-01/zig-capture-comparison.json)

The installed Zig executables had different hashes. Both compiler-runtime IR files used different spellings for the same 28 private globals. A one-to-one substitution accounted for the full IR difference. The runtime objects matched in every allocated section and all 2,449 relocations. The installed executables matched in the headers and contents of all three loadable segments. The remaining file differences came from local symbol names, the resulting string offsets and file layout, and padding. The runtime emission row uses these two differently spelled inputs. [Runtime and installed ELF comparison](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer-cold-zig-runtime-01/classification.jsonl) · [Installed load segments](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer-cold-zig-01/installed.comparison.json) · [Six build and provider clocks](../../local-state/validations/whole-object-transfer-20261126/batch-01/reviewer-cold-zig-01/timing.jsonl)

The earlier 84.09% reduction measured selection of one function, `codegen.aarch64.Select.body`. The 58.57% whole-object reduction reproduced in both orders. The 42.49% and 28.10% cold-build reductions each describe one observed pair on this host. [Saved-function measurements](select_body_selection_costs_20261125.md)
