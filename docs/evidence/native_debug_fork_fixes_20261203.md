# Native x86-64 Debug fixes on the G2.1 Zig fork

The shipped G2.1 driver at `bd0e36fa` loses a signed multiplication overflow flag and emits Elf2 debug information that external debuggers cannot reliably use. Two local Zig fork commits address these defects on baseline x86-64 GNU/Linux. The installed SDK and its provider retain their original identities. [Shipped-SDK failure and reproduction](native_debug_correctness_20261203.md) · [Source patches][patches]

## Signed wide multiply

Fork commit `164de547375ae1ad7ccff0d3c3ca501638a2b803` fixes the signed multiword lowering of `@mulWithOverflow` in `src/codegen/x86_64/CodeGen.zig`. The inner loop delays a carry by one partial-product column. At loop exit a carry can remain pending after all discarded high limbs otherwise appear zero. The fix includes that carry in the overflow test and preserves the computed low limbs. The behavior regression exercises both operand orders, signed 128- and 192-bit results, an ordinary exact product and a cross-limb product that fits the wider type. [Fork patch][multiply]

| Check | Result |
| --- | --- |
| Runtime signed `0x1999999999999999999999999999999a × 10` | Low 128 bits `4`, overflow `1` in clean Debug and before and after a watch edit to the multiplying function. |
| Runtime signed `7 × 10` | Low 128 bits `70`, overflow `0` on the same paths. The edited function printed its new revision marker. |
| Complete historical application corpus | All 91 output rows matched the frozen independent oracle byte-for-byte in native Debug and ReleaseFast. |
| Independent comparison against stock LLVM | All 2,704 ordered products matched on result limbs and overflow across signed widths 128, 140, 192 and 256. |

The first arithmetic candidate was bootstrapped from the exact fork commit with stock Zig 0.17.0, using LLVM to build the compiler executable and disabling LLVM extensions in that executable. The candidate's SHA-256 is `f9de13e428e7842e3d8cfe6c89e1c7ad4ab4f07d176d9a93254794b242c3c8fd`. Its native Debug watch retained compiler PID 4031662 across the edit. [Bootstrap and driver identity][arithmetic-build] · [Clean controls and both matrices][arithmetic] · [Watch observations][arithmetic-watch] · [Independent reference comparison][independent]

## Elf2 source lines

Fork commit `1eafa48529df8fa68b0311d56c1aeb8c0f208ed7` repairs both the DWARF contribution layout and the line program. On the shipped clean ELF, synthetic units at `.debug_info+0xd3f3a` and `.debug_line+0x62e55` had version zero. The candidate places the first native contribution immediately after imported debug data, accounts for spare space inside valid contributions and publishes the actual extent of input-only debug sections. A module that goes unused gets a skippable root DIE. Rewriting a header explicitly schedules its final length update, including when the last child stays put. [Baseline sections and reader diagnostics][baseline] · [Elf2 patch][elf2]

The watch line program now uses standard address, file and line instructions. Fixed-width line deltas can be patched when an unchanged function or inlined declaration moves. Standard instructions fill spare line-program bytes. This last change matters on clean builds too. After the version-zero units were fixed, LLVM could resolve `editedValue` and LLDB could stop there on a clean Elf2 build with default DWARF32. GDB still reported a missing line table. [Intermediate clean Elf2 observations][intermediate]

| Final native Debug check | Observation |
| --- | --- |
| Clean, explicitly selected Elf2 | GDB 15.1 and LLDB 18.1.3 both stopped in `main.editedValue` at `main.zig:47`, continued to `value=42` and exited normally. |
| Body edit under native incremental watch | Both debuggers stopped at the same edited expression. The process running the program with input 254 raised an integer-overflow panic. Its application frames reported `main.zig:47:18` and `main.zig:56:53`. |
| Line inserted above the unchanged function | Both debuggers moved their actual stop to `main.zig:48` and continued to 42. Compiler PID 4084885 persisted across all four revisions. |
| Import removed and restored | The executable printed 42, 7 and 42. The imported function disappeared from the decoded DIEs and returned with the import. Each revision’s compilation units walked to the exact end of its section. |

An independent two-file inline-callee check retained the same instruction address while GDB moved its stop from `helper.zig:3` to `helper.zig:5`. Both executions returned 42. [Independent inline-callee review][inline]

[Clean transcripts][clean] · [Watch transcripts, panic and sources][watch] · [Module transitions][modules]

## Validation gates

The final driver passed all 15 aggregate assertions. The arithmetic suite also checked the exact outputs of both runtime input probes and all six focused behavior tests in each mode. The fork's maintained `test-debugger` step passed the new source-line tests in both PIC configurations for GDB and LLDB. LLDB 18.1.3 still reports a DW_FORM diagnostic and limited Zig expression-language support while resolving the tested default-format breakpoints. [Final verdict rows][verdicts] · [Final arithmetic streams][final-arithmetic] · [Debugger suite][suite]

On the standalone arithmetic commit, the full fork behavior suite ran 2,199 tests per mode. Native Debug passed 2,170 with 29 skips. Native ReleaseFast passed 2,168 with 31 skips. Both exited zero. [Full behavior receipts][behavior]

The z_llvm project's serial `distribution-all` run passed all 17 gates. It exercised backend commit `87e9ed71` with stock Zig 0.17.0 and the historical fixture emitter matched to Zig source `1c08b09d`. ReleaseFast, ReleaseSafe and ReleaseSmall each lowered and linked 100 functions from fresh exports. The integrated-executable suite passed, including the seven unchanged Zig programs and the upstream C comparisons. [Distribution log][distribution] · [Command and mounted source identities][integration] · [Integrated-executable receipt][integrated]

Three earlier attempts exposed integration environment differences. A nested build picked up Zig 0.17.1 from `PATH`. Once the driver was pinned throughout, the release workers rejected the shared checkout's revision. Mounting private source checkouts at their required paths resolved that mismatch. The next subgate encountered a read-only storage mount while opening its reader lock. The successful fourth run gave the nested worker the project's normal writable managed storage. [Nested compiler diagnosis][path-failure] · [Revision checks][pin-failure] · [Storage diagnosis][mount-failure]

## Reproduction and scope

The final bootstrap used stock Zig 0.17.0 at SHA-256 `7c61539af19fa4082c94848f1c2b57b89e76dc6cfd5bd4c57764c3caf8f82272`. It built a compiler with SHA-256 `0fdfef9e6e2bb022c949c0b001dcbb80b1269df196ca9f0aa4237a4152406a14` from the local fork commit. For the clean breakpoint check, copy the recorded revision 2 to `main.zig` and run the following commands with the candidate compiler. [Source variants][patches] · [Bootstrap command and hashes][final-build]

```sh
"$candidate" build-exe main.zig -O Debug -target x86_64-linux-gnu -mcpu baseline \
  -fno-llvm -fno-lld -fno-incremental -fnew-linker -j1 -femit-bin=./wide-debug
gdb -nx -nh -q --batch -ex 'set disable-randomization off' \
  -ex "break $PWD/main.zig:47" -ex run -ex frame -ex continue --args ./wide-debug value 40
lldb -x -b -o 'settings set target.disable-aslr false' \
  -o "breakpoint set -f $PWD/main.zig -l 47" -o run -o 'frame info' -o continue -- ./wide-debug value 40
```

For watch, use the recorded build graph and start from revision 0 with `"$candidate" build run -j1 -fincremental --watch --verbose`. The graph sets baseline x86-64 GNU/Linux, Debug, native code generation and native linking. The observer reads the revision printed by the executable and records its path and the compiler PID. It atomically replaces `main.zig` after each revision. [Watch procedure][procedure]

The supplemental DWARF64 experiment has a narrower result. GDB 15.1 stopped in both the mixed Zig/C binary and the GCC-only DWARF64 control. LLDB 18.1.3 left the breakpoint pending on both. The linked Zig/C executable also produced an LLDB CIE diagnostic. An object-only Elf2 link of freestanding C worked with 32- and 64-bit DWARF unit lengths. The default baseline uses DWARF32. [GCC-only control][width] · [Freestanding Elf2 controls][object-only]

The two fixes are available on the local Zig branch `fix/g21-native-debug-20261203`. The collector removed all 34 temporary workspaces and reclaimed 25,366,269,952 allocated file bytes. Source patches, commands, raw results and removal receipts remain available. [Storage closure][closure]

[inline]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-review/inline-01
[path-failure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-01/diagnosis.md
[pin-failure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-02/diagnosis.md
[mount-failure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-03/nested-storage.md
[integration]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-04
[distribution]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-04/check.log
[integrated]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/integration-04/integrated/report.json
[closure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/closure.md
[verdicts]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/verdicts.jsonl
[final-arithmetic]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/arithmetic
[suite]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/debug-suite/suite.stderr
[behavior]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/behavior-01
[clean]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/clean-debug
[watch]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/watch-check
[modules]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/qualification-final/modules
[final-build]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/candidate-final
[procedure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/protocol/watch-check.sh
[width]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/width-control-01
[object-only]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/object-only-02
[patches]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/patches
[multiply]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/patches/arithmetic.patch
[elf2]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/patches/elf2.patch
[arithmetic-build]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/arithmetic-02
[arithmetic]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/arithmetic-check-01
[arithmetic-watch]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/arithmetic-watch-01
[independent]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-review/carry-01
[baseline]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/baseline-01
[intermediate]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-04-fixes/dwarf-qualification-02/clean-debug
