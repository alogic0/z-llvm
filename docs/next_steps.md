# Next steps

**Local provider for the published G2 SDK.** Use the versioned `b2fc2e87`
candidate to exercise the latest optimizer and emitter through G2's driver.
The optimizer change saved **19.36 minutes (39.76%)** per invocation on Zig's
complete application IR. The preceding `a710e01d` study measured whole-object
emission and cold builds. A full cold build with both changes remains unmeasured.
[Local installation](install_toolchain.md#local-provider-candidate-for-g2) · [Optimizer measurements](evidence/optimizer_verification_20261127.md)

**Whole-object and cold-build transfer.** On the complete saved Zig module,
the final provider at `a710e01d` saved 104–107 minutes against `2b63fc33`
and emitted byte-identical objects in both run orders. One matched cold
ReleaseFast pair per project saved 99.95 minutes for Zig and 14.25 minutes
for `z_llvm`. [Complete-object and cold-build measurements](evidence/whole_object_transfer_20261126.md)

**Select.body selection costs.** A fresh matched comparison on the complete
saved function reduced x86_64 selection from 42.885 to 6.844 seconds and
from 42.925 to 6.806 seconds in reverse order. Selection time fell 84.09%
and peak process RSS fell about 748 MiB. All four runs matched the same
machine code, ELF, selection owner and eight ordered retry outcomes.
[Per-change timings, validation and remaining costs](evidence/select_body_selection_costs_20261125.md)

**Select.body register conflicts.** The x86_64 selector now uses its existing
scalar and pair counts to skip searches of provably empty registers. On the
saved function, block lowering fell 5.54% and whole selection fell 3.30%
across the two run orders. All emitted bytes and ordered retry outcomes
matched. [GEP profile and paired measurements](evidence/select_body_gep_20261125.md)

**Select.body integer legalization.** The x86_64 integer legalizer now
indexes word truncations on the first eligible zero extension in each pass.
On the saved function, 2,941 searches had visited 156.9 million instruction
slots without finding a match. The index reduced whole-selection time by
17.1% across two alternating pairs, with identical retry outcomes, machine
instructions and ELF bytes. [Measurements](evidence/select_body_integer_forms_20261124.md)

**Select.body boundary liveness checks completed November 24, 2026.** When
there are no address dependencies, the x86_64 selector checks a value's
storage location before querying its liveness. Against `28297141`, two
alternating pairs on the saved function reduced block-lowering time by 14.1%
and whole-selection time by 9.9%. Retry outcomes, spill order and emitted
bytes matched. [Location-first benchmark](evidence/select_body_block_lowering_20261124.md#checking-storage-before-liveness)

**Select.body register search completed November 24, 2026.** The x86_64
selector skips the boundary scan when active counts prove all physical
registers are empty and there are no address dependencies. On the saved
function, two alternating pairs reduced block-lowering time by 23.0% and
whole-selection time by 14.2%. Retry outcomes, machine instructions, owners
and ELF bytes matched. [Guard benchmark](evidence/select_body_block_lowering_20261124.md#register-guard-benchmark)

**Completed November 24, 2026.** Incremental Select.body liveness is adopted.
Two alternating pairs on the saved function reduced complete liveness time by
98.03% and selection time by 44.69%. Live sets, pressure, retry outcomes and
output bytes were unchanged. Independent review accepted all required
validation and storage closure; see the
[liveness plan](plans/2026-11-23-select-body-liveness.md).

**Dynamic x86_64 memory fills.** The 17–128-byte qword path reduced measured
time by 83.24% on the 127-byte driver and 70.48% on the original mixed-length
driver. The 16-byte control passed. [Measurements and code size](evidence/loop_and_bounded_memset_20261118.md#november-24-follow-up-for-medium-fills)

The [original investigation plan](plans/2026-11-20-x86_64-memset-fallback.md)
describes the earlier comparison with LLVM O3.

**Pointer-constants experiment completed November 21, 2026.** Skipping the
lookup on functions with no stack allocations cut median direct-object time
for `pointer_constants.ll` from 195.196 s to 15.937 s. The patched G3 helper
met the 120-second deadline in all 12 focused runs. Objects, selection owners
and native results matched, and selector Tier 2 passed. All four cold
ReleaseFast builds passed. In one comparison per project on a shared host,
the patched helper took 4.89% longer to build `z_llvm` and 4.72% longer to
build Zig. [Experiment plan](plans/2026-11-20-x86_64-pointer-constants-compile-time.md)

Completed work includes the [LLVM-free toolchain](plans/2026-11-19-x86_64-releasefast-llvm-dependency-removal.md),
[loop register allocation](plans/2026-11-18-loop-register-residency.md) and
[bounded memory fill](plans/2026-11-18-loop-and-bounded-memset.md).
[Earlier handoffs](roadmap/historical/handoffs-through-2026-11-19.md)
