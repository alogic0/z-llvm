# Compare x86-64 code for a 127-byte memory fill

**Proposed investigation, November 20, 2026.** On the original mixed-length
driver, the local ReleaseFast executable took 61.21 ms and the LLVM O3
executable took 14.95 ms. The driver's 15- and 16-byte fills use two wide
stores on the local backend. Its 127-byte fill takes the byte loop. How much
of the difference at that length comes from the instructions that write the
bytes? [Original driver and timings](../evidence/loop_and_bounded_memset_20261118.md#original-driver)

1. **Establish the gap at 127 bytes.** Use the recorded single-length runs
   to compare the local candidate with LLVM O3 in the same measured blocks.
   Check the driver identity, call count and output digest. The published
   per-length table compares two local backends, so use the individual samples
   for the LLVM comparison. [Driver source](../../test/behavioral/performance_memset.zig) · [Single-length experiment](../evidence/loop_and_bounded_memset_20261118.md#fill-semantics-and-measured-cutoff)
2. **Trace one call through both linked executables.** Start at
   `family_memset` with a runtime length of 127. Follow the local selector
   through the encoder and inspect the instructions reached in each image.
   If LLVM emits a call, follow it to the linked implementation. Record the
   store width, loop branches, and work done before the first store. Use
   16 bytes to confirm where the local dispatch changes paths.
   [IR entry point](../../test/behavioral/memset_family.ll) · [Selector](../../src/codegen/x86_64/generic_cfg/value_use/actions/calls.zig) · [Encoder](../../src/mc/encoding.zig)
3. **Isolate the fill body.** If the 127-byte gap is reproducible, use the
   same driver object and wrapper for both measurements. Pass 127 at runtime
   and vary only the fill implementation reached by that wrapper. Keep call
   count, fill bytes, destination offsets and entry alignment fixed. Check
   the returned pointer, all 127 bytes and the guard bytes on either side
   before timing. Alternate both versions on the same CPU and report the
   paired median difference and its dispersion. [Native checks](../../test/behavioral/memset_harness.zig) · [Measurement protocol](2026-11-17-generated-program-performance.md)

If the difference persists with a common wrapper, identify the fill
instructions worth changing. If it shrinks to timing noise, inspect the
original wrappers, call sequence and code placement. The earlier experiment
found that fallback timings changed when the dispatch and loop placement
changed, even at lengths that still executed the byte loop. Keep conclusions
specific to 127 bytes until the original mixed-length driver confirms their impact.
[Fixed-address comparison](../evidence/loop_and_bounded_memset_20261118.md#contribution-of-the-two-stores-at-fixed-addresses)
