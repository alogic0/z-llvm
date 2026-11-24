# Development Environment

To compile pure Zig in ReleaseFast for baseline `x86_64-linux-gnu`, use
the packaged Zig 0.17.0 driver and its `z_llvm` provider. Both executables
are static. The SDK includes `lib/zig`. The qualified route works without
LLVM, Clang or LLD. [Install or rebuild on another machine](install_toolchain.md)
· [LLVM requirements by task](../README.md#do-i-need-llvm)

The development and LLVM comparison environment uses the following tools.

```text
OS: Ubuntu 24.04.4 LTS (noble)
Local z_llvm build/test Zig: exactly 0.17.0 (tracked .zigversion)
LLVM tools: 22.1.3
LLVM source checkout: llvm-project-22/
Zig source checkout for inventory work: ../ziglang (pin: docs/evidence/ziglang_pin.txt)
Authoritative Zig fixture emitter: ../ziglang/build/stage4/bin/zig
Project checkout: z_llvm/
```

## Inspection and validation tools

Use `zigrep --no-config` for text searches and file discovery, `jqz` for
JSON/NDJSON queries, and `zig-file-audit` for file identities and guarded
hashing. Check the installed commands before using their results:

```bash
set -euo pipefail
command -v zigrep jqz zig-file-audit
zigrep --version
jqz --version
zig-file-audit --version
```

Receipt checks require jqz 0.38.0 or later. The development workstation installs
these three CLIs in `~/bin`. On another host, install them on `PATH`; receipt
and profiling commands also accept `ZIG_FILE_AUDIT` set to the audit executable's
absolute path. See the [tool workflow](jqz-and-zigrep-workflow.md) for search
exit codes, query diagnostics and provider ownership.

Write project-specific validation, profiling and one-off review checks in Zig.
Shell may orchestrate the installed tools; historical Python helpers are not
active dependencies. For development cycles, run the build, capture and
comparison commands below through `tools/run-validation`, using `--command`
for custom invocations. Declare retained inputs and route reports and temporary
products according to the [storage contract](development_storage.md).

## Hardware profiling

User-space hardware counters and frame-pointer call stacks were verified on
R780M on 2026-11-09 after setting `kernel.perf_event_paranoid=2`. Use
`cycles:u` with `--call-graph fp --user-callchains`. The recorded DWARF attempt
failed during stack decoding; it did not indicate a hardware-access failure.
Recheck access after reboot because persistence has not been confirmed.

Follow [compiler profiling](compiler_profiling.md) for preflight, host setup,
current-source builds, recording and interpretation. Older evidence reporting
`perf_event_paranoid=4` describes the policy at the time of those measurements.

## Zig Compiler Selection Policy

Use different Zig executables for different jobs:

| Task | Compiler | Reason |
| --- | --- | --- |
| Compile a pure Zig program with the packaged provider | Extracted `bin/zig` with `--zllvm-object-provider` pointing to the same SDK's `bin/z_llvm` | Selects the installed compiler and backend qualified together. Use the full flags in the package guide above. |
| Build and test `z_llvm` itself | Zig 0.17.0, explicitly selected | Build tools inherit the selected executable directory; PATH may contain another version. |
| Emit authoritative Zig LLVM IR fixtures | `../ziglang/build/stage4/bin/zig` | Fixtures must come from the same `../ziglang` source checkout used by inventory and roadmap source anchors. |
| Inspect upstream Zig behavior at the fixture revision | `../ziglang/build/stage4/bin/zig` plus `../ziglang` sources | Verify the stage4 executable matches the source revision being inspected. |
| Bootstrap/debug the Zig compiler build | `../ziglang/build/stage3/bin/zig` only when explicitly needed | Stage3 can lag behind the source checkout and must not be used for authoritative fixture generation. |

Before regenerating Zig-emitted IR fixtures, verify the source/compiler pair:

```bash
# Inside a managed command, with ZIG set to the pinned compiler:
"$ZIG" build check-zig-stage4-emitter
```

The stage4 version string must include the same commit prefix as
`../ziglang` HEAD. If it does not, rebuild `../ziglang` before regenerating
fixtures.

Do not use the `zig` on `PATH` to regenerate authoritative Zig-emitted IR
fixtures unless `zig version` is intentionally pinned to the same source
revision as `../ziglang` and the manifest records that fact.

Use the checked capture helper for new source-backed rows:

```bash
# Inside a managed command, after declaring these captures in retention.md:
"$ZIG" build capture-zig-ir -- test/zig/inputs/tiny_scalar.zig ReleaseFast \
  x86_64-linux-gnu "$ZLLVM_RUN_ROOT/tiny_scalar.ReleaseFast.ll"
"$ZIG" build capture-zig-ir -- test/zig/inputs/tiny_scalar.zig Debug \
  x86_64-linux-gnu "$ZLLVM_RUN_ROOT/tiny_scalar.Debug.ll"
```

The helper's legacy defaults are `test/zig/captured/` for `ReleaseFast` and
`ReleaseSmall`, and `tmp/zig_ir/raw/` for `Debug` and `ReleaseSafe`. New cycles
pass the explicit target and output path shown above. Publish a reduced checked
fixture separately when it is adopted into the corpus.

LLVM command names in this environment are versioned:

```text
opt-22
llvm-config-22
```

Use `opt-22` for LLVM comparison fixtures inside a managed command:

```bash
opt-22 -passes=instcombine test/opt/inputs/instcombine.ll -S -o "$ZLLVM_TEMP_ROOT/llvm_instcombine.ll"
opt-22 -passes=dce test/opt/inputs/dce.ll -S -o "$ZLLVM_TEMP_ROOT/llvm_dce.ll"
opt-22 -passes=dce test/opt/inputs/memory_dce.ll -S -o "$ZLLVM_TEMP_ROOT/llvm_memory_dce.ll"
opt-22 -passes=simplifycfg test/opt/inputs/simplifycfg.ll -S -o "$ZLLVM_TEMP_ROOT/llvm_simplifycfg.ll"
opt-22 -passes=mem2reg test/opt/inputs/mem2reg.ll -S -o "$ZLLVM_TEMP_ROOT/llvm_mem2reg.ll"
```

Complete comparisons before the workspace closes, or declare a retained
pipeline for later consumers. Save comparison results under `ZLLVM_RUN_ROOT`.

To install the LLVM 22 comparison tools on a fresh Ubuntu development machine:

```bash
sudo apt update
sudo apt install -y wget gnupg lsb-release software-properties-common

wget https://apt.llvm.org/llvm.sh
chmod +x llvm.sh
sudo ./llvm.sh 22

sudo apt install -y llvm-22 llvm-22-dev llvm-22-tools clang-22 lld-22
```

Optional unversioned command setup:

```bash
sudo update-alternatives --install /usr/bin/opt opt /usr/bin/opt-22 100
sudo update-alternatives --install /usr/bin/llvm-config llvm-config /usr/bin/llvm-config-22 100
```

Notes:

```text
LLVM `opt` output may include ModuleID, source_filename, inferred alignment, attributes, or formatting that `z_llvm` does not print yet.
Compare semantic behavior and normalized IR, not raw byte-for-byte output, unless the fixture explicitly says raw output is expected.
```
