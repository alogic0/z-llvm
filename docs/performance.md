# Performance on baseline x86-64 Linux

LLVM produced faster executables on all five workloads in the November 17
comparison. Later changes sped up the locally generated loop and memory-fill
programs. The published compiler also spent over three minutes emitting one
object for `pointer_constants.ll`.

| Measure | Workload and report date | Baseline | Measured result |
| --- | --- | --- | --- |
| Debug edit to program output | Full `z_llvm` CLI, G2.1 native incremental watch, Dec 3, 2026 | Used leaf-function edit, **0.820 s median and 0.841 s p95**. | A shared declaration read in two source files took **1.165 s median and 1.970 s p95**. All 30 shared outputs matched independent clean builds. [CLI edits and latency targets](evidence/native_debug_cli_20261203.md) |
| Debug edit to program output | Upstream `cat`, G2.1 native x86-64, Dec 3, 2026 | Plain watch p95 **10.60 s** with the default `Elf` linker. | Incremental watch with `Elf2` reached **261 ms p95** and **246 ms median**. All 30 distinct edits produced the expected output. [Installed SDK measurements](evidence/native_debug_cat_20261203.md) |
| Compiler time | Full Zig application optimizer, Nov 27, 2026 | G2-built ReleaseFast provider at `e3d436c6`, 48.66–48.69 min | Removing four redundant verifier walks saved **19.18–19.53 min** per invocation (**39.76%** pooled). All four optimized outputs matched byte for byte. [Optimizer measurements](evidence/optimizer_verification_20261127.md) |
| Compiler time | Direct object emission for `pointer_constants.ll`, Nov 19, 2026 | First installed helper (G1), 19.1 s. Same helper source built with LLVM, 1.42 s. | The self-built helper (G2) took **209.2 s**. All three produced the same 240,912-byte object. [Timings and profile](evidence/llvm_free_self_rebuild_20261119.md#pointer-constants-emission-time) |
| Generated-program runtime | Five fixed programs, Nov 17, 2026 | LLVM O3 for ReleaseFast and LLVM Oz for ReleaseSmall | Local programs took **1.39–5.55×** the LLVM O3 time and **1.40–5.57×** the LLVM Oz time. Memory fill had the largest ratio. [All five programs](evidence/generated_program_performance_20261117.md#runtime) |
| Generated-program runtime | Memory fill, Nov 18, 2026 | Previous local implementation and a paired LLVM reference | Bounded stores saved **21.37 ms** per Fast process and **21.63 ms** per Small process against the local baseline. Fast medians were 61.21 ms with the change and 14.95 ms with LLVM O3. [Paired measurements](evidence/loop_and_bounded_memset_20261118.md#original-driver) |
| Generated-program runtime | Loop with 272 inputs, Nov 19, 2026 | Previous local backend `56eb24a6` | Keeping the accumulator in a register saved **36.42 ms** per Fast process and **38.00 ms** per Small process. The change won all twelve pairs in each mode. [Loop measurements](evidence/loop_register_residency_20261118.md) |
| Object and executable size | Register pressure, Nov 17, 2026 | LLVM O3 and Oz, 1,040-byte object and 237,496-byte stripped executable | The local object was **144 bytes smaller** (896 bytes). The local stripped executable was **80 bytes larger** (237,576 bytes). [Object and executable sizes](evidence/generated_program_performance_20261117.md#object-and-executable-bytes) |
| Executable size | Memory fill, Nov 18, 2026 | Previous local stripped executable, 239,288 bytes | The faster fill grew the executable by **288 bytes**, to 239,576 bytes in both modes. The LLVM reference was 238,872 bytes. [Size breakdown](evidence/loop_and_bounded_memset_20261118.md#original-driver) |

The November 17 runtime ratios are medians of twelve same-round comparisons
of complete processes with common drivers and inputs. The later local
improvements each use the baseline named in their row. The G2 measurement
times direct object emission by an already-built compiler. The November 26
study measured complete cold builds of `z_llvm` and Zig. The November 27
optimizer timings cover a single invocation on the saved Zig application input.
[Measurement protocol](plans/2026-11-17-generated-program-performance.md) · [Cold-build measurements](evidence/whole_object_transfer_20261126.md)
