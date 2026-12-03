# Installed G2.1 native Debug edit–run latency

On December 3, 2026, the installed G2.1 SDK ran 30 successive body edits to upstream Zig's `cat` under `zig build run -fincremental --watch`. Every edit produced the new marker, the input file's contents and a zero exit status. The median save-to-output time was **246 ms** and the p95 was **261 ms**, below the plan's one-second target on this host. The watcher ran the program a second time for each save, producing 30 additional executions with identical output and zero exit status. [First-cycle plan](../plans/2026-12-03-zig-toolchain-improvements.md#running-the-first-cycle) · [Per-save records][incremental] · [Repeated executions][extra]

## Installed configurations

| Native Debug route, warm caches | Default linker | Correct edits within 60 s | Median | p95 | Maximum | Extra program runs |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Incremental watch | `Elf2` | 30/30 | 0.246 s | **0.261 s** | 0.304 s | 30 |
| Plain watch | `Elf` | 30/30 | 10.167 s | 10.595 s | 10.681 s | 0 |
| Fresh process per edit | `Elf` | 30/30 | 10.127 s | 10.380 s | 10.512 s | 0 |

All three series qualified under the correctness and deadline rule. Only incremental watch met a p95 below one second. There were zero wrong outputs, timeouts or harness clean-build retries across the 90 timed saves. The incremental median and p95 include the first correct execution for all 30 saves. The additional 30 correct executions had the same markers and were counted separately. [All 90 timed edits](native_debug_cat_20261203.samples.jsonl) · [Incremental rows][incremental] · [Plain rows][plain] · [Fresh rows][fresh]

An unedited `zig build run -j1` in a fresh process took **137.40 s** with empty compiler caches and **0.02 s** in a second fresh process with warm caches. Both ran the original program and reproduced the fixed input exactly. GNU time reported peak RSS of **243,124 KiB** and **13,204 KiB**, respectively, with wall time rounded to hundredths of a second. This control used the initial build graph with a direct run step. Each edited series used the common exit-status wrapper described below and its own warm-up, recorded separately from the edits. [Cold and no-change commands and output][cold]

## What ran

The cycle used project revision `a8a32691`, the published G2.1 x86-64 GNU/Linux archive and its installed Zig 0.17.0 driver at `bd0e36fa`. The archive SHA-256 was `b47594d8a121979620b484d1982331125e414543f20175d5e5e2981aa81409d6`. Each measured stage checked the extracted driver and bundled provider against their published identities. Debug code generation used the driver's native x86-64 backend. The provider at `b2fc2e87` was present in the SDK. [SDK identities][sdk] · [Build graph][graph]

The test compiled `test/standalone/simple/cat/main.zig` from the driver revision, Git blob `bc894d3881fd59658dc17ca65afc3dd934226560`. Each save inserted or replaced a single output statement in the body of `main`, immediately after initializing the stdout writer. Sample 1 had to print exactly `sample-01\nnative cat baseline\n`, using LF at both escapes. The markers progressed to `sample-30`. The traced pilot used separate markers. [Pinned source](https://github.com/alogic0/zig/blob/bd0e36fa/test/standalone/simple/cat/main.zig) · [Exact edit template][edit]

All three variants targeted `x86_64-linux-gnu` with a baseline CPU, Debug, `-fno-llvm` and `-fno-lld`. Each had private initially empty local and global compiler caches, warmed by building and running the unedited program. The host was R780M, a Ryzen 7 7840HS on Linux 7.0.0-44. The build used `-j1`, processor affinity to logical CPU 6, normal OS file caching and sequential timing runs. [Host][host] · [Incremental commands][icmd] · [Plain watch commands][pcmd] · [Fresh-process commands][fcmd]

## How the watch paths were verified

The two-edit incremental pilot traced a single application compiler, PID **3558378**, receiving an update request over the Zig build protocol after each save. The plain-watch trace showed application compiler PIDs **3560543**, **3560776** and **3560955** for startup and the two edits. Both pilots produced the expected bytes after each change. The launcher PID alone would identify only the outer watch session. [Incremental exec and IPC trace][itrace] · [Plain exec and IPC trace][ptrace] · [Zig update message](https://github.com/alogic0/zig/blob/bd0e36fa/lib/std/zig/Client.zig#L27-L33)

The compiler argv showed the native target and backend and carried `-fincremental` only on the incremental path. We inferred the resolved linker from those flags and the pinned driver defaults. On x86-64 ELF the driver selects `Elf2` for incremental watch and `Elf` for plain watch and fresh builds. The pilots left one cached executable path on incremental watch and three on plain watch. These observations establish the selected compiler processes and linkers. Attributing a latency difference to child reuse or to the linker individually would require a matched-linker control. Measuring the amount of code regenerated would require compiler instrumentation. [Driver defaults](https://github.com/alogic0/zig/blob/bd0e36fa/src/Compilation/Config.zig#L459-L475) · [Target rule](https://github.com/alogic0/zig/blob/bd0e36fa/src/target.zig#L288-L297) · [ELF implementation selection](https://github.com/alogic0/zig/blob/bd0e36fa/src/link.zig#L1381-L1385) · [Pilot ELF identities][identities]

## How a save was counted

The monotonic clock started just before an atomic rename published the closed edited source. It stopped when the harness observed the complete expected stdout and the wrapper's zero-exit frame. The harness polled output every 2 ms. Watcher debounce, execution, framing and polling are inside the interval. A separate 400 ms quiet period between watch edits allowed additional complete executions to be recorded outside the latency of the first result. Fresh-process runs waited for the build to exit successfully. [Timing harness][harness] · [Declared protocol][protocol]

Each of the 30 edits had a 60 s deadline. The initial unedited build had a 300 s deadline and its duration was excluded from the edit statistics. The median averages sorted observations 15 and 16, and the nearest-rank p95 uses observation 29. All successful edits count, including any that might have taken a slower compiler path. The harness never retries a save with a clean build. Maker logs a restart when a retained compiler's connection breaks. The captured stderr contained zero such messages across all three series. The number of silent compiler-internal clean fallbacks is unknown. [Qualification results][checks] · [Maker restart path](https://github.com/alogic0/zig/blob/bd0e36fa/lib/compiler/Maker/Step.zig#L496-L510)

The first cold preflight stopped on a receipt-query error before compilation. The first incremental pilot rejected two consecutive correct program executions after the first save because the observer had expected one stream of output. The qualifying build graph frames each individual execution and stages the edit outside the watched directory. The corrected pilots verified both edits before any timed series began. The original attempts and their diagnostics are preserved. [Cold preflight diagnosis][coldfail] · [Pilot diagnosis][pilotfail]

The next Debug experiment should replay a used leaf edit and a shared-declaration edit in the larger `z_llvm` CLI, and run the changed CLI on fixed IR to verify the result. The `cat` measurement supports using native incremental watch for that experiment. Separate checks are still needed for safety traps, breakpoints and source backtraces. [Planned Debug qualification](../plans/2026-12-03-zig-toolchain-improvements.md#2-qualify-a-fast-debug-route)

All 11 cycle-owned workspaces were collected, reclaiming 6,804,836,352 allocated file bytes. The timed runs entered their managed launchers before taking the shared CPU lock. Their leases overlapped and deferred collection of completed work. A replay should queue each route before starting its managed launcher. The original scripts, commands, stdout, traces, identities and both cleanup receipts remain available for review. [Storage closure][closure]

[incremental]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-incremental-01/rows.jsonl
[extra]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-incremental-01/extra-runs.jsonl
[plain]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-plain-01/rows.jsonl
[fresh]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-fresh-01/rows.jsonl
[cold]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/cold-02
[sdk]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-incremental-01/bin-identities.json
[graph]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/protocol/build.zig
[edit]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/protocol/edit.template.diff
[host]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-incremental-01/host.txt
[icmd]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-incremental-01/commands.jsonl
[pcmd]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-plain-01/commands.jsonl
[fcmd]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/timed-fresh-01/commands.jsonl
[itrace]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/pilot-incremental-02/pilot.strace
[ptrace]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/pilot-plain-02/pilot.strace
[identities]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/identities-01
[harness]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/protocol/watch.zig
[protocol]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/plan.md
[checks]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/qualification-01
[coldfail]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/cold-01/diagnosis.md
[pilotfail]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/pilot-incremental-01/diagnosis.md
[closure]: ../../local-state/validations/zig-toolchain-improvements-20261203/batch-01/closure.md
