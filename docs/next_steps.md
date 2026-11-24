# Next steps

**Completed November 24, 2026.** Incremental Select.body liveness is adopted.
Two alternating pairs on the saved function reduced complete liveness time by
98.03% and selection time by 44.69%. Live sets, pressure, retry outcomes and
output bytes were unchanged. Independent review accepted all required
validation and storage closure; see the
[liveness plan](plans/2026-11-23-select-body-liveness.md).

**Dynamic x86_64 memory fills.** The 17–128-byte qword path reduced measured
time by 83.24% on the 127-byte driver and 70.48% on the original mixed-length
driver. The 16-byte control passed. [Measurements and code size](evidence/loop_and_bounded_memset_20261118.md#november-24-follow-up-for-medium-fills)

**Proposed November 20, 2026.** Test whether an unchanged G3 helper
reproduces the `pointer_constants.ll` slowdown and whether skipping a
lookup on functions with zero stack allocations brings each affected
command under its 120-second deadline.

- **Baseline.** Use the same verified G2 SDK to build unchanged and patched
  G3 helpers. Published G2 is a separate control. Its direct and ReleaseFast
  object and selection-owner manifest commands each took over 200 seconds.
  [Profile and command timings](plans/2026-11-20-x86_64-pointer-constants-compile-time.md#what-the-profile-shows)
- **Experiment.** The Implementer will skip the byte-GEP lookup only when
  the entire function has zero `alloca` instructions, including ones marked
  removed. Compare the whole fixture and its 16 body/probe pairs. Require
  matching object and manifest bytes and 10,240 matching native observations
  per route, plus selector Tier 2. [Experiment and controls](plans/2026-11-20-x86_64-pointer-constants-compile-time.md#experiment-and-decision)
- **Decision.** If unchanged G3 consistently passes all four deadlines,
  report the paired timings and stop. If its times straddle the deadline,
  repeat the focused runs. The Reviewer advances to cold builds of `z_llvm`
  and then Zig only when the same baseline command reproducibly overruns,
  the correctness checks pass, and all four candidate commands finish under
  120 seconds in each of three consecutive rounds. [Cold-build decision](plans/2026-11-20-x86_64-pointer-constants-compile-time.md#when-to-run-cold-builds)

Completed work includes the [LLVM-free toolchain](plans/2026-11-19-x86_64-releasefast-llvm-dependency-removal.md),
[loop register allocation](plans/2026-11-18-loop-register-residency.md) and
[bounded memory fill](plans/2026-11-18-loop-and-bounded-memset.md).
[Earlier handoffs](roadmap/historical/handoffs-through-2026-11-19.md)
