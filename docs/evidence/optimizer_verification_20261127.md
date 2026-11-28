# Optimizing the full Zig application module

Removing four redundant verification walks saved **19.36 minutes per optimizer invocation** on the complete Zig application module. Elapsed time fell **39.76%** across two matched comparisons in opposite orders. All four outputs were byte-identical.

The [benchmark summary](optimizer_verification_20261127.summary.json) records the four raw elapsed times, run order, input and output hashes, measured provider identities and validation counts. The timed candidate was a patched tree based on `e3d436c6`. Its compiler and test sources were integrated at `b2fc2e87`.

| Run order | Baseline | Candidate | Minutes saved | Reduction | Peak RSS, baseline / candidate |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline first | 2,919.816 s | 1,768.750 s | 19.184 | 39.42% | 3,069,844 / 3,070,256 KiB |
| Candidate first | 2,921.119 s | 1,749.540 s | 19.526 | 40.11% | 3,070,532 / 3,070,140 KiB |

The smaller saving was 1,151.066 seconds. The largest difference between two runs of the same compiler was 19.210 seconds. The pooled percentage uses the sum of both baseline times as its denominator. Peak RSS changed by less than half a MiB in either order. [Both-order decision](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-duplicate-ba-01/both-orders.json)

Each elapsed time runs from process launch through exit on CPU 6 and includes reading the input and writing the optimized IR. Both providers were built in ReleaseFast mode with the published G2 toolchain. The baseline used `e3d436c6`. The candidate applied the two-file change to the same source. Each ordinary invocation used `--passes=zig-release-fast-accepted --input-limit=305089487`. [Measurement protocol](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer/protocol.md) · [Baseline-first results](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-duplicate-ab-01/paired.json) · [Candidate-first results](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-duplicate-ba-01/paired.json)

The first build wrapper failed while reading provider process IDs after the baseline build had succeeded. Before timing, an independent check matched the transferred executable byte for byte to that build and verified all four provider exits against the kernel trace. [Baseline verification](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-base-02/checks.json)

The input was the 305,089,486-byte Builder IR from Zig `bd0e36fa`. A frontend-only capture reproduced the SHA-256 from the earlier cold builds. The reviewer compared the complete optimized output of each process with the saved 291,591,339-byte reference, SHA-256 `e8ce049048c137d8722ae3f07606c2136ca7fe8d590f2dd4ef0d1a01df9218a1`. The earlier cold builds measured separate end-to-end workloads. [Input identity](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-input-01/checks.json) · [Cold-build results](whole_object_transfer_20261126.md)

## Where the time went

The accepted pipeline contains five transformations and two explicit verifier passes. With automatic verification enabled, the original compiler checked the module ten times. The first explicit verifier immediately followed entry verification, and the last immediately followed the check after dead-code elimination. Both explicit verifiers also triggered an automatic check of the same module.

The change keeps entry verification and all five checks after transformations. It removes the two built-in verifier passes and their two automatic rechecks when preparing an ordinary pipeline. Explicit verifiers still run when automatic checking is disabled or the caller requests a pass trace, per-pass timing or a pass limit. [Source change and tests](../../local-state/validations/optimizer-verification-20261127/batch-01/duplicate-focus-01/candidate.patch)

On the original shipping compiler, the two explicit verifier callbacks took **546.924 s** and **37.564 s**. Together they accounted for **19.50%** of the 2,996.674 s diagnostic run. The callback timers stopped before the two automatic rechecks. On a separately built developer compiler, the entire optimizer took 47.709 s and the four redundant walks accounted for 9.296 s in its instrumented run. PHI validation within the six surviving walks took 1.445 s on that developer build. [Shipping callback times](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-time-01/stream.json) · [Developer measurements](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer/developer-verdict.md)

## Correctness

The baseline and candidate passed 27 matched CLI cases covering valid modules, malformed control flow, PHI errors, diagnostic ordering and observable pass options. The timing controls normalized only the printed nanosecond values. The same candidate compiler source passed 2,551 unit tests in both Debug and ReleaseFast, the compilation contract and readiness. Readiness included 60 matched ABI cases, 33 accepted Zig corpus rows and 6,528 behavioral observations with zero local failures. [CLI cases](../../local-state/validations/optimizer-verification-20261127/batch-01/reviewer-g3-duplicate-01/cases.tsv) · [Integration results](../../local-state/validations/optimizer-verification-20261127/batch-01/primary/integration.md)
