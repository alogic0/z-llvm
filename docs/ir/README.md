# LLVM IR reference

The parser reads LLVM-compatible text into the shared IR. The verifier checks
the invariants that optimization passes and code generation rely on.
[Compiler architecture](../architecture.md) · [Verifier rules](verifier.md) · [Unsupported constructs](unsupported.md)

| Working with | References |
| --- | --- |
| Modules and symbols | [Module records and globals](module.md) · [Module-level assembly](module_asm.md) · [Named types](named_types.md) · [Identifier spelling and identity](../ir_identifiers.md) |
| Instructions and operands | [Values and constants](values.md) · [Scalar operations](scalar.md) · [Select](select.md) · [Vectors](vectors.md) |
| Blocks and edges | [Control flow](control_flow.md) · [Exception handling](exception_handling.md) |
| Memory and concurrency | [Memory operations](memory.md) · [Atomics and inline assembly](atomics_inline_asm.md) · [Concurrency and thread-local storage](concurrency_tls.md) |

For evidence from actual Zig output, start with the [fixture corpus](../fixtures/zig_ir/README.md).

## Independent integer interpreter

The [test interpreter](../../tools/internal_ir.zig) and its
[decoder](../../tools/internal_ir/decode.zig) use only Zig's standard library.
They check a defined integer subset before and after local optimization.
The production parser, verifier and constant folder supply no expected values.
The upstream mapping uses LLVM 22 checkout `c0262e742787`.

| Source under `llvm-project-22/llvm` | Behavior checked |
| --- | --- |
| `lib/ExecutionEngine/Interpreter/Execution.cpp`, `Interpreter::visitBinaryOperator`, `visitICmpInst`, `visitTruncInst` and `visitSExtInst` | Fixed-width bit patterns, signed division toward zero, signed and unsigned comparisons and integer conversions. |
| Same file, `visitBranchInst`, `SwitchToNewBasicBlock` and `visitCallBase` | Predecessor selection, simultaneous PHI updates and local calls. |
| Same file, `visitLoadInst` and `visitStoreInst` | Bounded nonescaping stack slots with initialized bytes at offset zero on x86-64. |
| `lib/IR/Verifier.cpp`, `Verifier::visitPHINode`, `verifyDominatesUse` and `visitBinaryOperator` | Reject inconsistent edges, uses outside the defining region and mismatched widths. |

The entry point is `i32 @probe(i32, i32)`. Values are 1 to 64 bits. A
1 MiB input limit, 32 functions, 64 blocks per function, 256 SSA slots,
four arguments, a bounded call stack and an instruction budget keep failures
finite. Unsupported syntax, invalid IR, undefined arithmetic and resource
exhaustion have separate errors. Poison, undef, flagged arithmetic, arbitrary
pointer operations, atomics and floating point are outside the comparison.

The [behavioral cases](../../test/behavioral/README.md) exercise the
standalone IR-to-object path. The generated suite reads five integer functions
from [optimizer_correctness.ll](../../test/opt/inputs/optimizer_correctness.ll)
before and after `early-cse,instcombine,licm,sccp,globalopt` and `release-o3`.
The [external comparisons](../differential_testing.md) still cover the wider
IR, Zig frontend, ABI and distribution contracts.
