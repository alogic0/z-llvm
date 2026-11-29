//! Transfer SSE payloads through the native x87 register stack. Loading a
//! binary32/64 is exact; storing rounds using the caller's x87 control word.
const ir = @import("../../../ir.zig");
const state = @import("composed_selector_state.zig");
const fp = @import("composed_selector_fp.zig");
const Selector = state.ComposedBlockSelector;
const x87 = @import("extended80_arithmetic.zig");
const Diagnostic = @import("inspection.zig").Diagnostic;

/// One FLDT reads the full 80-bit value without touching ABI padding. The
/// private register-pair home then carries it like other x87 SSA values.
pub fn loadVolatile(selector: *Selector, name: []const u8, load: ir.LoadInst) !?Diagnostic {
    if (!load.attrs.is_volatile or load.attrs.isAtomic() or load.attrs.syncscope != null or
        load.ty_addrspace != null or load.ptr_addrspace != null or !load.ty.eql(.{ .int = 128 }))
        return .{ .unsupported_type = "extended80-volatile-load" };
    const source = state.resolveValue(selector, load.ptr) orelse return .{ .unsupported_value = "extended80-volatile-source" };
    switch (source) {
        .stack128, .arg64, .scratch64, .spill64, .rax => {},
        else => return .{ .unsupported_value = "extended80-volatile-source" },
    }
    const output = state.allocatePairSpillSlots(selector, name) orelse return .{ .no_spill_envelope = "extended80-volatile-output" };
    try state.materializeLocIntoLoc(selector, source, .{ .scratch64 = .rcx });
    try state.clobberAccumulator(selector);
    try state.clobberArgReg(selector, .rdx);
    try state.emitEflagsInstruction(selector, .x87_load_tbyte_rcx, .preserve);
    try x87.storePair(selector, name, output);
    return null;
}

/// A volatile long double store writes ten bytes in one FSTPT, leaving the
/// final six bytes of a SysV stack slot untouched.
pub fn storeVolatile(selector: *Selector, store: ir.StoreInst) !?Diagnostic {
    if (!store.attrs.is_volatile or store.attrs.isAtomic() or store.attrs.syncscope != null or
        store.ty_addrspace != null or store.ptr_addrspace != null or !store.ty.eql(.{ .int = 128 }))
        return .{ .unsupported_type = "extended80-volatile-store" };
    const input = try state.ensurePairSpill(selector, store.value);
    const destination = state.resolveValue(selector, store.ptr) orelse return .{ .unsupported_value = "extended80-volatile-destination" };
    switch (destination) {
        .stack128, .arg64, .scratch64, .spill64, .rax => {},
        else => return .{ .unsupported_value = "extended80-volatile-destination" },
    }
    try state.materializeLocIntoLoc(selector, destination, .{ .scratch64 = .rcx });
    try state.clobberAccumulator(selector);
    try state.clobberArgReg(selector, .rdx);
    try x87.loadPair(selector, input);
    try state.emitEflagsInstruction(selector, .x87_store_tbyte_rcx, .preserve);
    return null;
}

pub fn compare(selector: *Selector, name: []const u8, operation: ir.FcmpInst) !?Diagnostic {
    const lhs = try state.ensurePairSpill(selector, operation.lhs);
    const rhs = try state.ensurePairSpill(selector, operation.rhs);
    try state.clobberAccumulator(selector);
    try state.clobberArgReg(selector, .rdx);
    // F(U)COMIP compares ST0 with ST1. Load the left operand last.
    try x87.loadPair(selector, rhs);
    try x87.loadPair(selector, lhs);
    try selector.machine.instructions.append(selector.allocator, .{ .x87_compare_pop2 = if (operation.abi_x87_comparison == .signaling) .signaling else .quiet });
    try selector.machine.instructions.append(selector.allocator, .{ .set_fcmp_eax = operation.predicate });
    try state.bindEax(selector, name);
    return null;
}

pub fn castValue(selector: *Selector, name: []const u8, cast: ir.CastInst) !?Diagnostic {
    if (cast.op == .fpext or cast.op == .sitofp) {
        const output = state.allocatePairSpillSlots(selector, name) orelse return .{ .no_spill_envelope = "extended80-conversion-output" };
        if (cast.op == .sitofp) {
            if (cast.from_ty.eql(.{ .int = 64 })) {
                try state.emitValueIntoRax(selector, cast.value);
                try state.emitEflagsInstruction(selector, .x87_load_rax_i64, .preserve);
            } else {
                try state.emitValueIntoEax(selector, cast.value);
                try state.emitEflagsInstruction(selector, .x87_load_eax_i32, .preserve);
            }
        } else {
            if (try fp.materializeFpValue(selector, cast.value, .xmm0, if (cast.from_ty == .double) 64 else 32)) |diagnostic| return diagnostic;
            try state.emitEflagsInstruction(selector, .{ .x87_load_xmm0 = if (cast.from_ty == .double) .double else .single }, .preserve);
        }
        try state.clobberAccumulator(selector);
        try state.clobberArgReg(selector, .rdx);
        try x87.storePair(selector, name, output);
    } else {
        const input = try state.ensurePairSpill(selector, cast.value);
        try state.clobberAccumulator(selector);
        try state.clobberArgReg(selector, .rdx);
        if (cast.op == .fptosi) {
            try x87.loadPair(selector, input);
            const wide = cast.to_ty.eql(.{ .int = 64 });
            try state.emitEflagsInstruction(selector, .{ .x87_truncate_integer = if (wide) .qword else .dword }, .clobber);
            try state.bindResultLoc(selector, name, if (wide) .rax else .eax);
            return null;
        }
        try state.clobberXmmReg(selector, .xmm0);
        try x87.loadPair(selector, input);
        try state.emitEflagsInstruction(selector, .{ .x87_store_xmm0 = if (cast.to_ty == .double) .double else .single }, .preserve);
        try state.bindResultLoc(selector, name, .{ .xmm = .{ .reg = .xmm0, .bits = if (cast.to_ty == .double) 64 else 32 } });
    }
    return null;
}

test "constrained extended cast rejects inconsistent physical stack depth" {
    const std = @import("std");
    const verify = @import("../verify_x87.zig").verify;
    var f = @import("../machine.zig").MachineFunction.init("probe", .void);
    defer f.deinit(std.testing.allocator);
    try f.instructions.appendSlice(std.testing.allocator, &.{ .{ .x87_load_xmm0 = .single }, .{ .x87_compare_pop2 = .signaling }, .ret });
    try std.testing.expectError(error.X87StackUnderflow, verify(f));
    f.instructions.clearRetainingCapacity();
    try f.instructions.appendSlice(std.testing.allocator, &.{ .{ .x87_load_xmm0 = .double }, .{ .x87_store_xmm0 = .single }, .ret });
    try verify(f);
}

test "constrained extended cast keeps a discarded narrowing at machine generation" {
    const std = @import("std");
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a,
        \\target datalayout = "e-i128:128-f80:128"
        \\declare float @llvm.experimental.constrained.fptrunc.f32.f80(x86_fp80,metadata,metadata)
        \\define void @discard(x86_fp80 %x) strictfp {
        \\entry:
        \\  %r = call float @llvm.experimental.constrained.fptrunc.f32.f80(x86_fp80 %x, metadata !"round.dynamic", metadata !"fpexcept.strict")
        \\  ret void
        \\}
    );
    defer module.deinit();
    try module.verify();
    const machine = @import("../machine.zig");
    var f = machine.MachineFunction.init("discard", .void);
    defer f.deinit(a);
    const context: machine.ReadOnlyModuleContext = .{ .globals = module.globals.items, .named_types = module.named_types.items, .target_datalayout = module.target_datalayout };
    const selector = @import("../generic_cfg_selector.zig");
    const selected = try selector.tryLowerWithContext(a, &f, module.functions.items[0], &context);
    try std.testing.expectEqual(selector.SelectionResult.selected, selected);
    try @import("../verify.zig").verifyFunction(f);
    var count: usize = 0;
    for (f.instructions.items) |inst| if (inst == .x87_store_xmm0) {
        try std.testing.expect(inst.x87_store_xmm0 == .single);
        count += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), count);
}
