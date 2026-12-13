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
| Same file, `visitLoadInst`, `visitStoreInst` and `visitGetElementPtrInst` | Initialized bytes in bounded objects, indexed i32 loads, shared cells and pointer rebinding on x86-64. |
| `lib/IR/Verifier.cpp`, `Verifier::visitPHINode`, `verifyDominatesUse` and `visitBinaryOperator` | Reject inconsistent edges, uses outside the defining region and mismatched widths. |

Behavioral and generated tests still call `i32 @probe(i32, i32)`.
The optimizer runner uses `Program.decode` and `Machine.invoke` to call
named functions and compare the declared width and all 1 to 128 result bits.
A machine holds the globals, memory and ordered arguments to the fixture's
`optimizer_observe` callback. Each input starts with fresh state. A
1 MiB input limit, 32 functions, 64 blocks per function, 256 SSA slots,
four arguments, a bounded call stack and an instruction budget keep failures
finite. Unsupported syntax, invalid IR, undefined arithmetic and resource
exhaustion have separate errors. Poison, undef, flagged arithmetic, arbitrary
pointer operations, atomics and floating point are outside the comparison.

The [behavioral cases](../../test/behavioral/README.md) exercise the
standalone IR-to-object path. The generated suite retains its five fold
checks. The [optimizer suite](../../tools/internal_optimizer.zig) checks
all 17 functions in [optimizer_correctness.ll](../../test/opt/inputs/optimizer_correctness.ll)
before and after `early-cse,instcombine,licm,sccp,globalopt` and `release-o3`,
including nine required folds. On a wrong answer it replays pass prefixes
from the input and reports the first change it can attribute.
The [external comparisons](../differential_testing.md) still cover the wider
IR, Zig frontend, ABI and distribution contracts.
