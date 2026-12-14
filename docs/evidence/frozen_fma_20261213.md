# Why the frozen binary64 FMA returned NaNs

The frozen compiler-rt algorithm overflows while aligning the addend. This
accounts for all **2,052 disagreements in 8,193 finite triples**. The other
6,141 results agree bit for bit. A guarded copy passes every row. The
[accepted fixture and helper](std_debug_hello_inbox56_fma_acceptance.summary.md),
their hashes and the frozen LLVM comparison remain unchanged.

## Source and failure path

The fixture entered z_llvm at `f6a85090`, whose Zig pin was
`bdee02bc0c7f227c0f11bc9a449df673fe803540`. In `lib/compiler_rt/fma.zig`,
`fma` lines 70–72 scale the significand of z whenever
`spread = ex + ey - ez` is at most 106. The same logic appears in
`fma_f64` lines 76–78 at `1c08b09d`, `bd0e36fa` and in the installed
Zig 0.17.0.
The [frozen IR](../../test/zig/integrated/compiler_rt_fma.ll) computes
spread in `%91` and calls `ldexp` in `%114`. Zig's `scalbn` aliases
`ldexp`.

For 2⁻⁶⁰⁰ × 2⁻⁶⁰⁰ + 1, the three `frexp` exponents are −599, −599
and 1. The scale is +1199. The [helper](../../test/zig/integrated/compiler_rt_fma_helpers.ll)
correctly overflows 0.5 × 2¹¹⁹⁹ to infinity. The compensated sum in
`dd_add` then subtracts infinity from itself (`%119` and `%120`).
`add_adjusted` sets the low bit of the quiet NaN, giving the observed
`fff8000000000001`. The exact answer rounds to `3ff0000000000000`.

## Correction and scope

After the existing nonfinite and signed-zero returns, insert this guard
immediately after calculating spread in the binary64 routine.

```zig
if (spread < -1024) return z;
```

The absolute significands from `frexp` lie in [0.5, 1). A scale of 1024
can still produce a finite result up to the largest binary64 value.
Every larger scale overflows. On that branch the exact product magnitude
is below 2^(ez − 1025). Even on the narrower side of a power of two,
half the distance to a neighbor is at least 2^(ez − 55). Subnormal spacing
also satisfies the bound. Thus either product sign rounds back to z under
round-to-nearest, ties-to-even. This argument covers result bits only.
Other rounding modes, floating-point exception flags and other precisions
are outside this check.

The [controller](../../tools/internal_floating.zig) verifies both original
SHA-256 values, adds the branch in a temporary IR copy, then verifies,
emits and executes that copy with the original helpers. The generated IR
SHA-256 is `8dcf7b2dc3dc71e900a8ec541ae76a599596e5dc1b7c1d3747f10619f235f58f`.
No installed runtime or Zig checkout was modified.

## Checks and replay

Use the [managed validation environment](../development_storage.md#run-through-the-managed-launcher)
on x86-64 Linux with Zig 0.17.0 and GCC. The first case also runs by
default. The second intentionally exits nonzero and reports 2,052 failures.

```sh
"$ZIG" build test-floating-internal -- --case corrected_fma
"$ZIG" build test-floating-internal -- --case frozen_fma
```

For the independent oracle check on a glibc host, run
`"$ZIG" test tools/internal_floating_review.zig -lc` in a managed stage.

The shared input is the reduced example followed by all 8,192 historical
seeded triples. The corrected stream and integer oracle both hash to
`8653e0e16a8ba8a2dd1c442e1fccb710655b4f15346d53a2dc1433a7e7b09819`.
All original mismatches have spread between −2989 and −1025. Each gives a
quiet NaN where the integer oracle and an independent `libm.so.6` call
both give z.

- Isolated binary64 source bodies from both Zig revisions reproduced the
  original 8,193 output words exactly. Adding the one guard to each source
  produced the corrected stream.
- All four pairings of local and Clang 22.1.8 body and helper objects agreed
  for each version. The corrected pairings also passed 39 extra rows covering
  all signs at spreads −1025, −1024 and −1023, extreme addends, nearby
  rounding, cancellation, signed zero, infinities and a quiet NaN.
  Exactly ten of these rows changed, all on the overflow branch.
- All eight pairings passed the unchanged 25 FMA and four direct helper
  checks. This separate diagnostic used a tiny Zig entry stub to call the
  harness's C-convention `_start`. Direct kernel entry had misaligned the
  stack at a Clang aligned store. The ordinary GCC driver needs no stub.

The local evidence root is
`local-state/validations/independent-optimizer-followup-20261213/batch-01`.
In `fma-01`, iterations 3–5 classify results and execute both source versions,
6 runs the unit tests, 7–9 record the linking diagnosis and full matrix,
and 10–12 replay both cases and verify the fixture identities. The
independent library checks in `oracle-01` and `oracle-02` cover the frozen
outputs, all 39 guard cases, the intrinsic vectors and 21,952 signed finite
edge triples per precision.
