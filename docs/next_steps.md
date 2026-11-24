# Next steps

**Next x86_64 experiment.** Test an early return in `liveRegisterValueName`
when the selector's physical binding counts are active and all zero, and it
has no address dependencies. On the saved `Select.body`, 4,216 searches met
those conditions and examined 117,275,345 entries without finding a register
to spill. Compare block-lowering and selection times in alternating runs and
check retry outcomes and emitted bytes. [Block-lowering measurements](evidence/select_body_block_lowering_20261124.md)

**Completed November 24, 2026.** Incremental Select.body liveness is adopted.
Two alternating pairs on the saved function reduced complete liveness time by
98.03% and selection time by 44.69%. Live sets, pressure, retry outcomes and
output bytes were unchanged. Independent review accepted all required
validation and storage closure; see the
[liveness plan](plans/2026-11-23-select-body-liveness.md).

**Dynamic x86_64 memory fills.** The 17–128-byte qword path reduced measured
time by 83.24% on the 127-byte driver and 70.48% on the original mixed-length
driver. The 16-byte control passed. [Measurements and code size](evidence/loop_and_bounded_memset_20261118.md#november-24-follow-up-for-medium-fills)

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
