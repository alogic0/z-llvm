# Optimizer validation follow-up

Start at `2a515753` on Linux x86-64 with Zig 0.17.0. The
[previous cycle](2026-12-12-independent-optimizer-validation.md) preserved a
shared FMA discrepancy, a native selector gap and a local nightly rehearsal.

1. Diagnose the frozen compiler-rt FMA and check the integer oracle against
   a separate implementation. Preserve the accepted fixture and hashes.
2. Implement the missing indexed load in the shared selector, qualify it
   with positive and negative probes, then run the complete module natively.
3. Qualify the 2,048-seed workflow on hosted CI before enabling the schedule.
4. Extend independent checks across the remaining optimizer fixtures and
   record the exact coverage and remaining external dependencies.
5. Run fresh and cached serial Tier 3 and compare the logs. Leave the
   integration policy in force. No acceptance change follows automatically.

## Results

The [frozen FMA investigation](../evidence/frozen_fma_20261213.md) traced
all 2,052 discrepancies to scaling the addend beyond the binary64 range.
System libm agrees with the integer oracle. A guarded copy of the historical
routine passes the 8,193 triples and 39 boundary cases. The original
challenge, accepted artifacts and upstream Zig runtime remain unchanged.

Two compiler defects surfaced during native execution.

- `8cfe595a` sign-extends the single i32 GEP index before scaling it in
  the shared x86-64 address legalizer. The local caller now runs all 17
  functions on all three integer modules, including `licm_load`. The
  selector checks covered positive and negative indices, including a loop
  PHI. The unchanged C harness passed on each module. The Zig caller also
  checks the untouched initializer, ordered arguments, pointer identity
  and both affected cells. During review, `e-p00:64:64:64:32` exposed a
  spelling that bypassed the default address-space check. LLVM 22 accepted
  the layout, but the compiler emitted a full-width addition for a 32-bit
  index. `1102a90b` checks the numeric address space and rejects that
  unsupported layout before emitting instructions.
- `143736ee` keeps numbered slots distinct from quoted names when emitting
  ELF symbols and resolving relocations. The original and `globaldce`
  variants of `symbol_spelling` previously loaded 11 in place of 19 for
  the quoted name. All four variants now return 1,148. The fault control
  deliberately redirects the second load to the numbered slot.

The [hosted rehearsal](https://github.com/alogic0/z-llvm/actions/runs/49128020107)
at `71b6681b` passed all 11 jobs. The eight ranges each ran 256 seeds.
The coverage job found 2,048 distinct IR digests and no failures. The
longest range took about 348 seconds from first to last log entry,
including setup and artifact upload. The fixed regressions took about 159
seconds before the addition of the eight fixture families and the guarded
FMA replay. All jobs finished inside their timeouts. The [workflow](../../.github/workflows/optimizer-nightly.yml)
runs daily at 03:17 UTC and can also be dispatched manually.

## Fixture coverage

The [fixture runner](../../tools/internal_optimizer_fixtures.zig) reuses
each C harness with assertions enabled. It checks the exit status, stderr
and complete stdout against independent expected output. Counts include
the original and each pipeline in [optimizer-correctness](../../tools/run_optimizer_correctness.zig).
Each additional fault changes one operand in the original and must trigger
the corresponding assertion or numeric input and function diagnostic.

| Fixture | Programs | Observations | Local execution |
| --- | ---: | ---: | --- |
| `adce_operands` | 3 | 468 | Direct |
| `optimizer_review_boundaries` | 3 | 402 | Direct |
| `symbol_spelling` | 4 | 320 | Direct |
| `reference_attributes` | 6 | 480 | Direct |
| `globaldce_references` | 4 | 20 | Replace one zero-offset constant GEP with its base. The alias pointer return uses structural fallback. |
| `reference_metadata` | 6 | 480 | Replace three zero-offset constant GEPs with their bases. |
| `optimizer_checkpoint` | 5 | 8,200 | Use the base address in a pointer initializer and spell three i8 shift counts at their declared width where present. |
| `numeric_local_names` | 4 | 640 | Check the numeric slots, decoded names, address tables and dispatch, then use a direct branch and an identity PHI. |
| Total | 35 | 11,010 | 16 direct and 19 derived |

The [numeric adapter](../../tools/internal_numeric.zig) rejects unexpected
table uses and targets. Direct emission of the original indirect branch and
the address-only live-in still needs work. The minimized live-in failure is
in `coverage-numeric-01/return-register-undefined.ll`. The local suite
also checks selection owners. Only `dce_alias_pointer` is allowed to use
structural fallback. These checks do not establish support for arbitrary
constant expressions, aliases or computed branches.

## Audit decision

The [paired audits](../differential_testing.md#optimizer-audit-and-nightly-runs)
now exercise all 11 optimizer fixtures. The eight above match 35 clean
programs and eight fault controls against Clang 22. The audit requires
one independent run header and the matching native object and selection
owner records before each result. It verifies source, harness, candidate
and derived hashes and compiles the unadapted candidate. The 17-function
suite also catches six faults missed by the
historical C harness. The cancellation and extended-negation comparisons
retain the original Clang references and all seven transformed pipelines.

Keep every external comparison. The four derived families still need
direct execution. The direct families share harness code with the external
checks, and local selection does not duplicate the independent LLVM verifier
or the optimizing Clang reference. The current results support recurring
audits. Changing a gate requires a separate coverage and policy review.

## Qualification on the revised compiler

`integration-04` tested `1102a90b` with the updated validation tools.
All 2,604 compiler tests, 81 structural tests and 60 ABI comparisons passed.
LLVM 22 verified the padded address-space input. The compiler rejected it
with exit code 2, the expected `UnsupportedCodegenInstruction` diagnostic
and no assembly. All five fixture tests, 12 focused compiler tests and
nine libm review tests passed. The independent checks, 11-fixture external
suite, paired audits, formatting and documentation checks passed as well.
The independent and Clang fixture logs identify the same Debug provider
(`3543d5f4d8d5`). Its file snapshot verified before and after testing.

### Serial Tier 3

Both runs used a clean checkout of `1102a90b`, the same ReleaseFast provider
(`0c4b4ab61f34`) and the pinned stage4 emitter (`d505fc64b5b4`). Only the
fresh run requested new real-row exports. The cached run reused the three
export caches and ran the gates again in a separate serial directory.

| Run | Gates passed | Export cache | Serial wall time |
| --- | ---: | --- | ---: |
| `tier3-fresh-03` | 17/17 | 3 misses | 55 min 56 s |
| `tier3-cached-01` | 17/17 | 3 hits | 48 min 32 s |

ReleaseFast, ReleaseSafe and ReleaseSmall each lowered, emitted and linked
all 100 selected rows. All 12 executed rows passed in each mode. Both
runs reported zero local failures and the same object bundle identity
(`731abe425aa8`). In `tier3-compare-01`, the [version 5 comparator](../../tools/compare_distribution_all_logs.zig)
matched all 1,676 canonical records in the original logs. Other work ran
on the host, so these times do not establish a performance improvement.
The acceptance counts and integration policy stay unchanged.

## Evidence and storage

Use `local-state/validations/independent-optimizer-followup-20261213/batch-01`.
Each managed stage first writes retention.md with its producers, consumers
and disposition. The fma-* and oracle-* stages use temporary transcriptions,
fixtures, harnesses, caches and executables to diagnose the historical sample.
The selector-* and integration-* stages build private providers, drivers,
objects and caches consumed by unit, execution and comparison checks. The
coverage-* and nightly-* stages use private inputs, reports, executables and
caches for comparison and workflow tests. The tier3-* stages build a private
source tree, serial bundles, real-row scratch and export cache. Retain the
fresh pipeline through the cached run and comparison, then release it.
The final documentation check uses temporary Zig caches and build products
until the check finishes. Keep the log and result with the other evidence.
Collect at completed boundaries. Keep command logs, input identities, unique
reproducers, compact results, run records, dispositions and collection
receipts. Diagnose failed attempts before releasing. No new pins or holds.
