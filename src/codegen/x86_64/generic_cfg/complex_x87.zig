//! SysV COMPLEX_X87 uses ST(0) for real and ST(1) for imaginary.
//! Split the logical LLVM return aggregate into two lanes before the scalar
//! extended80 pass. Only this private view can insert x87 transfer operations.
const std = @import("std");
const ir = @import("../../../ir.zig");
const state = @import("composed_selector_state.zig");
const forms = @import("scalar_forms.zig");
const diag = @import("inspection.zig").Diagnostic;
const machine = @import("../machine.zig");
const type_parser = @import("../../../ir/parser_types_values.zig");

pub const pair_type: ir.Type = .{ .aggregate = "{ x86_fp80, x86_fp80 }" };
pub fn isPair(ty: ir.Type) bool {
    if (ty != .aggregate) return false;
    const t = std.mem.trim(u8, ty.aggregate, " \t");
    if (t.len < 2 or t[0] != '{' or t[t.len - 1] != '}') return false;
    var lanes = std.mem.splitScalar(u8, t[1 .. t.len - 1], ',');
    inline for (0..2) |_| if (!std.mem.eql(u8, std.mem.trim(u8, lanes.next() orelse return false, " \t"), "x86_fp80")) return false;
    return lanes.next() == null;
}

pub fn returnDepth(ty: ir.Type) u4 {
    return if (ty == .x86_fp80) 1 else if (isPair(ty)) 2 else 0;
}

fn cConvention(cc: ?[]const u8) bool {
    return cc == null or std.mem.eql(u8, cc.?, "ccc");
}

fn ordinaryReturn(attrs: ?[]const u8) bool {
    var tokens = std.mem.tokenizeAny(u8, attrs orelse return true, " \t");
    while (tokens.next()) |token| if (!std.mem.eql(u8, token, "dso_local") and !std.mem.eql(u8, token, "noundef")) return false;
    return true;
}

const Lanes = [2]ir.Value;
const Source = union(enum) { lanes: Lanes, insert: ir.InsertValueInst };

fn index(indices: []const u8) !u1 {
    const t = std.mem.trim(u8, indices, " \t");
    if (std.mem.eql(u8, t, "0")) return 0;
    if (std.mem.eql(u8, t, "1")) return 1;
    return error.UnsupportedComplexX87;
}

const Split = struct {
    a: std.mem.Allocator,
    fun: ir.Function,
    sources: std.StringHashMapUnmanaged(Source) = .empty,
    names: forms.TemporaryNames = .{},

    fn fresh(s: *Split) !ir.Value {
        return .{ .named = try forms.temporary(s.a, s.fun, &s.names) };
    }

    fn imaginaryAddress(s: *Split, b: *ir.BasicBlock, ptr: ir.Value) !ir.Value {
        var indices: std.ArrayList(ir.GepIndex) = .empty;
        try indices.append(s.a, .{ .ty = .{ .int = 64 }, .value = .{ .int = 16 } });
        const address = try s.fresh();
        try b.instructions.append(s.a, .{ .result = address.named, .kind = .{ .gep = .{
            .source_ty = .{ .int = 8 },
            .ptr = ptr,
            .indices = indices,
        } } });
        return address;
    }

    fn lane(s: *const Split, value: ir.Value, which: u1) !ir.Value {
        var v = value;
        var remaining = s.sources.count() + 1;
        while (remaining > 0) : (remaining -= 1) switch (v) {
            .undef, .poison => return v,
            .zero_initializer => return .{ .fp = "0xK00000000000000000000" },
            .constant_expr => |raw| {
                const text = std.mem.trim(u8, raw, " \t");
                if (text.len < 2 or text[0] != '{' or text[text.len - 1] != '}') return error.UnsupportedComplexX87;
                var it = std.mem.splitScalar(u8, text[1 .. text.len - 1], ',');
                var values: Lanes = undefined;
                for (&values) |*out| {
                    const typed = std.mem.trim(u8, it.next() orelse return error.UnsupportedComplexX87, " \t");
                    if (!std.mem.startsWith(u8, typed, "x86_fp80 ")) return error.UnsupportedComplexX87;
                    out.* = type_parser.parseValue(std.mem.trim(u8, typed["x86_fp80 ".len..], " \t")) catch return error.UnsupportedComplexX87;
                }
                if (it.next() != null) return error.UnsupportedComplexX87;
                return values[which];
            },
            .named => |name| switch (s.sources.get(name) orelse return error.UnsupportedComplexX87) {
                .lanes => |lanes| return lanes[which],
                .insert => |insert| {
                    if ((try index(insert.indices)) == which) return insert.value;
                    v = insert.aggregate;
                },
            },
            else => return error.UnsupportedComplexX87,
        };
        return error.UnsupportedComplexX87;
    }

    fn appendLaneOp(s: *Split, b: *ir.BasicBlock, input: ?ir.Value, result: ?[]const u8) !void {
        var args: std.ArrayList(ir.CallArg) = .empty;
        if (input) |v| try args.append(s.a, .{ .ty = .x86_fp80, .value = v });
        try b.instructions.append(s.a, .{ .result = result, .kind = .{ .call = .{
            .ret_ty = if (input == null) .x86_fp80 else .void,
            .callee = "zllvm.private.x87.lane",
            .complex_x87_action = if (input == null) .pop else .push,
            .args = args,
        } } });
    }

    fn run(s: *Split) !ir.Function {
        for (s.fun.blocks.items) |b| for (b.instructions.items) |inst| {
            if (inst.removed) continue;
            const ty = inst.resultType() orelse continue;
            if (!isPair(ty)) continue;
            const name = inst.result orelse continue;
            const src: Source = switch (inst.kind) {
                .insertvalue => |v| if (v.value_ty == .x86_fp80) .{ .insert = v } else return error.UnsupportedComplexX87,
                .call, .load, .phi, .select, .freeze => .{ .lanes = .{ try s.fresh(), try s.fresh() } },
                else => return error.UnsupportedComplexX87,
            };
            try s.sources.put(s.a, name, src);
        };
        var f = s.fun;
        if (isPair(f.ret_ty)) {
            if (!cConvention(f.calling_conv) or !ordinaryReturn(f.ret_attrs)) return error.UnsupportedComplexX87;
            f.ret_ty = .void;
            f.ret_attrs = null;
        }
        f.blocks = try s.fun.blocks.clone(s.a);
        for (f.blocks.items) |*b| {
            const original = b.instructions.items;
            b.instructions = .empty;
            for (original) |inst| {
                if (inst.removed) continue;
                switch (inst.kind) {
                    .load => |load| if (isPair(load.ty)) {
                        if (load.attrs.isBarrier() or load.attrs.syncscope != null or load.ty_addrspace != null or load.ptr_addrspace != null) return error.UnsupportedComplexX87;
                        const ptrs = [_]ir.Value{ load.ptr, try s.imaginaryAddress(b, load.ptr) };
                        for (ptrs, s.sources.get(inst.result.?).?.lanes) |ptr, lane_value| {
                            var lane_load = load;
                            lane_load.ty = .x86_fp80;
                            lane_load.ptr = ptr;
                            if (lane_load.attrs.@"align") |alignment| lane_load.attrs.@"align" = @min(alignment, 16);
                            try b.instructions.append(s.a, .{ .result = lane_value.named, .kind = .{ .load = lane_load } });
                        }
                        continue;
                    },
                    .store => |store| if (isPair(store.ty)) {
                        if (store.attrs.isBarrier() or store.attrs.syncscope != null or store.ty_addrspace != null or store.ptr_addrspace != null) return error.UnsupportedComplexX87;
                        const ptrs = [_]ir.Value{ store.ptr, try s.imaginaryAddress(b, store.ptr) };
                        for (ptrs, 0..) |ptr, i| {
                            var lane_store = store;
                            lane_store.ty = .x86_fp80;
                            lane_store.ptr = ptr;
                            lane_store.value = try s.lane(store.value, @intCast(i));
                            if (lane_store.attrs.@"align") |alignment| lane_store.attrs.@"align" = @min(alignment, 16);
                            try b.instructions.append(s.a, .{ .result = null, .kind = .{ .store = lane_store } });
                        }
                        continue;
                    },
                    .extractvalue => |v| if (isPair(v.aggregate_ty)) {
                        if (v.result_ty != .x86_fp80) return error.UnsupportedComplexX87;
                        try b.instructions.append(s.a, .{ .result = inst.result, .metadata = inst.metadata, .kind = .{ .freeze = .{ .ty = .x86_fp80, .value = try s.lane(v.aggregate, try index(v.indices)) } } });
                        continue;
                    },
                    .insertvalue => |v| if (isPair(v.aggregate_ty)) continue,
                    .call => |call| if (isPair(call.ret_ty)) {
                        if (!cConvention(call.calling_conv) or !ordinaryReturn(call.ret_attrs) or call.operand_bundle != null or call.inline_asm != null) return error.UnsupportedComplexX87;
                        if (call.tail_kind) |tail| if (!std.mem.eql(u8, tail, "tail") and !std.mem.eql(u8, tail, "notail")) return error.UnsupportedComplexX87;
                        var copy = inst;
                        copy.result = null;
                        copy.kind.call.ret_ty = .void;
                        copy.kind.call.ret_attrs = null;
                        copy.kind.call.tail_kind = null;
                        copy.kind.call.complex_x87_action = .call_pair;
                        if (call.callee_function_ty != null and !@import("../sysv_abi.zig").isSupportedScalarVariadicCall(copy.kind.call)) return error.UnsupportedComplexX87;
                        try b.instructions.append(s.a, copy);
                        const lanes: Lanes = if (inst.result) |name| s.sources.get(name).?.lanes else .{ try s.fresh(), try s.fresh() };
                        // Discarded calls must pop both architectural results too.
                        for (lanes) |v| try s.appendLaneOp(b, null, v.named);
                        continue;
                    },
                    .phi => |v| if (isPair(v.ty)) {
                        for (0..2) |i| {
                            var p = v;
                            p.ty = .x86_fp80;
                            p.incoming = try v.incoming.clone(s.a);
                            for (p.incoming.items) |*item| item.value = try s.lane(item.value, @intCast(i));
                            try b.instructions.append(s.a, .{ .result = s.sources.get(inst.result.?).?.lanes[i].named, .kind = .{ .phi = p }, .metadata = inst.metadata });
                        }
                        continue;
                    },
                    .select => |v| if (isPair(v.ty)) {
                        for (0..2) |i| {
                            var sel = v;
                            sel.ty = .x86_fp80;
                            sel.true_value = try s.lane(v.true_value, @intCast(i));
                            sel.false_value = try s.lane(v.false_value, @intCast(i));
                            try b.instructions.append(s.a, .{ .result = s.sources.get(inst.result.?).?.lanes[i].named, .kind = .{ .select = sel }, .metadata = inst.metadata });
                        }
                        continue;
                    },
                    .freeze => |v| if (isPair(v.ty)) {
                        for (0..2) |i| try b.instructions.append(s.a, .{ .result = s.sources.get(inst.result.?).?.lanes[i].named, .kind = .{ .freeze = .{ .ty = .x86_fp80, .value = try s.lane(v.value, @intCast(i)) } }, .metadata = inst.metadata });
                        continue;
                    },
                    else => {},
                }
                // Unknown aggregate consumers cannot receive the scalar view.
                var seen = false;
                _ = ir.operands.instruction(&inst, PairUse{ .seen = &seen }) catch unreachable;
                if (seen) return error.UnsupportedComplexX87;
                try b.instructions.append(s.a, inst);
            }
            if (b.terminator) |*term| if (term.* == .ret and isPair(term.ret.ty)) {
                const v = term.ret.value orelse return error.UnsupportedComplexX87;
                try s.appendLaneOp(b, try s.lane(v, 1), null);
                try s.appendLaneOp(b, try s.lane(v, 0), null);
                term.ret = .{ .ty = .void, .value = null };
            };
        }
        return f;
    }
};

const PairUse = struct {
    pub const Error = error{};
    seen: *bool,
    pub fn visit(v: PairUse, _: *const ir.Value, ty: ir.Type) Error!void {
        if (isPair(ty)) v.seen.* = true;
    }
};

pub fn legalize(a: std.mem.Allocator, f: ir.Function, ctx: ?*const machine.ReadOnlyModuleContext) !?ir.Function {
    if (!isPair(f.ret_ty)) outer: {
        for (f.blocks.items) |b| for (b.instructions.items) |inst| if (!inst.removed and inst.kind == .call and isPair(inst.kind.call.ret_ty)) break :outer;
        return null;
    }
    if (!@import("../symbol_address.zig").supportsLayout(if (ctx) |c| c.target_datalayout else null)) return null;
    var s: Split = .{ .a = a, .fun = f };
    defer s.names.deinit(a);
    defer s.sources.deinit(a);
    return s.run() catch |err| switch (err) {
        error.UnsupportedComplexX87 => null,
        else => return err,
    };
}

pub fn transfer(selector: *state.ComposedBlockSelector, result: ?[]const u8, call: ir.CallInst) !?diag {
    const i128_ty: ir.Type = .{ .int = 128 };
    if (call.complex_x87_action == .push) {
        if (result != null or call.args.items.len != 1 or !call.args.items[0].ty.eql(i128_ty)) return .{ .no_emitter = "complex-x87-push-shape" };
        const h = try state.ensurePairSpill(selector, call.args.items[0].value);
        try state.clobberAccumulator(selector);
        try state.clobberArgReg(selector, .rdx);
        try selector.machine.instructions.append(selector.allocator, .{ .reload_rsp_rax = h.lo });
        try selector.machine.instructions.append(selector.allocator, .{ .reload_arg64_rsp = .{ .reg = .rdx, .frame_index = h.hi } });
        try state.emitEflagsInstruction(selector, .i80_rax_rdx_st0, .clobber);
    } else {
        const name = result orelse return .{ .no_emitter = "complex-x87-pop-shape" };
        if (call.args.items.len != 0 or !call.ret_ty.eql(i128_ty)) return .{ .no_emitter = "complex-x87-pop-shape" };
        const h = state.allocatePairSpillSlots(selector, name) orelse return .{ .no_spill_envelope = "complex-x87-spill" };
        try state.clobberAccumulator(selector);
        try state.clobberArgReg(selector, .rdx);
        try state.emitEflagsInstruction(selector, .x87_st0_i80_rax_rdx, .preserve);
        try selector.machine.instructions.append(selector.allocator, .{ .spill_rax_rsp = h.lo });
        try selector.machine.instructions.append(selector.allocator, .{ .spill_arg64_rsp = .{ .reg = .rdx, .frame_index = h.hi } });
        try state.bindResultLoc(selector, name, .{ .spill128 = h });
    }
    return null;
}
