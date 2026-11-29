# Direct C compilation on x86-64 Linux

Local SDK preview 2 compiles C objects, links GNU programs against the host libc and builds self-contained static musl executables. It pairs Zig fork `cc228c89a9` with `z_llvm` `1cb1a08d`. The driver finds its bundled tools relative to its own executable. Aro preprocesses and type-checks C, the Zig LLVM Builder writes IR, and `z_llvm` emits the object. Jobs requiring file-scope assembly or separate function and data sections use the bundled GNU assembler. [Installation and source-build instructions](../install_toolchain.md#local-c-development-sdk)

## Object and executable checks

- **Plain C and debugging.** The SDK compiled musl's unchanged `__month_to_secs.c` with plain `zig cc -c` and explicit `-O0`. An independent caller checked January, leap-year March and December. The reference and candidate objects had the expected four UBSan handler references and decoded C source lines 7–9. An out-of-bounds call produced the expected diagnostic.
- **Public definitions and failure behavior.** ELF checks covered an uncalled external function, unreferenced external data, a hidden definition, and an unresolved import. A valid but unsupported second function caused the whole compilation to fail. A failed rebuild preserved the previous output. Editing a transitive header, changing a macro or replacing the provider at the same path invalidated the cache. A warm hit skipped both helpers.
- **SysV interoperability.** The final tools and Clang linked and ran each other's caller and callee objects. Cases included integer and SSE registers, exhausted register banks, memory-passed structs, hidden structure-return pointers, variadic calls and recoverable double-to-integer conversion. The suite exercised default compilation and its explicit `-O0`, `-O3` and `-Os` configurations. A separate test exercised weak symbol overrides.
- **GNU executables.** A fresh SDK extraction built and ran one- and two-file programs in a root supplying only the declared GNU development inputs and observation tools. The compile trace identified the packaged driver, frontend and provider. On this host Zig reads the ELF interpreter of `/usr/bin/env` to detect the native ABI. An explicit `-target x86_64-linux-gnu --sysroot=/` also worked in a minimal GNU root without that probe file.

Plain C and `-O0` verify the IR before emission. The optimized routes verify the IR before and after the provider's `release-o3` or `release-oz` sequence. Unsupported levels such as `-O2` produce a diagnostic. The supported scope is x86-64 Linux C in the tested modes. The final provider also passed 2,598 unit tests in each of Debug and ReleaseFast.

## Distribution regression tests

The first distribution run stopped when a test expected the compiler to reject a valid weak function alias. Independent links confirmed that a caller used the weak function by default and selected a separately compiled strong definition when present. An alias targeting an undefined declaration still failed before object publication.

With the test corrected at `461d9171`, the full suite passed all 17 gates using the same packaged provider. In each of ReleaseFast, ReleaseSafe and ReleaseSmall, it compiled and linked 100 fresh Zig functions and ran 12 selected programs. An independent reader also checked expected stdout and empty stderr for all 2,133 executions covering 237 registered cases, three modes and three compilation routes. The original failure, focused alias checks and successful full run are recorded separately in `final-sdk-serial-01`, `module-controls-01` and `final-sdk-serial-02` under the evidence directory named below.

## Static musl qualification

A single `zig cc -target x86_64-linux-musl -static hello.c -o hello` command with fresh caches built the startup object and all **1,030 C and 23 assembly members** of `libc.a`. The executable checked its argument and printed `static musl` in a root containing only that executable. Its ELF has no dynamic interpreter or shared-library dependencies. The final libc archive had SHA-256 `6ac1e804534dd000784082a69502015ea3999a900e50cd59628a284cd6d2ff86`.

Every archive member matched the LLVM-enabled reference at Zig `bd0e36fa` on its defined public names, ELF binding and type, visibility, data extents and alias identity. The check distinguished the two different objects named `clone.o` and confirmed the exported definition of `aio_cancel`. That definition had been lost in the earlier C-to-Zig translation experiment.

Five independently linked programs exercised the final startup object and libraries. They passed thread creation and join with distinct TLS values, narrow and wide variadic formatted output, 13 long-double parsing cases, and `aio_cancel` with both a valid pipe and an invalid descriptor. The Zig caller checked the six unchanged calendar, string, network and DNS functions. The build trace accounted for 1,032 Aro jobs, 1,032 provider jobs, 1,054 bundled assembler jobs, all six final link inputs and all 236 headers. Every header came from the SDK.

The static bring-up also exposed a native Zig partial-link defect. Combining a startup object expanded its DWARF bytes while leaving their ELF compression flags set. The corrected linker clears those flags and preserves source lines through partial and final linking. A separate regression resolves the original C source line in the linked program.

## GNU compile times on the packaged SDK

Each compiler ran on one core, in both orders, with the same inputs, headers and GNU target. Cold runs used fresh compiler caches and a shared operating-system file cache. Times include the process through exit. The comparison below uses `-O0 -g0 -fno-sanitize=undefined`.

| Workload | SDK wall time, first / second order | Clang 22 wall time, first / second order |
| --- | ---: | ---: |
| Tiny C object, cold | 33.9 / 32.4 ms | 22.8 / 21.9 ms |
| System-header object, cold | 61.2 / 61.7 ms | 28.4 / 31.9 ms |
| Compute object, cold | 33.2 / 33.6 ms | 22.9 / 22.2 ms |
| Three-file executable, cold | 326 / 294 ms | 97.0 / 96.7 ms |
| Three-file executable, warm | 59.6 / 62.7 ms | 97.4 / 96.0 ms |
| Three-file executable, edited | 113 / 137 ms | 98.5 / 96.8 ms |

The same cold three-file executable took 8.03 / 7.47 seconds on the earlier SDK05. Its trace placed 7.33 seconds before the compiler runtime archive was written. Preview 2 packages runtime archives for two common GNU configurations. The driver checks the compiler, configuration, archive and source identities before using one. Changed sources, a different configuration and damaged archive bytes all exercised the source-build fallback. Peak RSS on the preview's cold three-file executable was 19,388 KiB for the SDK and 92,692–92,732 KiB for Clang.

Plain `zig cc hello.c -o hello` enables debugging and undefined-behavior checks. This default build took **7.75 / 8.07 seconds cold** and **70 / 67 ms warm** with two independent caches. A verbose replay confirmed that the driver selected the installed compiler runtime and built the UBSan runtime from source.

Native records are under `local-state/validations/sdk-c-support/batch-01/`. The key stages are `driver-final-package-01` for the archive and isolation checks, `driver-abi-installed-05` for Clang interoperation, `driver-musl-static-04` for the ordinary static command, `static-route-final-02` for process and header provenance, `musl-shipping-symbols-01` and `musl-shipping-runtime-01` for final archive and caller checks, and `gnu-performance-04` and `gnu-performance-05` for the two timing datasets. [Implementation plan](../plans/2026-11-28-sdk-c-support.md)
