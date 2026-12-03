# G2.1 native Debug correctness after an incremental edit

**G2.1 native incremental Debug failed two qualification checks on baseline x86-64 GNU/Linux.** A signed 128-bit multiply lost its overflow flag in both clean and edited programs. GDB and LLDB also missed the edited-function source breakpoint under watch. A separate checked addition trapped correctly and its panic identified the edited application line. Keep the measured fast watch loop available for experiments. General Debug adoption depends on fixing the overflow result and qualifying source breakpoints. [Per-check verdicts](native_debug_correctness_20261203.checks.jsonl) · [Toolchain improvement plan](../plans/2026-12-03-zig-toolchain-improvements.md#2-qualify-a-fast-debug-route)

The December 3 runs used project revision `d3a20d26`, the shipped G2.1 archive (`b47594d8…`) and its Zig 0.17.0 driver at `bd0e36fa` (`f8b24bfd…`). The native application builds used the driver's x86-64 backend. Each stage that produced a result verified the driver and bundled provider hashes. The earlier wide-multiply finding used ReleaseFast. The results below are for Debug. [Package manifest](artifacts/zig-z_llvm-releasefast-x86_64-linux-gnu-g2.1.json) · [Driver and provider identities][identities] · [Historical finding](llvm_free_self_rebuild_20261119.md)

## Arithmetic oracle

The original `times10` reads two runtime `u64` limbs, joins them as bits of an `i128` and calls `@mulWithOverflow(number(a), @as(i128, 10))`. Row 32 of the historical corpus supplies low limb `0x999999999999999a` and high limb `0x1999999999999999`. Ten times the low limb is `6 × 2^64 + 4`. Ten times the high limb is `2^64 − 6`. Together these give low limb 4, high limb 0 and overflow flag 1. The control input 7 requires low limb 70, high limb 0 and flag 0. [Frozen source][origin] · [Original input and expected values][historical]

| Native Debug executable | Row 32 observed flag, high, low | Control observed flag, high, low | Arithmetic verdict |
| --- | --- | --- | --- |
| Fresh, nonincremental | 0, 0, 4 | 0, 0, 70 | Wrong overflow flag |
| Incremental watch before edits | 0, 0, 4 | 0, 0, 70 | Wrong overflow flag |
| Same watch after editing `times10` | 0, 0, 4 | 0, 0, 70 | Wrong overflow flag |

All six invocations exited zero. The clean program included the byte-for-byte frozen source followed by a CLI driver. The first save inserted an output statement directly inside `times10`, leaving the signed multiply and limb conversions intact. Both edited invocations printed the new witness before the numerical result. The failure occurs in a fresh native build as well as under the watcher. [Clean commands and streams][clean] · [Edited case][wide] · [Edited control][small] · [Exact source revisions][protocol]

The 14-line Zig CLI below also returned flag 0 and bits 4. Decreasing the operand by one produced flag 1 and bits `fffffffffffffffffffffffffffffffa`, the correct wrapped representation of `2^128 − 6`. In an independent replay, the same SDK compiled the original unmodified Zig file into a Debug object. The original C caller, linked with the host C compiler, disagreed with the historical oracle on 8 of 91 composite rows, at zero-based indices 24, 25, 26, 32, 33, 34, 35 and 90. The complete 91-row output was byte-identical to the historical native ReleaseFast output. On row 32 both multiply entry points returned flag 0 with bits 4, and the decimal parser accepted 5. [Reduced outputs and original caller commands][isolation] · [All 91 comparisons][matrix]

The row 32 instruction trace in the Debug object locates the lost information. Adding 6 to the high partial product `fffffffffffffffa` produced zero with the carry flag set. The emitted loop saved that carry in `r13b`. On the next partial product, `shl r13b,4` changed 1 to 0x10 with the processor carry flag clear. The function returned a cleared overflow bit. This identifies the native multiword multiply's carry handling as the path to repair. The pinned driver contains the matching add-with-carry and shift sequence in the x86-64 lowering of `mul_with_overflow`. [Native lowering](https://github.com/alogic0/zig/blob/bd0e36fa/src/codegen/x86_64/CodeGen.zig#L54592-L54606) · [Instruction and register trace][carry] · [Edited watch function disassembly][assembly]

## Safety and source locations

The second save changed the checked addition in `editedValue` from `input + 1` on line 45 to `input + 2` on line 47. For runtime input 40, the result changed from 41 to 42. Input 254 changed from returning 255 to an integer-overflow panic, exit 134. GDB independently observed SIGABRT. The program's panic output identified `main.zig:47:18 in editedValue`, displayed `return input + 2;` and identified the caller on line 56. **The safety trap and application source-frame checks passed.** This check covers the two application frames. The runtime's own `_start` frame displayed an unrelated standard-library line. [Before-edit boundary input][prior] · [Application panic][panic] · [Signal and stack][signal]

The first watch session ran `taskset -c 6 "$sdk/bin/zig" build run -j1 -fincremental --watch --verbose` using its own caches. The graph set Debug, baseline `x86_64-linux-gnu`, `.use_llvm = false` and `.use_lld = false`. Compiler PID 3826486 was present at all three revisions with `-fincremental --listen=-`. The executable SHA-256 changed from `666ca0cd…` to `8c204dee…` to `b21a861d…`. The runner published revisions 0, 1, 1, 2, 2. The pinned driver's flags select `Elf2` for watch and `Elf` for the initial fresh build. [Build graph][graph] · [Compiler processes][processes] · [Watch log][session] · [Final artifact identity][artifact]

## Source breakpoints

**The edited-function source breakpoint failed under incremental watch.** The first attempt with GNU GDB 15.1 exited 139 while reading the compilation-unit header. A second watch session repeated the edits and ran GDB and LLDB 18.1.3 on the same executable at each revision. Each debugger was asked for the exact source file and line with runtime input 40. The result required a stopped frame in `editedValue` at that line, the edited expression, the continued program's output and normal termination. [First GDB diagnostic][gdb-error] · [Paired commands, streams and exit statuses][paired]

| Executable | Requested line | GDB 15.1 | LLDB 18.1.3 |
| --- | --- | --- | --- |
| Watch before either edit, `Elf2` | 44 | DWARF header error, exit 139 | Breakpoint pending, program ran through and printed 41 |
| Same watch after both edits, `Elf2` | 47 | DWARF header error, exit 139 | Breakpoint pending, program ran through and printed 42 |
| Clean edited source, explicit `Elf2` | 47 | DWARF header error, exit 139 | Breakpoint pending, program ran through and printed 42 |
| Clean edited source, explicit `Elf` | 47 | Stopped in `main` on line 51 and exited zero after continuing | **Stopped in `editedValue` at 47:18**, displayed `return input + 2;`, continued to 42 and exited zero |

Both clean controls used the same edited source, native Debug flags and separate empty caches with `-fno-incremental`. The first selected `-fnew-linker`, the second `-fno-new-linker`. Failure on clean `Elf2` establishes that the two watch edits are unnecessary to trigger the breakpoint problem. LLDB also warned about a DWARF form on the successful clean `Elf` run. The clean `Elf` plus LLDB invocation is a source-breakpoint workaround for this fixture. The arithmetic gate still applies to native Debug builds. [Tested clean build command][elf-command] · [LLDB stop and continuation][lldb-stop] · [GDB's actual stop][gdb-stop]

## Reproduce the arithmetic check

From the repository root with the G2.1 SDK extracted, point `sdk` at the directory containing its `bin` and `lib` directories. The two executable arguments are hexadecimal, low limb first. [SDK package manifest](artifacts/zig-z_llvm-releasefast-x86_64-linux-gnu-g2.1.json) · [Reduced Zig fixture](native_debug_i128_times10.zig)

```sh
"$sdk/bin/zig" build-exe docs/evidence/native_debug_i128_times10.zig \
    -O Debug -target x86_64-linux-gnu -mcpu baseline \
    -fno-llvm -fno-lld -fno-incremental -j1 -femit-bin=./times10-debug
./times10-debug 999999999999999a 1999999999999999
./times10-debug 7 0
```

The row 32 invocation prints `flag=0 bits=00000000000000000000000000000004`. A corrected compiler must print the same bits with `flag=1`. The control must keep `flag=0` and end in `0046`. [Exact compiler and program commands][isolation]

The local evidence retains the original source revisions, commands, stdout, stderr, exit codes and debugger transcripts. One preliminary isolation attempt stopped during the SDK identity scan. Its untouched binaries matched both expected hashes on rescan. It supplied zero runtime observations. The collector removed all five cycle-owned workspaces. [Investigation and removal receipts][closure]

[origin]: ../../local-state/validations/llvm-dependency-removal-20261119/distribution-01/procedure/wide-native-origin.zig
[historical]: ../../local-state/validations/llvm-dependency-removal-20261119/rebuild-01/wide-user-selected
[clean]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/clean-01
[wide]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/r1-wide.stderr
[small]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/r1-small.stderr
[protocol]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/protocol
[prior]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/prior-boundary.stderr
[panic]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/edited-boundary.stderr
[signal]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/trap-trace.stdout
[graph]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/protocol/build.zig
[processes]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/r2.processes
[session]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/session.stdout
[artifact]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/r2-artifacts.json
[gdb-error]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/breakpoint.stderr
[paired]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/debugger-02
[elf-command]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/debugger-02/clean-elf-build.command
[lldb-stop]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/debugger-02/clean-elf-lldb.stdout
[gdb-stop]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/debugger-02/clean-elf-gdb.stdout
[identities]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/watch-01/bin-identities.json
[isolation]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/isolate-02
[matrix]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/isolate-02/matrix.jsonl
[carry]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/isolate-02/carry-trace.stdout
[assembly]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/debugger-02/r2-address-assembly.stdout
[closure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-03-debug/closure.md
