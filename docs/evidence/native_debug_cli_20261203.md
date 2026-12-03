# Native incremental Debug builds of the z_llvm CLI

The installed G2.1 native Debug compiler rebuilt and ran the real `z_llvm` CLI after 30 leaf-function edits and 30 shared-declaration edits. Leaf edits reached the expected program output in **820 ms median and 841 ms p95**. Edits to a declaration used by two source files reached it in **1.165 s median and 1.970 s p95**. All 60 saves met the predeclared 120 s deadline. [Leaf rows][leaf] · [Shared rows][shared]

| Edit | Exact results by deadline | Minimum | Median | p95 | Maximum | Additional correct runs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Used leaf function | 30/30 | 0.813 s | 0.820 s | 0.841 s | 0.845 s | 30 |
| Shared declaration | 30/30 | 1.106 s | 1.165 s | 1.970 s | 2.704 s | 30 |

Each save triggered one additional CLI execution with the same correct output and zero exit. Latency uses the first result for each save. There were zero wrong outputs, timeouts or harness clean retries in either 30-edit series. Neither watch log contains a Maker compiler-restart diagnostic. The installed compiler does not expose a count of silent internal clean fallbacks. [Leaf repeats][leaf-extra] · [Shared repeats][shared-extra]

## What changed on each save

Both series built the complete `src/main.zig` executable from `b2c17ab9`, source tree `7eb0f8389c7d6b03a26808f05e6a316f06853395`. The harness executed the resulting CLI as `z_llvm --emit=ir --passes=verify input.ll` after every save. The fixed input has SHA-256 `831d9d6891ec25ba69a8d2e78ae73e236dee2af2337c705943f1b96684a7898a` and contains a live add with a named block and named SSA operands. The unmodified CLI round-trips it byte for byte. [Source and experiment plan][plan] · [Input IR][input]

```llvm
define i32 @probe(i32 %x) {
entry:
  %value = add i32 %x, 7
  ret i32 %value
}
```

**Leaf function.** The IR printer calls `BinaryOp.name` in `src/ir/core.zig` for the opcode. Its original body returns `@tagName(op)`. At save N the scratch copy adds a branch returning an `add` string literal followed by exactly N ASCII spaces inside the quotes. N runs from 1 through 30. Every result is valid IR. Comparing the complete bytes, including the spaces after `add`, detects a stale function. [Leaf source diffs][leaf-patches]

**Shared declaration.** The scratch fixture adds `pub const cli_edit_tag = "s00";` to `src/ir/core.zig`. Two real importing files in the same root Zig build module consume its value at compile time. Before warming the cache, the fixture adds the following statements to their existing functions. Each measured save changes only the constant, from `s01` through `s30`. [Printer diff][printer] · [Name lookup diff][names] · [Declaration diffs][shared-patches]

| Existing function | Statement added before warming | Observable at save 7 |
| --- | --- | --- |
| `printer.printWithOptions` | `try writer.writeAll("; printer " ++ core.cli_edit_tag ++ "\n");` | First line becomes `; printer s07` |
| `local_names.Names.name` | `if (std.mem.eql(u8, original, "entry")) return "entry_" ++ ir.cli_edit_tag;` | Block label becomes `entry_s07:` |

A stale printer can produce an old comment with a new label. A stale name lookup can produce the reverse. The independent expectation constructs both lines from the save index and checks the entire module and exit status. [Fixture and expected-byte generator][fixture]

## Measurement and controls

The published G2.1 SDK supplied the driver from Zig `bd0e36fa`. Each measured stage checked the archive, installed driver and packaged provider against the published SHA-256 values. The installed driver hash was `f8b24bfd4613325a9b25abd6d912c6174ae3d341a3d1722bdf835cd7f66f39f4`. The CLI itself was built with Zig's native x86-64 backend in Debug for baseline `x86_64-linux-gnu`. The command `zig build run -j1 -fincremental --watch` ran from the scratch project using the benchmark build.zig. Its run step executes the full production `src/main.zig` artifact through the observer and bypasses the install/copy step. The repository-root run step adds a dependency on `b.getInstallStep()`. The benchmark was pinned to logical CPU 6 on R780M, a Ryzen 7 7840HS with Linux 7.0.0-44. Each timed series started with private, empty local and global compiler caches and warmed up on its own initial source. [SDK identities][sdk] · [Host][host] · [Benchmark build graph][graph] · [Repository build graph](../../build.zig)

For each edit the monotonic clock started immediately before publishing the prewritten source by atomic rename. The clock stopped on the first observation of the complete CLI output and exit frame, polled every 2 ms. The wrapper captures each CLI invocation in a fresh temporary file, streams its bytes and appends the exit status. These operations and watcher debounce are included. A separate 400 ms quiet period lets the harness check additional executions and sample the retained application compiler's PID and argv between edits. A valid series requires all 30 exact results within 120 s apiece. The initial build has a separate 1,800 s deadline. The median averages sorted rows 15 and 16. The p95 is row 29. [Observer][observer] · [Timing harness][harness]

The first leaf startup exposed a measurement error. On seekable stdout, the CLI's positional writer left the inherited file offset at zero. The original wrapper overwrote the first 12 IR bytes with its exit marker. Replaying the retained binary reproduced that capture. Two runs with the corrected wrapper matched the complete expected bytes and exit frames. The failed attempt published zero timed saves. [Diagnosis][diagnosis] · [Untimed replay][replay]

The second attempt produced the correct initial output. Its first edit failed at compile time because the fixture generator used the historical Zig array-repeat syntax `**`. The corrected generator emits literal spaces inside the opcode string. G2.1 syntax-checked all 31 generated sources and both importing files before the next watch session. [Rejected edit and diagnostic][rejected] · [Corrected sources checked by G2.1][syntax]

The shared run recorded application compiler PID **3730563** at startup and after all 30 edits. Its argv contained `build-exe`, `-Mroot=src/main.zig`, `--name z_llvm`, `-fno-llvm`, `-fno-lld`, `-Odebug`, `-fincremental` and `--listen=-`. For this target the pinned driver resolves those flags to its native `Elf2` linker. The leaf run requested the same build configuration. Its sampler returned null for all 31 PIDs. In the shared run the original reader returned zero bytes for the same live process where a bounded positional read returned all 738 argv bytes. Direct evidence of child retention applies to the shared series. The amount of regenerated code remains unmeasured. [Shared PID and argv observations][children] · [Original leaf observer][leaf-observer] · [Pinned linker selection](https://github.com/alogic0/zig/blob/bd0e36fa/src/Compilation/Config.zig#L459-L475)

## Independent clean controls

All 30 shared revisions built and ran successfully in fresh compiler processes. For each revision, the control ran the installed SDK's `build-exe src/main.zig --name z_llvm -Odebug -target x86_64-linux-gnu -mcpu baseline -fno-llvm -fno-lld -fnew-linker -fno-incremental` with private, empty local and global caches and a private output path. Each clean CLI ran the same fixed IR. At every index its full stdout matched the corresponding watch output byte for byte, including the printer comment and the block label, with exit status zero. The two importing source edits and the selected declaration patch also matched between watch and clean. [Clean commands, executable identities and outputs][clean] · [Watch commands][shared-command] · [Independent comparison][checks]

The clean controls began after both timed series. The first ran on CPU 6. The others ran in groups of up to four on cores 1–4, each with a separate source tree, working directory, caches and executable. Their build times are excluded from the latency table. All 60 timed saves have individual records with the expected and observed bytes, start and stop clocks, elapsed time and exit outcome. [All timed samples](native_debug_cli_20261203.samples.jsonl) · [Clean control script][clean-script]

## Proposed CLI latency targets

Use **p95 at or below 1.0 s for the leaf edit and 2.0 s for the shared edit** on this host and SDK configuration. Keep the requirement that every save produces the exact output by the deadline. Every measured leaf edit was under one second. The shared p95 was only 30 ms below two seconds and its slowest save took 2.704 s. Repeat the shared series under comparable host load before using two seconds as a release gate. The earlier `cat` p95 of 261 ms was measured on a different workload. [Installed cat results](native_debug_cat_20261203.md)

The collector removed all seven cycle-owned temporary workspaces and reclaimed 9,212,538,880 allocated file bytes. The run retains the original attempts, commands, clocks, clean comparisons, artifact identities and removal receipts. [Storage closure][closure]

[plan]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/plan.md
[input]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/input.ll
[leaf-patches]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/patches
[printer]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/patches/setup-printer.diff
[names]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/patches/setup-local_names.diff
[shared-patches]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/patches
[fixture]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/fixture.zig
[sdk]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/bin-identities.json
[host]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/host.txt
[graph]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/build.zig
[observer]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/run-cli.sh
[harness]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/watch.zig
[diagnosis]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-01/diagnosis.md
[replay]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/observer-01
[rejected]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-02/diagnosis.md
[syntax]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/parsed-sources.txt
[leaf]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/rows.jsonl
[shared]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/rows.jsonl
[leaf-extra]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/leaf-03/extra-runs.jsonl
[shared-extra]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/extra-runs.jsonl
[children]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/children.jsonl
[leaf-observer]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol-v2/watch.zig
[clean]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/clean-01/results
[clean-script]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/protocol/clean-matrix.sh
[shared-command]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/shared-01/commands.jsonl
[checks]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/qualification-01

[closure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-02-cli/closure.md
