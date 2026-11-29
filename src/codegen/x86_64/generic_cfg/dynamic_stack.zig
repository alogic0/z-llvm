//! Variable-sized local objects live below the fixed frame. Saved stack
//! pointers are ordinary SSA pointer values and survive calls in their usual homes.
const std = @import("std");
const ir = @import("../../../ir.zig");
const operands = @import("../../../ir/operands.zig");
const state = @import("composed_selector_state.zig");
const storage = @import("storage_layout.zig");
const sysv = @import("../sysv_abi.zig");
const Selector = state.ComposedBlockSelector;
const Diagnostic = state.Diagnostic;

pub fn required(f: ir.Function, comptime explicit_counts: bool) bool {
    for (f.blocks.items, 0..) |b, i| for (b.instructions.items) |inst| {
        if (inst.removed) continue;
        switch (inst.kind) {
            .alloca => |a| if (a.count != null and (explicit_counts or i != 0 or !a.isSingleObject())) return true,
            .call => |c| if (operation(c.callee) != null) return true,
            else => {},
        }
    };
    return false;
}

pub const Op = enum { save, restore };
pub fn operation(name: []const u8) ?Op {
    if (name.len == 0 or (name[0] != '"' and !std.mem.startsWith(u8, name, "llvm.stack"))) return null;
    if (ir.identifiers.eql(name, "llvm.stacksave.p0")) return .save;
    if (ir.identifiers.eql(name, "llvm.stackrestore.p0")) return .restore;
    return null;
}

pub fn inspect(call: ir.CallInst, op: Op) ?Diagnostic {
    const bad: Diagnostic = .{ .unsupported_instruction = "dynamic-stack-intrinsic-signature" };
    if (call.callee_value != null or call.callee_function_ty != null or call.raw_args != null or
        (call.calling_conv != null and !std.mem.eql(u8, call.calling_conv.?, "ccc"))) return bad;
    sysv.rejectUnsupportedCallEnvelope(call) catch return bad;
    switch (op) {
        .save => if (call.ret_ty != .ptr or call.args.items.len != 0) return bad,
        .restore => {
            if (call.ret_ty != .void or call.args.items.len != 1 or call.args.items[0].ty != .ptr) return bad;
            sysv.rejectUnsupportedCallArgAttrs(call.args.items[0]) catch return bad;
        },
    }
    return null;
}

fn definition(f: ir.Function, value: ir.Value) ?ir.Instruction {
    if (value != .named) return null;
    for (f.blocks.items) |b| for (b.instructions.items) |inst| {
        if (!inst.removed and inst.result != null and std.mem.eql(u8, inst.result.?, value.named)) return inst;
    };
    return null;
}

fn isSave(f: ir.Function, value: ir.Value) bool {
    const def = definition(f, value) orelse return false;
    return def.kind == .call and operation(def.kind.call.callee) == .save and inspect(def.kind.call, .save) == null;
}

fn noLocalReference(text: ?[]const u8) bool {
    return if (text) |s| std.mem.indexOfScalar(u8, s, '%') == null else true;
}

fn knownOperandEnvelope(inst: ir.Instruction) bool {
    return switch (inst.kind) {
        .alloca => |a| noLocalReference(a.attrs),
        .call => |c| blk: {
            if (c.inline_asm != null or c.raw_args != null or c.operand_bundle != null or !noLocalReference(c.attrs) or !noLocalReference(c.ret_attrs)) break :blk false;
            for (c.args.items) |arg| if (!noLocalReference(arg.attrs) or arg.value == .constant_expr or arg.value == .vector) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

/// Clang at -O0 spills the token to a dedicated, unaliased pointer slot.
/// Admit that form only when every use is a load or a store of a real token.
fn isToken(f: ir.Function, value: ir.Value) bool {
    if (isSave(f, value)) return true;
    const def = definition(f, value) orelse return false;
    if (def.kind != .load or def.kind.load.ty != .ptr or def.kind.load.ptr != .named) return false;
    const slot = def.kind.load.ptr;
    const backing = definition(f, slot) orelse return false;
    if (backing.kind != .alloca or !backing.kind.alloca.isSingleObject() or backing.kind.alloca.allocated_ty != .ptr) return false;
    var initialized = false;
    for (f.blocks.items) |b| {
        for (b.instructions.items) |*inst| {
            if (inst.removed) continue;
            const use = operands.instructionUses(inst, slot.named, .ptr);
            if (use.coverage.has_opaque_references and !knownOperandEnvelope(inst.*)) return false;
            if (use.occurrences == 0) continue;
            if (use.occurrences != 1) return false;
            switch (inst.kind) {
                .load => |load| if (load.ty != .ptr or !load.ptr.eql(slot)) return false,
                .store => |store| {
                    if (store.ty != .ptr or !store.ptr.eql(slot) or !isSave(f, store.value)) return false;
                    initialized = true;
                },
                else => return false,
            }
        }
        if (b.terminator) |*term| {
            const use = operands.terminatorUses(term, slot.named, null);
            if (use.occurrences != 0 or use.coverage.has_opaque_references) return false;
        }
    }
    return initialized;
}

pub fn lowerCall(s: *Selector, result: ?[]const u8, call: ir.CallInst, op: Op) !?Diagnostic {
    if (inspect(call, op)) |d| return d;
    if (!s.machine.has_dynamic_stack) return .{ .unsupported_instruction = "missing-dynamic-frame" };
    switch (op) {
        .save => {
            try state.clobberAccumulator(s);
            try s.machine.instructions.append(s.allocator, .vla_save_rax);
            if (result) |name| try state.bindRax(s, name);
        },
        .restore => {
            const token = call.args.items[0].value;
            if (!isToken((s.function orelse return error.MissingDynamicFunction).*, token))
                return .{ .unsupported_value = "dynamic-stack-restore-token" };
            try state.emitValueIntoRax(s, token);
            try s.machine.instructions.append(s.allocator, .vla_restore_rax);
        },
    }
    return null;
}

pub fn allocate(s: *Selector, result: ?[]const u8, a: ir.AllocaInst) !?Diagnostic {
    const count = a.count orelse unreachable;
    if (a.allocated_ty_addrspace != null or count.ty != .int or (count.ty.int != 64 and count.ty.int != 32))
        return .{ .unsupported_type = "dynamic-alloca-address-space-or-count" };
    const layout = storage.query(s.module_context, a.allocated_ty) orelse return .{ .unsupported_type = "dynamic-alloca-element" };
    if (layout.bytes == 0) return .{ .unsupported_type = "dynamic-alloca-zero-element" };
    var alignment = @max(@as(u32, 16), layout.alignment);
    if (a.attrs) |attrs| {
        const text = std.mem.trim(u8, attrs, " \t");
        if (!std.mem.startsWith(u8, text, "align ")) return .{ .unsupported_instruction = "dynamic-alloca-attributes" };
        const parsed = std.fmt.parseUnsigned(u32, text[6..], 10) catch return .{ .unsupported_instruction = "dynamic-alloca-alignment" };
        if (!std.math.isPowerOfTwo(parsed) or parsed > (1 << 30)) return .{ .unsupported_instruction = "dynamic-alloca-alignment" };
        alignment = @max(alignment, parsed);
    }
    // Materialize before clobbering: an existing sole use may already be in
    // RAX and its last live position is this very instruction.
    if (count.value == .int) {
        try state.clobberAccumulator(s);
        const bits: i64 = std.math.cast(i64, count.value.int) orelse return .{ .unsupported_value = "dynamic-alloca-count-range" };
        if (bits < 0) return .{ .unsupported_value = "dynamic-alloca-count-range" };
        try s.machine.instructions.append(s.allocator, .{ .mov_imm_rax = bits });
    } else {
        try state.emitValueIntoAccumulator(s, count.value, count.ty.int);
        try state.clobberAccumulator(s);
    }
    try state.emitEflagsInstruction(s, .{ .vla_allocate_rax = .{ .element_size = layout.bytes, .alignment = alignment, .count32 = count.ty.int == 32 } }, .clobber);
    if (result) |name| {
        try state.bindRax(s, name);
        try s.abi_pointer_params.put(name, {});
    }
    return null;
}
