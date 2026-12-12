/* Share the SysV register, stack guard and direction flag checks. The linker
 * drops the original probes in .text when linking this separate section. */
#include "../abi_diff/abi_shim.S"

        .section .text.stack_caller,"ax",@progbits
        .macro CHECK_STACK alignment
        .globl __wrap_aligned_stack_\alignment
        .type __wrap_aligned_stack_\alignment,@function
__wrap_aligned_stack_\alignment:
        /* POSTCHECK writes two words and returns a bit mask to this wrapper. */
        subq $24, %rsp
        movq %rsp, %rsi
        call .Lprobe_\alignment
        testq %rax, %rax
        jnz .Lfailed
        movq (%rsp), %rax
        addq $24, %rsp
        ret
        .size __wrap_aligned_stack_\alignment,.-__wrap_aligned_stack_\alignment

.Lprobe_\alignment:
        PROLOGUE %rsi
        call __real_aligned_stack_\alignment
#ifdef CLOBBER_RBX
        xorq %rbx, %rbx
#endif
        POSTCHECK u64
        .endm
        CHECK_STACK 32
        CHECK_STACK 64
        CHECK_STACK 128
        CHECK_STACK 256
        CHECK_STACK 1024
        CHECK_STACK 4096

.Lfailed:
        /* Reserve exit 71 for an isolated RBX clobber. */
        movl $71, %edi
        cmpq $1, %rax
        je .Lexit
        incl %edi
.Lexit:
        call _exit@PLT
        ud2
