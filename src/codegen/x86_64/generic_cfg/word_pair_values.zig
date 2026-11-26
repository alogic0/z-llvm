//! Split flat two-word integer/pointer SSA values. The public ABI still uses
//! RAX/RDX; only the private selector view uses the equivalent i128 carrier.
const std = @import("std");
const ir = @import("../../../ir.zig");
const machine = @import("../machine.zig");
const pairs = @import("word_pair_memory.zig");
const helpers = @import("composed_helpers.zig");
const uses = @import("stage2_planning.zig");
const syntax = @import("../../../ir/parser_syntax.zig");
const parser = @import("../../../ir/parser_types_values.zig");
const sysv = @import("../sysv_abi.zig");

const word: ir.Type = .{ .int = 64 };
const wide: ir.Type = .{ .int = 128 };
const Names = std.StringHashMap([2][]const u8);

fn fields(ty: ir.Type) ?[2]ir.Type {
    if (ty != .aggregate) return null;
    if (pairs.spelling(ty.aggregate, "{ptr,i64}")) return .{ .ptr, word };
    if (pairs.spelling(ty.aggregate, "{i64,ptr}")) return .{ word, .ptr };
    if (pairs.spelling(ty.aggregate, "{ptr,ptr}")) return .{ .ptr, .ptr };
    if (pairs.spelling(ty.aggregate, "{i64,i64}")) return .{ word, word };
    return null;
}

fn index(text: []const u8) ?usize {
    if (std.mem.eql(u8, text, "0")) return 0;
    if (std.mem.eql(u8, text, "1")) return 1;
    return null;
}

fn definition(function: ir.Function, name: []const u8) ?ir.Instruction {
    for (function.blocks.items) |block| for (block.instructions.items) |inst| {
        if (!inst.removed and inst.result != null and ir.identifiers.eql(inst.result.?, name)) return inst;
    };
    return null;
}

fn temporary(allocator: std.mem.Allocator, function: ir.Function, serial: *usize) ![]const u8 {
    while (true) {
        const name = try std.fmt.allocPrint(allocator, "__zllvm_pair_value_{d}", .{serial.*});
        serial.* += 1;
        var collision = definition(function, name) != null;
        for (function.params.items) |param| if (ir.identifiers.eql(param.name, name)) {
            collision = true;
        };
        for (function.blocks.items) |block| if (ir.identifiers.eql(block.name, name)) {
            collision = true;
        };
        if (!collision) return name;
    }
}

fn leaf(function: ir.Function, names: Names, value: ir.Value, ty: ir.Type, field: usize, depth: u8) ?ir.Value {
    if (depth >= 64) return null;
    if (value == .undef or value == .poison) return value;
    if (value == .zero_initializer) return if (fields(ty).?[field] == .ptr) .null_value else .{ .int = 0 };
    if (value == .constant_expr) {
        const text = std.mem.trim(u8, value.constant_expr, " \t");
        if (text.len < 2 or text[0] != '{' or text[text.len - 1] != '}') return null;
        const body = text[1 .. text.len - 1];
        const comma = syntax.findTopLevelComma(body) orelse return null;
        if (syntax.findTopLevelComma(body[comma + 1 ..]) != null) return null;
        const first = parser.parseTypedValue(std.mem.trim(u8, body[0..comma], " \t")) catch return null;
        const second = parser.parseTypedValue(std.mem.trim(u8, body[comma + 1 ..], " \t")) catch return null;
        const types = fields(ty).?;
        if (!first.ty.eql(types[0]) or !second.ty.eql(types[1])) return null;
        return if (field == 0) first.value else second.value;
    }
    if (value != .named) return null;
    if (names.get(value.named)) |parts| return .{ .named = parts[field] };
    const inst = definition(function, value.named) orelse return null;
    if (inst.kind != .insertvalue or !inst.kind.insertvalue.aggregate_ty.eql(ty)) return null;
    const insert = inst.kind.insertvalue;
    const which = index(insert.indices) orelse return null;
    if (!insert.value_ty.eql(fields(ty).?[which])) return null;
    if (which == field) return insert.value;
    return leaf(function, names, insert.aggregate, ty, field, depth + 1);
}

fn cast(allocator: std.mem.Allocator, function: ir.Function, block: *ir.BasicBlock, serial: *usize, op: ir.CastOp, from: ir.Type, value: ir.Value, to: ir.Type, result: ?[]const u8) !ir.Value {
    const name = result orelse try temporary(allocator, function, serial);
    try block.instructions.append(allocator, .{ .result = name, .kind = .{ .cast = .{ .op = op, .from_ty = from, .value = value, .to_ty = to } } });
    return .{ .named = name };
}

fn binary(allocator: std.mem.Allocator, function: ir.Function, block: *ir.BasicBlock, serial: *usize, op: ir.BinaryOp, ty: ir.Type, lhs: ir.Value, rhs: ir.Value, result: ?[]const u8) !ir.Value {
    const name = result orelse try temporary(allocator, function, serial);
    try block.instructions.append(allocator, .{ .result = name, .kind = .{ .binary = .{ .op = op, .ty = ty, .lhs = lhs, .rhs = rhs } } });
    return .{ .named = name };
}

fn address(allocator: std.mem.Allocator, function: ir.Function, block: *ir.BasicBlock, serial: *usize, ptr: ir.Value, offset: usize, result: ?[]const u8) !ir.Value {
    const name = result orelse try temporary(allocator, function, serial);
    var indices: std.ArrayList(ir.GepIndex) = .empty;
    try indices.append(allocator, .{ .ty = word, .value = .{ .int = @intCast(offset) } });
    try block.instructions.append(allocator, .{ .result = name, .kind = .{ .gep = .{ .source_ty = .{ .int = 8 }, .ptr = ptr, .indices = indices } } });
    return .{ .named = name };
}

fn memory(attrs: ir.MemoryAttrs, ty_space: ?[]const u8, ptr_space: ?[]const u8) bool {
    return !attrs.isBarrier() and attrs.syncscope == null and ty_space == null and ptr_space == null;
}

fn concreteField(ty: ir.Type, value: ir.Value) ir.Value {
    return switch (value) {
        .undef, .poison, .zero_initializer => if (ty == .ptr) .null_value else .{ .int = 0 },
        else => value,
    };
}

fn freezeOperand(allocator: std.mem.Allocator, function: ir.Function, block: *ir.BasicBlock, serial: *usize, ty: ir.Type, original: ir.Value) !ir.Value {
    const value = concreteField(ty, original);
    if (ty == .ptr) {
        if (value == .null_value) {
            const zero = try binary(allocator, function, block, serial, .add, word, .{ .int = 0 }, .{ .int = 0 }, null);
            return cast(allocator, function, block, serial, .inttoptr, word, zero, .ptr, null);
        }
        if (value != .named or std.mem.startsWith(u8, value.named, "@"))
            return address(allocator, function, block, serial, value, 0, null);
    } else if (value != .named) return binary(allocator, function, block, serial, .add, word, value, .{ .int = 0 }, null);
    return value;
}

// The operand traversal and the pair map both use raw spellings. Keep the
// instruction-specific decoded-identity and type checks after that lookup.
const PairUseCheck = struct {
    values: *const std.StringHashMap(ir.Type),
    site: union(enum) {
        instruction: *const ir.Instruction,
        terminator: *const ir.Terminator,
    },
    returning: bool,

    pub fn put(check: PairUseCheck, name: []const u8, _: void) error{UnsupportedPairUse}!void {
        const ty = check.values.get(name) orelse return;
        const valid = switch (check.site) {
            .instruction => |inst| switch (inst.kind) {
                .insertvalue => |insert| check.values.contains(inst.result orelse return error.UnsupportedPairUse) and
                    insert.aggregate == .named and ir.identifiers.eql(insert.aggregate.named, name),
                .extractvalue => |extract| extract.aggregate_ty.eql(ty) and index(extract.indices) != null,
                .phi => |phi| phi.ty.eql(ty),
                .select => |select| select.ty.eql(ty),
                .freeze => |freeze| freeze.ty.eql(ty),
                .store => |store| store.ty.eql(ty) and store.value == .named and
                    ir.identifiers.eql(store.value.named, name) and
                    !(store.ptr == .named and ir.identifiers.eql(store.ptr.named, name)) and
                    memory(store.attrs, store.ty_addrspace, store.ptr_addrspace),
                else => false,
            },
            .terminator => |term| term.* == .ret and term.ret.ty.eql(ty) and check.returning,
        };
        if (!valid) return error.UnsupportedPairUse;
    }
};

fn validPairUses(function: ir.Function, values: *const std.StringHashMap(ir.Type), returning: bool) bool {
    if (values.count() == 0) return true;
    const exemptions = uses.NameSet.init(values.allocator);
    for (function.blocks.items) |*block| {
        for (block.instructions.items) |*inst| {
            if (inst.removed) continue;
            const check: PairUseCheck = .{ .values = values, .site = .{ .instruction = inst }, .returning = returning };
            uses.collectInstructionNamedUses(check, inst.*, exemptions) catch return false;
        }
        if (block.terminator) |*term| {
            const check: PairUseCheck = .{ .values = values, .site = .{ .terminator = term }, .returning = returning };
            uses.collectTerminatorNamedUses(check, term.*, exemptions) catch return false;
        }
    }
    return true;
}

pub fn legalize(allocator: std.mem.Allocator, function: ir.Function, context: ?*const machine.ReadOnlyModuleContext) !?ir.Function {
    if (!pairs.supportsLayout(context) or !helpers.isDefaultOrFastcc(function.calling_conv)) return null;
    for (function.params.items) |param| if (fields(param.ty) != null) return null;
    const returning = fields(function.ret_ty) != null;
    if (returning and function.ret_attrs != null) return null;
    var values = std.StringHashMap(ir.Type).init(allocator);
    var names = Names.init(allocator);
    var serial: usize = 0;
    var extracts = false;
    var stores = false;
    for (function.blocks.items) |block| for (block.instructions.items) |inst| {
        if (inst.removed) continue;
        if (inst.kind == .extractvalue and fields(inst.kind.extractvalue.aggregate_ty) != null) extracts = true;
        if (inst.kind == .store and fields(inst.kind.store.ty) != null) stores = true;
        const ty = inst.resultType() orelse continue;
        if (fields(ty) == null) continue;
        const name = inst.result orelse return null;
        switch (inst.kind) {
            .load => |load| if (!memory(load.attrs, load.ty_addrspace, load.ptr_addrspace)) return null,
            .call => |call| {
                const division = @import("../inline_asm.zig").unsignedDivide(call);
                if ((!division and call.inline_asm != null) or call.raw_args != null or call.operand_bundle != null or
                    call.callee_function_ty != null or call.ret_attrs != null or !helpers.isDefaultOrFastcc(call.calling_conv) or
                    std.mem.startsWith(u8, call.callee, "llvm.")) return null;
                if (call.callee_value) |callee| if (callee != .named or callee.named.len == 0 or callee.named[0] == '@') return null;
                if (!division) sysv.rejectUnsupportedCallEnvelope(call) catch return null;
            },
            .phi, .select, .freeze => {},
            .insertvalue => |insert| {
                const which = index(insert.indices) orelse return null;
                if (!insert.value_ty.eql(fields(ty).?[which])) return null;
            },
            else => return null,
        }
        try values.put(name, ty);
        if (inst.kind != .insertvalue) try names.put(name, .{ try temporary(allocator, function, &serial), try temporary(allocator, function, &serial) });
    };
    if (values.count() == 0 and !returning and !extracts and !stores) return null;
    if (!validPairUses(function, &values, returning)) return null;
    var result = function;
    result.blocks = .empty;
    if (returning) result.ret_ty = wide;
    for (function.blocks.items) |original| {
        var block = original;
        block.instructions = .empty;
        for (original.instructions.items) |inst| {
            if (!inst.removed) switch (inst.kind) {
                .insertvalue => if (inst.result != null and values.contains(inst.result.?)) continue,
                .load => |load| if (fields(load.ty)) |types| {
                    for (types, 0..) |ty, part| {
                        var copy = inst;
                        copy.result = names.get(inst.result.?).?[part];
                        copy.kind.load.ty = ty;
                        copy.kind.load.ptr = try address(allocator, function, &block, &serial, load.ptr, part * 8, null);
                        if (copy.kind.load.attrs.@"align") |alignment| copy.kind.load.attrs.@"align" = @min(alignment, 8);
                        try block.instructions.append(allocator, copy);
                    }
                    continue;
                },
                .store => |store| if (fields(store.ty)) |types| {
                    if (!memory(store.attrs, store.ty_addrspace, store.ptr_addrspace)) return null;
                    for (types, 0..) |ty, part| {
                        var copy = inst;
                        copy.kind.store.ty = ty;
                        copy.kind.store.value = leaf(function, names, store.value, store.ty, part, 0) orelse return null;
                        copy.kind.store.ptr = try address(allocator, function, &block, &serial, store.ptr, part * 8, null);
                        if (copy.kind.store.attrs.@"align") |alignment| copy.kind.store.attrs.@"align" = @min(alignment, 8);
                        try block.instructions.append(allocator, copy);
                    }
                    continue;
                },
                .extractvalue => |extract| if (fields(extract.aggregate_ty)) |types| {
                    const part = index(extract.indices) orelse return null;
                    const field = leaf(function, names, extract.aggregate, extract.aggregate_ty, part, 0) orelse return null;
                    const value = concreteField(types[part], field);
                    if (types[part] == .ptr) {
                        if (value == .null_value) {
                            _ = try cast(allocator, function, &block, &serial, .inttoptr, word, .{ .int = 0 }, .ptr, inst.result);
                        } else _ = try address(allocator, function, &block, &serial, value, 0, inst.result);
                    } else _ = try binary(allocator, function, &block, &serial, .add, word, value, .{ .int = 0 }, inst.result);
                    continue;
                },
                .phi => |phi| if (fields(phi.ty)) |types| {
                    for (types, 0..) |ty, part| {
                        var copy = inst;
                        copy.result = names.get(inst.result.?).?[part];
                        copy.kind.phi.ty = ty;
                        copy.kind.phi.incoming = try phi.incoming.clone(allocator);
                        for (copy.kind.phi.incoming.items) |*incoming|
                            incoming.value = leaf(function, names, incoming.value, phi.ty, part, 0) orelse return null;
                        try block.instructions.append(allocator, copy);
                    }
                    continue;
                },
                .select => |select| if (fields(select.ty)) |types| {
                    for (types, 0..) |ty, part| {
                        var copy = inst;
                        copy.result = names.get(inst.result.?).?[part];
                        copy.kind.select.ty = ty;
                        copy.kind.select.true_value = leaf(function, names, select.true_value, select.ty, part, 0) orelse return null;
                        copy.kind.select.false_value = leaf(function, names, select.false_value, select.ty, part, 0) orelse return null;
                        try block.instructions.append(allocator, copy);
                    }
                    continue;
                },
                .freeze => |freeze| if (fields(freeze.ty)) |types| {
                    // Each field is an independent LLVM scalar value. Freeze it
                    // once, then share that SSA definition across every use.
                    // This retains all defined bits and a stable choice for
                    // each undefined/poison field, including pointer fields.
                    for (types, 0..) |ty, part| {
                        var copy = inst;
                        copy.result = names.get(inst.result.?).?[part];
                        copy.kind.freeze.ty = ty;
                        const source = leaf(function, names, freeze.value, freeze.ty, part, 0) orelse return null;
                        copy.kind.freeze.value = try freezeOperand(allocator, function, &block, &serial, ty, source);
                        copy.metadata = null;
                        try block.instructions.append(allocator, copy);
                    }
                    continue;
                },
                .call => |call| if (fields(call.ret_ty)) |types| {
                    var copy = inst;
                    copy.kind.call.ret_ty = wide;
                    copy.result = try temporary(allocator, function, &serial);
                    try block.instructions.append(allocator, copy);
                    for (types, 0..) |ty, part| {
                        const value: ir.Value = .{ .named = copy.result.? };
                        const limb = if (part == 0) value else try binary(allocator, function, &block, &serial, .lshr, wide, value, .{ .int = 64 }, null);
                        const name = names.get(inst.result.?).?[part];
                        const scalar = try cast(allocator, function, &block, &serial, .trunc, wide, limb, word, if (ty == .ptr) null else name);
                        if (ty == .ptr) _ = try cast(allocator, function, &block, &serial, .inttoptr, word, scalar, .ptr, name);
                    }
                    continue;
                },
                else => {},
            };
            try block.instructions.append(allocator, inst);
        }
        if (returning) if (block.terminator) |*term| if (term.* == .ret) {
            const value = term.ret.value orelse return null;
            var limbs: [2]ir.Value = undefined;
            for (fields(function.ret_ty).?, 0..) |ty, part| {
                var scalar = leaf(function, names, value, function.ret_ty, part, 0) orelse return null;
                if (ty == .ptr) scalar = try cast(allocator, function, &block, &serial, .ptrtoint, .ptr, scalar, word, null);
                limbs[part] = try cast(allocator, function, &block, &serial, .zext, word, scalar, wide, null);
            }
            limbs[1] = try binary(allocator, function, &block, &serial, .shl, wide, limbs[1], .{ .int = 64 }, null);
            term.ret.value = try binary(allocator, function, &block, &serial, .@"or", wide, limbs[0], limbs[1], null);
            term.ret.ty = wide;
        };
        try result.blocks.append(allocator, block);
    }
    return result;
}

test "word pair validation checks mixed raw names during one operand traversal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pair: ir.Type = .{ .aggregate = "{i64,i64}" };
    const other: ir.Type = .{ .aggregate = "{ptr,i64}" };
    const x: ir.Value = .{ .named = "x" };
    const quoted: ir.Value = .{ .named = "\"x\"" };
    var values = std.StringHashMap(ir.Type).init(a);
    try values.put("x", pair);
    var function = ir.Function.init("probe", pair);
    try function.blocks.append(a, ir.BasicBlock.init("entry"));
    const block = &function.blocks.items[0];
    try block.instructions.append(a, .{ .result = "picked", .kind = .{ .select = .{
        .ty = pair,
        .cond_ty = .{ .int = 1 },
        .cond = .{ .int = 1 },
        .true_value = x,
        .false_value = x,
    } } });
    block.terminator = .{ .ret = .{ .ty = pair, .value = x } };
    try std.testing.expect(validPairUses(function, &values, true));
    block.instructions.items[0].kind.select.false_value = quoted;
    try values.put("\"x\"", other);
    try std.testing.expect(!validPairUses(function, &values, true));
    try std.testing.expect(values.remove("\"x\""));
    try std.testing.expect(validPairUses(function, &values, true));
    try std.testing.expect(!validPairUses(function, &values, false));
    block.terminator.?.ret.ty = other;
    try std.testing.expect(!validPairUses(function, &values, true));
    block.terminator = .{ .br = .{ .target = "x" } };
    try std.testing.expect(validPairUses(function, &values, false));
    block.terminator = .{ .indirectbr = .{ .addr_ty = .ptr, .addr = x, .targets = .empty } };
    try std.testing.expect(!validPairUses(function, &values, false));
    block.terminator = null;

    const inst = &block.instructions.items[0];
    inst.kind = .{ .store = .{ .ty = pair, .value = x, .ptr = quoted } };
    // Even when the address is not a raw candidate, decoded aliasing forbids it.
    try std.testing.expect(!validPairUses(function, &values, false));
    inst.kind.store.ptr = .{ .named = "address" };
    try std.testing.expect(validPairUses(function, &values, false));
    inst.kind.store.attrs.is_volatile = true;
    try std.testing.expect(!validPairUses(function, &values, false));
    inst.kind = .{ .insertvalue = .{ .aggregate_ty = pair, .aggregate = x, .value_ty = word, .value = .{ .int = 0 }, .indices = "1" } };
    try std.testing.expect(!validPairUses(function, &values, false));
    try values.put("picked", pair);
    try std.testing.expect(validPairUses(function, &values, false));

    inst.kind = .{ .call = .{ .ret_ty = .void, .callee = "x", .callee_value = quoted, .args = .empty } };
    for ([_][]const u8{ "@global", "!metadata" }) |ignored| {
        try values.put(ignored, pair);
        try inst.kind.call.args.append(a, .{ .ty = .ptr, .value = .{ .named = ignored } });
    }
    try std.testing.expect(validPairUses(function, &values, false));
    inst.kind.call.callee_value = x;
    try std.testing.expect(!validPairUses(function, &values, false));
    inst.removed = true;
    try std.testing.expect(validPairUses(function, &values, false));
    inst.removed = false;
    inst.kind.call.callee = "llvm.dbg.value";
    try std.testing.expect(validPairUses(function, &values, false));

    inst.kind = .{ .phi = .{ .ty = other, .incoming = .empty } };
    try inst.kind.phi.incoming.append(a, .{ .value = x, .block = "entry" });
    try std.testing.expect(validPairUses(function, &values, false));
    var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    inst.kind = .{ .freeze = .{ .ty = pair, .value = x } };
    var borrowed = values;
    borrowed.allocator = failing.allocator();
    try std.testing.expect(validPairUses(function, &borrowed, false));
    try std.testing.expect(!failing.has_induced_failure);
}

test "word pair validation preserves PHI rewrite and unresolved incoming refusal" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define { i64, i64 } @probe(i1 %cond, ptr %addr) {
        \\entry:
        \\ %p = load { i64, i64 }, ptr %addr
        \\ br i1 %cond, label %left, label %right
        \\left:
        \\ br label %join
        \\right:
        \\ br label %join
        \\join:
        \\ %q = phi { i64, i64 } [ %p, %left ], [ %p, %right ]
        \\ ret { i64, i64 } %q
        \\}
    );
    defer module.deinit();
    try module.verify();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const function = module.functions.items[0];
    const result = (try legalize(arena.allocator(), function, null)) orelse return error.TestExpectedRewrite;
    try std.testing.expect(result.ret_ty.eql(wide));
    const join = result.blocks.items[3];
    for (join.instructions.items[0..2]) |inst| {
        try std.testing.expect(inst.kind == .phi and inst.kind.phi.ty.eql(word));
        try std.testing.expectEqual(@as(usize, 2), inst.kind.phi.incoming.items.len);
    }
    const phi = &function.blocks.items[3].instructions.items[0].kind.phi;
    try std.testing.expect(phi.ty == .aggregate);
    phi.incoming.items[1].value = .{ .named = "missing" };
    try std.testing.expect(try legalize(arena.allocator(), function, null) == null);
}

test "word pair validation allows pair emission with zero named definitions" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define { i64, i64 } @literal() {
        \\entry:
        \\ ret { i64, i64 } zeroinitializer
        \\}
    );
    defer module.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const function = module.functions.items[0];
    const result = (try legalize(arena.allocator(), function, null)) orelse return error.TestExpectedRewrite;
    try std.testing.expect(result.ret_ty.eql(wide));
    try std.testing.expectEqual(@as(usize, 0), function.blocks.items[0].instructions.items.len);
    try std.testing.expect(result.blocks.items[0].instructions.items.len > 0);
}
