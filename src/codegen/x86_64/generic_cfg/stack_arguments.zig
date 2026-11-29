//! Shared LLVM x86-64 integer locations. i128 stays whole and 16-byte aligned;
//! other wide integers use independent words and can split register/stack.
//! SSE and indirect stack-pair envelopes stay separate.
const std = @import("std");
const ir = @import("../../../ir.zig");
const sysv = @import("../sysv_abi.zig");

// The pinned behavior corpus needs forty direct arguments. Retain a bounded
// 64-entry layout: at most128 integer words/1024 incoming or outgoing bytes.
// Indirect calls retain their independent sixteen-argument envelope.
pub const max_arguments = 64;
pub const max_indirect_arguments = 16;
pub const max_stack_words = max_arguments * 2;

pub const Location = union(enum) {
    sse: usize,
    register: usize,
    pair: usize,
    stack: usize,
    split: struct { register: usize, stack: usize },
};
pub const Layout = struct {
    locations: [max_arguments]Location = undefined,
    count: usize = 0,
    stack_words: usize = 0,
};

pub fn nativeCC(cc: ?[]const u8) bool {
    return cc == null or std.mem.eql(u8, cc.?, "ccc");
}

/// Whole-word byval payloads occupy the caller's outgoing stack area; the
/// formal pointer denotes this private copy. Admit native flat record/array
/// layouts whose object extent we can copy without reading past its end.
pub fn byvalWords(ty: ir.Type, attrs: ?[]const u8, context: ?*const @import("../machine.zig").ReadOnlyModuleContext) ?usize {
    if (ty != .ptr) return null;
    var text = attrs orelse return null;
    if (std.mem.startsWith(u8, text, "noundef ")) text = std.mem.trimStart(u8, text["noundef ".len..], " \t");
    if (!std.mem.startsWith(u8, text, "byval(")) return null;
    const end = std.mem.indexOfScalar(u8, text, ')') orelse return null;
    const payload = std.mem.trim(u8, text["byval(".len..end], " \t");
    if (payload.len < 2 or (payload[0] != '{' and payload[0] != '[') or std.mem.indexOfAny(u8, payload, "<%") != null) return null;
    const rest = std.mem.trim(u8, text[end + 1 ..], " \t");
    if (rest.len != 0) {
        if (!std.mem.startsWith(u8, rest, "align ")) return null;
        const alignment = std.fmt.parseUnsigned(u32, std.mem.trim(u8, rest["align ".len..], " \t"), 10) catch return null;
        if (alignment == 0 or alignment > 8 or !std.math.isPowerOfTwo(alignment)) return null;
    }
    const payload_ty: ir.Type = .{ .aggregate = payload };
    const storage = @import("storage_layout.zig");
    const layout = storage.query(null, payload_ty) orelse return null;
    if (layout.alignment > 8 or layout.bytes == 0 or layout.bytes % 8 != 0 or layout.bytes / 8 > max_stack_words) return null;
    if (context != null and !std.meta.eql(layout, storage.query(context, payload_ty) orelse return null)) return null;
    return layout.bytes / 8;
}

pub fn scalar(ty: ir.Type) bool {
    return ty == .ptr or ty.eql(.{ .int = 32 }) or ty.eql(.{ .int = 64 });
}

fn words(ty: ir.Type) ?usize {
    if (ty == .ptr) return 1;
    if (ty != .int or ty.int == 0 or ty.int > 128) return null;
    return if (ty.int <= 64) 1 else 2;
}

/// Consumers still validate types and attributes. A physical layout does not
/// itself legalize a scalar width or an unsupported call envelope.
fn integerLayout(items: anytype, variadic_call: bool) ?Layout {
    if (items.len > max_arguments) return null;
    var result: Layout = .{ .count = items.len };
    var next_register: usize = 0;
    var next_sse: usize = 0;
    for (items, 0..) |item, index| {
        if (byvalWords(item.ty, item.attrs, null)) |count| {
            result.locations[index] = .{ .stack = result.stack_words };
            result.stack_words += count;
            continue;
        }
        if (sysv.isScalarSseAbiType(item.ty) or sysv.isVector128AbiType(item.ty)) {
            if (item.abi_x87_memory) return null;
            if (next_sse >= 8) {
                if (!variadic_call or (item.ty != .float and item.ty != .double)) return null;
                result.locations[index] = .{ .stack = result.stack_words };
                result.stack_words += 1;
                continue;
            }
            result.locations[index] = .{ .sse = next_sse };
            next_sse += 1;
            continue;
        }
        const width = words(item.ty) orelse return null;
        if (item.abi_x87_memory) {
            if (!item.ty.eql(.{ .int = 80 }) and !item.ty.eql(.{ .int = 128 })) return null;
            result.stack_words = std.mem.alignForward(usize, result.stack_words, 2);
            result.locations[index] = .{ .stack = result.stack_words };
            result.stack_words += 2;
            continue;
        }
        const split_words = width == 2 and (item.ty.int != 128 or item.abi_split_integer);
        if (next_register + width <= 6) {
            result.locations[index] = if (width == 1) .{ .register = next_register } else .{ .pair = next_register };
            next_register += width;
        } else if (split_words and next_register == 5) {
            result.locations[index] = .{ .split = .{ .register = next_register, .stack = result.stack_words } };
            next_register += 1;
            result.stack_words += 1;
        } else {
            result.stack_words = std.mem.alignForward(usize, result.stack_words, if (split_words) 1 else width);
            result.locations[index] = .{ .stack = result.stack_words };
            result.stack_words += width;
        }
    }
    return if (result.stack_words <= max_stack_words) result else null;
}

pub fn parameters(function: ir.Function) ?Layout {
    return integerLayout(function.params.items, false);
}

pub fn callLayout(call: ir.CallInst) ?Layout {
    if (call.callee_value != null) {
        if (call.args.items.len > max_indirect_arguments) return null;
        if (sysv.isUnprototypedIndirectCall(call) and sysv.isSupportedScalarVariadicCall(call))
            return integerLayout(call.args.items, true);
        var register_words: usize = 0;
        var all_scalar = true;
        for (call.args.items) |arg| {
            if (arg.abi_x87_memory) return null;
            register_words += words(arg.ty) orelse return null;
            all_scalar = all_scalar and scalar(arg.ty);
        }
        // Keep the closed indirect scalar-stack and register-pair bounds.
        if (!all_scalar and register_words > 6) return null;
    }
    return integerLayout(call.args.items, sysv.isSupportedScalarVariadicCall(call));
}

pub fn callCount(call: ir.CallInst) ?usize {
    const layout = callLayout(call) orelse return null;
    return if (layout.stack_words == 0) null else layout.stack_words;
}

pub fn hasParameters(function: ir.Function) bool {
    const layout = parameters(function) orelse return false;
    return layout.stack_words != 0;
}

test "integer stack ABI keeps a whole pair on stack and reuses the last register" {
    var args: [7]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    args[5].ty = .{ .int = 128 };
    var call: ir.CallInst = .{ .callee = "callee", .ret_ty = .void, .args = .fromOwnedSlice(&args) };
    const layout = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 0), layout.locations[5].stack);
    try std.testing.expectEqual(@as(usize, 5), layout.locations[6].register);
    try std.testing.expectEqual(@as(usize, 2), layout.stack_words);
    call.callee_value = .{ .named = "target" };
    try std.testing.expect(callLayout(call) == null);
}

test "integer stack ABI aligns pairs after scalar stack slots and retains indirect limits" {
    var args: [9]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    args[7].ty = .{ .int = 128 };
    var call: ir.CallInst = .{ .callee = "callee", .ret_ty = .void, .args = .fromOwnedSlice(&args) };
    const layout = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 0), layout.locations[6].stack);
    try std.testing.expectEqual(@as(usize, 2), layout.locations[7].stack);
    try std.testing.expectEqual(@as(usize, 4), layout.locations[8].stack);
    try std.testing.expectEqual(@as(usize, 5), layout.stack_words);
    var many: [65]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    call.args = .fromOwnedSlice(many[0..32]);
    try std.testing.expectEqual(@as(usize, 26), callLayout(call).?.stack_words);
    call.callee_value = .{ .named = "target" };
    try std.testing.expect(callLayout(call) == null);
    call.args.items = many[0..16];
    try std.testing.expectEqual(@as(usize, 10), callLayout(call).?.stack_words);
    call.callee_value = null;
    call.args.items = many[0..64];
    try std.testing.expectEqual(@as(usize, 58), callLayout(call).?.stack_words);
    for (&many) |*arg| arg.ty = .{ .int = 128 };
    const pairs = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 122), pairs.stack_words);
    try std.testing.expectEqual(@as(usize, 120), pairs.locations[63].stack);
    call.args.items = &many;
    try std.testing.expect(callLayout(call) == null);
}

test "integer stack ABI retains the source width's independent word locations" {
    var args: [7]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    args[5].ty = .{ .int = 65 };
    var call: ir.CallInst = .{ .callee = "callee", .ret_ty = .void, .args = .fromOwnedSlice(&args) };
    const original = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 5), original.locations[5].split.register);
    try std.testing.expectEqual(@as(usize, 0), original.locations[5].split.stack);
    try std.testing.expectEqual(@as(usize, 1), original.locations[6].stack);
    try std.testing.expectEqual(@as(usize, 2), original.stack_words);
    args[5].ty = .{ .int = 128 };
    args[5].abi_split_integer = true;
    const carrier = callLayout(call).?;
    try std.testing.expectEqual(original.count, carrier.count);
    try std.testing.expectEqual(original.stack_words, carrier.stack_words);
    try std.testing.expectEqualDeep(original.locations[0..args.len], carrier.locations[0..args.len]);
    call.callee_value = .{ .named = "target" };
    try std.testing.expect(callLayout(call) == null);

    var padding: [9]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    padding[7].ty = .{ .int = 80 };
    call.callee_value = null;
    call.args = .fromOwnedSlice(&padding);
    const unaligned = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 1), unaligned.locations[7].stack);
    try std.testing.expectEqual(@as(usize, 3), unaligned.locations[8].stack);
    try std.testing.expectEqual(@as(usize, 4), unaligned.stack_words);
}

test "byval records occupy caller-owned stack words and preserve following GP registers" {
    var args: [9]ir.CallArg = @splat(.{ .ty = .{ .int = 64 }, .value = .{ .int = 0 } });
    args[1] = .{ .ty = .ptr, .value = .{ .named = "large" }, .attrs = "byval({ i64, i64, i64 }) align 8" };
    args[8] = .{ .ty = .ptr, .value = .{ .named = "mixed" }, .attrs = "noundef byval({ i64, double })" };
    const call: ir.CallInst = .{ .callee = "test", .ret_ty = .void, .args = .fromOwnedSlice(&args) };
    const layout = callLayout(call).?;
    try std.testing.expectEqual(@as(usize, 0), layout.locations[1].stack);
    try std.testing.expectEqual(@as(usize, 1), layout.locations[2].register);
    try std.testing.expectEqual(@as(usize, 3), layout.locations[7].stack);
    try std.testing.expectEqual(@as(usize, 4), layout.locations[8].stack);
    try std.testing.expectEqual(@as(usize, 6), layout.stack_words);
    for ([_][]const u8{ "byval({ i32 })", "byval({ i64 }) align 16", "byval({ i64 }) inreg", "byval(<{ i64 }>)", "byval(%unknown)" }) |attrs|
        try std.testing.expect(byvalWords(.ptr, attrs, null) == null);
}
