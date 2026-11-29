//! Closed descriptions of supported nonempty assembly. The template, constraints
//! and typed operands must all agree; no general assembly parsing is implied.
const std = @import("std");
const ir = @import("../../ir.zig");
const sysv = @import("sysv_abi.zig");

pub const Operation = union(enum) {
    compiler_barrier,
    tied_word_barrier,
    spin_pause,
    round_sse_to_i64,
    locked_stack_barrier,
    halt,
    linux_syscall: u3,
    read_thread_pointer,
    munmap_exit,
    register_snapshot,
    unsigned_divide,
    valgrind_client_request,
};

pub const client_request_template = " rolq  $$3,  %rdi ; rolq $$13, %rdi\\0A rolq  $$61, %rdi ; rolq $$51, %rdi\\0A xchgq %rbx, %rbx";
pub const client_request_template_pointer = " rolq  $$3,    %rdi ; rolq $$13, %rdi\\0A rolq  $$61,   %rdi ; rolq $$51, %rdi\\0A xchgq %rbx, %rbx";
pub const client_request_constraints = "={rdx},{rax},{rdx},~{cc},~{memory},~{dirflag},~{fpsr},~{flags}";
pub const client_request_constraints_pointer = "={rdx},{rax},{rdx},~{memory},~{dirflag},~{fpsr},~{flags}";

pub fn clientRequest(call: ir.CallInst) bool {
    const assembly = call.inline_asm orelse return false;
    if (!assembly.sideeffect or
        (!std.mem.eql(u8, assembly.template, client_request_template) and !std.mem.eql(u8, assembly.template, client_request_template_pointer)) or
        (!std.mem.eql(u8, assembly.constraints, client_request_constraints) and !std.mem.eql(u8, assembly.constraints, client_request_constraints_pointer)) or
        !call.ret_ty.eql(.{ .int = 64 }) or call.args.items.len != 2 or call.callee_value != null or
        call.callee_function_ty != null or call.calling_conv != null or call.raw_args != null or call.operand_bundle != null or call.ret_attrs != null) return false;
    if (call.tail_kind) |tail| if (std.mem.eql(u8, tail, "musttail")) return false;
    if (!call.args.items[0].ty.eql(.{ .int = 64 }) and call.args.items[0].ty != .ptr) return false;
    if (!call.args.items[1].ty.eql(.{ .int = 64 })) return false;
    for (call.args.items) |arg| if (arg.attrs != null) return false;
    return true;
}

pub fn unsignedDivide(call: ir.CallInst) bool {
    const assembly = call.inline_asm orelse return false;
    if (assembly.sideeffect or !std.mem.eql(u8, assembly.template, "divq ${2}") or
        !std.mem.eql(u8, assembly.constraints, "={rax},={rdx},r,{rax},{rdx},~{dirflag},~{fpsr},~{flags}") or
        call.args.items.len != 3 or call.callee_value != null or call.callee_function_ty != null or call.calling_conv != null or call.raw_args != null or call.operand_bundle != null or call.ret_attrs != null) return false;
    const layout = @import("../../zig_air_type_layout.zig");
    if (!call.ret_ty.eql(.{ .int = 128 }) and !(call.ret_ty == .aggregate and layout.fieldCount(call.ret_ty) == 2 and
        (layout.fieldType(call.ret_ty, 0) orelse return false).eql(.{ .int = 64 }) and (layout.fieldType(call.ret_ty, 1) orelse return false).eql(.{ .int = 64 }))) return false;
    if (call.tail_kind) |tail| if (std.mem.eql(u8, tail, "musttail")) return false;
    for (call.args.items) |arg| if (!arg.ty.eql(.{ .int = 64 }) or arg.attrs != null) return false;
    return true;
}

pub const snapshot_template = " movq %rax, 0x00(%rdi)\\0A movq %rdx, 0x08(%rdi)\\0A movq %rcx, 0x10(%rdi)\\0A movq %rbx, 0x18(%rdi)\\0A movq %rsi, 0x20(%rdi)\\0A movq %rdi, 0x28(%rdi)\\0A movq %rbp, 0x30(%rdi)\\0A movq %rsp, 0x38(%rdi)\\0A movq %r8,  0x40(%rdi)\\0A movq %r9,  0x48(%rdi)\\0A movq %r10, 0x50(%rdi)\\0A movq %r11, 0x58(%rdi)\\0A movq %r12, 0x60(%rdi)\\0A movq %r13, 0x68(%rdi)\\0A movq %r14, 0x70(%rdi)\\0A movq %r15, 0x78(%rdi)\\0A leaq (%rip), %rax\\0A movq %rax, 0x80(%rdi)";
pub const snapshot_constraints = "{rdi},~{memory},~{rax},~{dirflag},~{fpsr},~{flags}";
pub const syscall_inputs = [_][]const u8{ "{rax}", "{rdi}", "{rsi}", "{rdx}", "{r10}", "{r8}", "{r9}" };
pub const syscall_clobbers = "~{memory},~{rcx},~{r11},~{dirflag},~{fpsr},~{flags}";

pub fn classify(call: ir.CallInst) ?Operation {
    if (clientRequest(call)) return .valgrind_client_request;
    if (unsignedDivide(call)) return .unsigned_divide;
    const asm_value = call.inline_asm orelse return null;
    const runtime = @import("linux_runtime_asm.zig");
    if (runtime.plain(call)) {
        const default_clobbers = "~{dirflag},~{fpsr},~{flags}";
        if (asm_value.sideeffect and asm_value.template.len == 0 and call.ret_ty == .void and
            call.args.items.len == 2 and std.mem.eql(u8, asm_value.constraints, "X,X," ++ default_clobbers))
        {
            for (call.args.items) |arg| {
                if (arg.ty != .ptr or arg.attrs != null or arg.abi_x87_memory or arg.abi_split_integer) return null;
            }
            return .compiler_barrier;
        }
        if (asm_value.template.len == 0 and call.ret_ty.eql(.{ .int = 64 }) and call.args.items.len == 1 and
            std.mem.eql(u8, asm_value.constraints, "=r,0,~{memory}," ++ default_clobbers))
        {
            const input = call.args.items[0];
            if (input.ty.eql(call.ret_ty) and input.attrs == null and !input.abi_x87_memory and !input.abi_split_integer) return .tied_word_barrier;
        }
        if (call.args.items.len == 1 and call.ret_ty.eql(.{ .int = 64 }) and
            std.mem.eql(u8, asm_value.constraints, "=r,x," ++ default_clobbers))
        {
            const arg = call.args.items[0];
            if (arg.attrs == null and !arg.abi_split_integer and !arg.abi_x87_memory and
                ((arg.ty == .float and std.mem.eql(u8, asm_value.template, "cvtss2si $1, $0")) or
                (arg.ty == .double and std.mem.eql(u8, asm_value.template, "cvtsd2si $1, $0"))))
                return .round_sse_to_i64;
        }
        if (asm_value.sideeffect and call.ret_ty == .void and call.args.items.len == 0 and
            (std.mem.eql(u8, asm_value.constraints, default_clobbers) or std.mem.eql(u8, asm_value.constraints, "~{memory}," ++ default_clobbers)))
        {
            if (asm_value.template.len == 0) return .compiler_barrier;
            if (std.mem.eql(u8, asm_value.template, "lock; orl $$0,(%rsp)") and
                std.mem.eql(u8, asm_value.constraints, "~{memory}," ++ default_clobbers)) return .locked_stack_barrier;
            if (std.mem.eql(u8, asm_value.template, "pause")) return .spin_pause;
            if (std.mem.eql(u8, asm_value.template, "hlt")) return .halt;
        }
        if (!asm_value.sideeffect and call.ret_ty.eql(.{ .int = 64 }) and call.args.items.len == 0 and
            std.mem.eql(u8, asm_value.template, runtime.tls_read) and
            std.mem.eql(u8, asm_value.constraints, "=r,~{dirflag},~{fpsr},~{flags}")) return .read_thread_pointer;
        if (asm_value.sideeffect and call.ret_ty == .void and call.args.items.len == 2 and
            std.mem.eql(u8, asm_value.template, runtime.munmap_exit) and
            std.mem.eql(u8, asm_value.constraints, "{rdi},{rsi},~{dirflag},~{fpsr},~{flags}"))
        {
            for (call.args.items) |arg| {
                if (!arg.ty.eql(.{ .int = 64 }) or arg.attrs != null or arg.abi_x87_memory or arg.abi_split_integer) return null;
            }
            return .munmap_exit;
        }
    }
    if (!asm_value.sideeffect or call.callee_value != null or call.callee_function_ty != null or
        call.calling_conv != null or
        call.raw_args != null or call.operand_bundle != null) return null;
    if (std.mem.eql(u8, asm_value.template, snapshot_template) and
        std.mem.eql(u8, asm_value.constraints, snapshot_constraints) and
        call.ret_attrs == null and
        call.ret_ty == .void and call.args.items.len == 1 and call.args.items[0].ty == .ptr)
    {
        if (call.native_query != null or call.va_arg or call.args.items[0].abi_x87_memory or call.args.items[0].abi_split_integer) return null;
        if (call.args.items[0].attrs) |facts| if (!sysv.pointerCallAttrsAreAdvisory(facts)) return null;
        var envelope = call;
        envelope.inline_asm = null;
        sysv.rejectUnsupportedCallEnvelope(envelope) catch return null;
        sysv.rejectUnsupportedCallArgAttrs(call.args.items[0]) catch return null;
        return .register_snapshot;
    }
    if (!std.mem.eql(u8, asm_value.template, "syscall") or !call.ret_ty.eql(.{ .int = 64 }) or
        call.args.items.len == 0 or call.args.items.len > syscall_inputs.len) return null;
    // This exact instruction contract supplies the assembly effects. Reuse the
    // ordinary call validators for typed facts and optional tail hints without
    // changing the source IR or admitting a mandatory tail-call guarantee.
    var envelope = call;
    envelope.inline_asm = null;
    sysv.rejectUnsupportedCallEnvelope(envelope) catch return null;
    var constraints = std.mem.splitScalar(u8, asm_value.constraints, ',');
    if (!std.mem.eql(u8, constraints.next() orelse return null, "={rax}")) return null;
    for (call.args.items, 0..) |arg, index| {
        if (!arg.ty.eql(.{ .int = 64 }) or !std.mem.eql(u8, constraints.next() orelse return null, syscall_inputs[index])) return null;
        sysv.rejectUnsupportedCallArgAttrs(arg) catch return null;
    }
    if (!std.mem.eql(u8, constraints.rest(), syscall_clobbers)) return null;
    return .{ .linux_syscall = @intCast(call.args.items.len - 1) };
}
