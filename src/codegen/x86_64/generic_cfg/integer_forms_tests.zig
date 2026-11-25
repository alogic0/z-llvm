const std = @import("std");
const ir = @import("../../../ir.zig");
const forms = @import("integer_forms.zig");
const narrow = @import("narrow_abi.zig");
const machine = @import("../machine.zig");
const selector = @import("../generic_cfg_selector.zig");
const verify = @import("../verify.zig");
const encoding = @import("../../../mc/encoding.zig");

test "integer forms word truncations use the first matching definition by identity and width" {
    // This private input deliberately has duplicate definitions. Preserve the
    // original scan's first qualifying match, including in a later block.
    var module = try ir.Module.parse(std.testing.allocator,
        \\define i64 @words(i64 %a, i64 %b, i32 %c) {
        \\entry:
        \\  br label %defs
        \\uses:
        \\  %eight = zext i8 %alias to i64
        \\  %sixteen = zext i16 %"alias" to i64
        \\  %slot = zext i1 %01 to i64
        \\  %named = zext i63 %"1" to i64
        \\  %missing = zext i7 %alias to i64
        \\  %otherdest = zext i8 %alias to i32
        \\  %invalid = zext i8 %invalid to i64
        \\  ret i64 %eight
        \\defs:
        \\  %alias = trunc i64 %a to i8
        \\  %alias = trunc i32 %c to i8
        \\  %alias = trunc i64 3 to i8
        \\  %alias = trunc i64 %b to i16
        \\  %"ali\61s" = trunc i64 @first to i8
        \\  %alias = trunc i64 %a to i8
        \\  %"1" = trunc i64 %b to i1
        \\  %1 = trunc i64 %a to i1
        \\  %1 = trunc i64 %a to i63
        \\  %"1" = trunc i64 %b to i63
        \\  %invalid = trunc i64 %a to i8
        \\  br label %uses
        \\}
    );
    defer module.deinit();
    const input = module.functions.items[0];
    const uses = input.blocks.items[1].instructions.items;
    const defs = input.blocks.items[2].instructions.items;
    defs[0].removed = true;
    // Even byte-identical malformed spellings cannot prove identity.
    defs[defs.len - 1].result = "0bad";
    uses[uses.len - 1].kind.cast.value = .{ .named = "0bad" };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = (try forms.legalize(arena.allocator(), input)).?;
    const rewritten = result.blocks.items[1].instructions.items;
    try std.testing.expectEqual(uses.len, rewritten.len);
    const sources = [_][]const u8{ "@first", "b", "a", "b" };
    const masks = [_]i128{ 255, 65535, 1, std.math.maxInt(u63) };
    for (rewritten[0..sources.len], sources, masks) |inst, source, mask| {
        try std.testing.expect(inst.kind == .binary and inst.kind.binary.op == .@"and");
        try std.testing.expectEqualStrings(source, inst.kind.binary.lhs.named);
        try std.testing.expectEqual(mask, inst.kind.binary.rhs.int);
    }
    for (uses[sources.len..], rewritten[sources.len..]) |before, after| {
        try std.testing.expect(after.kind == .cast);
        try std.testing.expectEqualDeep(before.kind.cast, after.kind.cast);
    }
}

fn unchangedWordExtension(allocator: std.mem.Allocator, input: ir.Function) !void {
    try std.testing.expect(try forms.legalize(allocator, input) == null);
}

test "integer forms word truncation lookup allocates lazily and releases a growing index on misses and errors" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define i64 @miss(i64 %word, i8 %arg) {
        \\entry:
        \\  %a = trunc i64 %word to i8
        \\  %b = trunc i64 %word to i8
        \\  %c = trunc i64 %word to i8
        \\  %d = trunc i64 %word to i8
        \\  %e = trunc i64 %word to i8
        \\  %f = trunc i64 %word to i8
        \\  %g = trunc i64 %word to i8
        \\  %h = trunc i64 %word to i8
        \\  %extend = zext i8 %arg to i64
        \\  ret i64 %word
        \\}
    );
    defer module.deinit();
    try module.verify();
    const input = module.functions.items[0];
    const instructions = input.blocks.items[0].instructions.items;
    const query = &instructions[instructions.len - 1];
    query.removed = true;
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    try unchangedWordExtension(failing.allocator(), input);
    try std.testing.expect(!failing.has_induced_failure);

    query.removed = false;
    try std.testing.checkAllAllocationFailures(std.testing.allocator, unchangedWordExtension, .{input});
}

test "constant overflow and exactness facts remain closed when their inputs are poison" {
    for ([_][]const u8{
        "add nuw i64 18446744073709551615,1",
        "sub nuw i64 0,1",
        "mul nuw i64 9223372036854775808,2",
        "add nsw i64 9223372036854775807,1",
        "sub nsw i64 -9223372036854775808,1",
        "mul nsw i64 -9223372036854775808,-1",
        "mul nuw nsw i64 9223372036854775807,2",
        "udiv exact i64 7,3",
        "or disjoint i64 1,1",
    }) |expression| {
        const text = try std.fmt.allocPrint(std.testing.allocator, "define i64 @closed() {{\nentry:\n %r = {s}\n ret i64 %r\n}}\n", .{expression});
        defer std.testing.allocator.free(text);
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const original = module.functions.items[0];
        const flags = original.blocks.items[0].instructions.items[0].kind.binary.flags;
        try std.testing.expect((try forms.legalize(arena.allocator(), original)) == null);
        try std.testing.expectEqual(flags, original.blocks.items[0].instructions.items[0].kind.binary.flags);
        try module.verify();
    }
}

test "integer constant pairs preserve modular results flags and source definitions" {
    inline for (.{ 1, 3, 8, 17, 32, 64 }) |bits| {
        const U = @Int(.unsigned, bits);
        const S = @Int(.signed, bits);
        const mask: u64 = std.math.maxInt(U);
        for ([_][]const u8{ "add", "sub", "mul", "and", "or", "xor", "shl", "lshr", "ashr", "udiv", "urem" }, 0..) |op, kind| for (0..4) |sample| {
            const x: U = @truncate(([_]u64{ 0, 1, mask, @as(u64, 1) << (bits - 1) })[sample]);
            const rhs: u64 = if (kind >= 6 and kind <= 8) ([_]u64{ 0, if (bits > 1) 1 else 0, bits - 1, bits / 2 })[sample] else if (kind >= 9) ([_]u64{ 1, 1, mask, 1 })[sample] else ([_]u64{ mask, mask, 1, 1 })[sample];
            const y: U = @truncate(rhs);
            const expected: U = switch (kind) {
                0 => x +% y,
                1 => x -% y,
                2 => x *% y,
                3 => x & y,
                4 => x | y,
                5 => x ^ y,
                6 => x << @intCast(y),
                7 => x >> @intCast(y),
                8 => @bitCast(@as(S, @bitCast(x)) >> @intCast(y)),
                9 => x / y,
                10 => x % y,
                else => unreachable,
            };
            var formatting = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer formatting.deinit();
            const a = formatting.allocator();
            const source = try std.fmt.allocPrint(a, "define i64 @constant_pair(i64 %salt) {{\nentry:\n %value = {s} i{d} {d},{d}\n %wide = {s}\n %r = xor i64 %wide,%salt\n ret i64 %r\n}}\n", .{ op, bits, x, y, if (bits == 64) "add i64 %value,0" else try std.fmt.allocPrint(a, "zext i{d} %value to i64", .{bits}) });
            var module = try ir.Module.parse(std.testing.allocator, source);
            defer module.deinit();
            try module.verify();
            var output = machine.MachineFunction.init("constant_pair", .{ .int = 64 });
            defer output.deinit(std.testing.allocator);
            const selection = try selector.tryLower(std.testing.allocator, &output, module.functions.items[0]);
            if (selection == .unsupported) std.debug.print("constant pair {s} {d} {d} {d}: {s}\n", .{ op, bits, x, y, selection.unsupported.detail() });
            try std.testing.expectEqual(selector.SelectionResult.selected, selection);
            try verify.verifyFunction(output);
            const bytes = try encoding.encodeFunction(std.testing.allocator, output);
            defer std.testing.allocator.free(bytes);
            const code = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(code);
            @memcpy(code[0..bytes.len], bytes);
            const run: *const fn (u64) callconv(.c) u64 = @ptrCast(code.ptr);
            for ([_]u64{ 0, 1, 0xf06dea67e461de5b, std.math.maxInt(u64) }) |salt| try std.testing.expectEqual(@as(u64, expected) ^ salt, run(salt));
            try module.verify();
        };
    }
}

test "integer constant folding leaves flagged division and shift poison cases closed" {
    for ([_][]const u8{ "add nuw i64 18446744073709551615,1", "shl i64 7,64", "udiv i64 7,0", "urem i64 7,0", "sdiv i64 -9223372036854775808,-1" }) |expression| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "define i64 @closed() {{\nentry:\n %r = {s}\n ret i64 %r\n}}\n", .{expression});
        defer std.testing.allocator.free(source);
        var module = try ir.Module.parse(std.testing.allocator, source);
        defer module.deinit();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const view = try forms.legalize(arena.allocator(), module.functions.items[0]);
        if (std.mem.startsWith(u8, expression, "sdiv")) {
            // Existing signed-division normalization remains unchanged.
            try std.testing.expect(view != null);
        } else try std.testing.expect(view == null);
    }
}

test "integer forms zero extend odd width literals by their source bit pattern" {
    for ([_]u16{ 2, 3, 6, 31, 33, 47, 52, 62, 63 }) |bits| {
        const sign = @as(i128, 1) << @as(u7, @intCast(bits - 1));
        const limit = @as(i128, 1) << @as(u7, @intCast(bits));
        for ([_]i128{ 0, 1, -1, -sign, sign - 1, limit - 1 }) |literal| {
            const source = try std.fmt.allocPrint(std.testing.allocator, "define i64 @literal(i64 %input,i64 %seed) {{\nentry:\n %wide = zext i{d} {d} to i64\n %mixed = xor i64 %wide,%seed\n %answer = add i64 %mixed,%input\n ret i64 %answer\n}}\n", .{ bits, literal });
            defer std.testing.allocator.free(source);
            var module = try ir.Module.parse(std.testing.allocator, source);
            defer module.deinit();
            try module.verify();
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const original = module.functions.items[0];
            const view = (try forms.legalize(arena.allocator(), original)).?;
            try std.testing.expect(original.blocks.items[0].instructions.items[0].kind == .cast);
            try std.testing.expectEqualStrings("wide", view.blocks.items[0].instructions.items[0].result.?);
            try std.testing.expect(try forms.legalize(arena.allocator(), view) == null);
            var lowered = machine.MachineFunction.init("literal", .{ .int = 64 });
            defer lowered.deinit(std.testing.allocator);
            try std.testing.expectEqual(selector.SelectionResult.selected, try selector.tryLower(std.testing.allocator, &lowered, original));
            try verify.verifyFunction(lowered);
            const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
            defer std.testing.allocator.free(bytes);
            const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(executable);
            @memcpy(executable[0..bytes.len], bytes);
            const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(executable.ptr);
            const expected: u64 = @intCast(@mod(literal, limit));
            const values = [_]u64{ 0, 1, 0x123456789abcdef0, 1 << 63, std.math.maxInt(u64) };
            for (values) |input| for (values) |seed| try std.testing.expectEqual((expected ^ seed) +% input, run(input, seed));
            try module.verify();
        }
    }
}

test "integer forms bridge pair truncation to i52 with clean word bits" {
    for ([_]bool{ false, true }) |literal| {
        const fixed: u128 = 0xfedcba98765432100123456789abcdef;
        const operand = if (literal) try std.fmt.allocPrint(std.testing.allocator, "{d}", .{@as(i128, @bitCast(fixed))}) else try std.testing.allocator.dupe(u8, "%input");
        defer std.testing.allocator.free(operand);
        const source = try std.fmt.allocPrint(std.testing.allocator, "define i64 @bridge(i128 %input,i64 %seed) {{\nentry:\n %small = trunc i128 {s} to i52\n %wide = zext i52 %small to i64\n %answer = xor i64 %wide,%seed\n ret i64 %answer\n}}\n", .{operand});
        defer std.testing.allocator.free(source);
        var module = try ir.Module.parse(std.testing.allocator, source);
        defer module.deinit();
        try module.verify();
        var output = machine.MachineFunction.init("bridge", .{ .int = 64 });
        defer output.deinit(std.testing.allocator);
        const result = try selector.tryLower(std.testing.allocator, &output, module.functions.items[0]);
        if (result == .unsupported) std.debug.print("pair to i52: {s}\n", .{result.unsupported.detail()});
        try std.testing.expectEqual(selector.SelectionResult.selected, result);
        try verify.verifyFunction(output);
        const bytes = try encoding.encodeFunction(std.testing.allocator, output);
        defer std.testing.allocator.free(bytes);
        const code = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(code);
        @memcpy(code[0..bytes.len], bytes);
        const run: *const fn (u128, u64) callconv(.c) u64 = @ptrCast(code.ptr);
        for ([_]u128{ 0, 1, 0xfffffffffffff, 0x10000000000000, fixed, std.math.maxInt(u128) }) |raw| {
            const seed: u64 = @truncate(raw >> 51);
            const expected: u64 = @as(u64, @truncate(if (literal) fixed else raw)) & 0xfffffffffffff;
            try std.testing.expectEqual(expected ^ seed, run(raw, seed));
        }
    }
}

test "integer forms zero-extended returns publish clean native carriers" {
    for ([_]u16{ 1, 7, 8, 16, 23, 31 }) |bits| {
        const text = try std.fmt.allocPrint(std.testing.allocator,
            \\define zeroext i{d} @run(i64 %input, i64 %seed) {{
            \\entry:
            \\ %mixed = xor i64 %input, %seed
            \\ %small = trunc i64 %mixed to i{d}
            \\ ret i{d} %small
            \\}}
        , .{ bits, bits, bits });
        defer std.testing.allocator.free(text);
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var lowered = machine.MachineFunction.init("run", .{ .int = bits });
        defer lowered.deinit(std.testing.allocator);
        const selected = try selector.tryLower(std.testing.allocator, &lowered, module.functions.items[0]);
        if (selected == .unsupported) std.debug.print("zero-extended return i{d}: {s}\n", .{ bits, selected.unsupported.detail() });
        try std.testing.expectEqual(selector.SelectionResult.selected, selected);
        try verify.verifyFunction(lowered);
        const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
        defer std.testing.allocator.free(bytes);
        const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(executable);
        @memcpy(executable[0..bytes.len], bytes);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(executable.ptr);
        const mask = (@as(u64, 1) << @as(u6, @intCast(bits))) - 1;
        const values = [_]u64{ 0, 1, 127, 128, 255, 65535, 0x0123456789abcdef, std.math.maxInt(u64) };
        for (values) |input| for (values) |seed| try std.testing.expectEqual((input ^ seed) & mask, run(input, seed));
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const original = module.functions.items[0];
        const view = (try narrow.legalize(arena.allocator(), original)) orelse return error.TestExpectedRewrite;
        try std.testing.expectEqualStrings("zeroext", original.ret_attrs.?);
        try std.testing.expect(original.ret_ty.eql(.{ .int = bits }));
        try std.testing.expect(view.ret_ty.eql(.{ .int = 32 }) and view.ret_attrs == null);
        try std.testing.expect(try narrow.legalize(arena.allocator(), view) == null);
        try module.verify();
    }
}

test "integer forms execute constant-left shifts with live count aliases" {
    for ([_]u16{ 32, 64 }) |bits| for ([_][]const u8{ "shl", "lshr", "ashr" }) |operation| {
        const top: u64 = @as(u64, 1) << @as(u6, @intCast(bits - 1));
        const mask: u64 = if (bits == 64) std.math.maxInt(u64) else std.math.maxInt(u32);
        for ([_]bool{ false, true }) |unsigned_spelling| for ([_]bool{ false, true }) |spill_count| {
            const text = try std.fmt.allocPrint(std.testing.allocator,
                \\define i64 @run(i64 %count, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f, i64 %g) {{
                \\entry:
                \\ %masked = and i64 %count, {d}
                \\ {s}
                \\ {s}
                \\ %shifted = {s} i{d} {d}, {s}
                \\ {s}
                \\ {s}
                \\ %one = xor i64 %wide, %marker
                \\ %two = add i64 %one, %c
                \\ %three = xor i64 %two, %d
                \\ %four = sub i64 %three, %e
                \\ %five = xor i64 %four, %f
                \\ %result = add i64 %five, %g
                \\ ret i64 %result
                \\}}
            , .{
                bits - 1,
                if (bits == 32) "%narrow_count = trunc i64 %masked to i32" else "",
                if (spill_count) "%marker = xor i64 %a, %b" else "",
                operation,
                bits,
                if (unsigned_spelling) @as(i128, top) else -@as(i128, top),
                if (bits == 32) "%narrow_count" else "%masked",
                if (bits == 32) "%wide = zext i32 %shifted to i64" else "%wide = xor i64 %shifted, 0",
                if (spill_count) "" else "%marker = xor i64 %a, %b",
            });
            defer std.testing.allocator.free(text);
            var module = try ir.Module.parse(std.testing.allocator, text);
            defer module.deinit();
            try module.verify();
            var lowered = machine.MachineFunction.init("run", .{ .int = 64 });
            defer lowered.deinit(std.testing.allocator);
            const selected = try selector.tryLower(std.testing.allocator, &lowered, module.functions.items[0]);
            if (selected == .unsupported) std.debug.print("literal-left {s} i{d} spill={} unsigned={}: {s}\n", .{ operation, bits, spill_count, unsigned_spelling, selected.unsupported.detail() });
            try std.testing.expectEqual(selector.SelectionResult.selected, selected);
            try verify.verifyFunction(lowered);
            const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
            defer std.testing.allocator.free(bytes);
            const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
            defer std.posix.munmap(executable);
            @memcpy(executable[0..bytes.len], bytes);
            const run: *const fn (u64, u64, u64, u64, u64, u64, u64, u64) callconv(.c) u64 = @ptrCast(executable.ptr);
            for (0..bits) |amount| for ([_]u64{ 0, 0x0123456789abcdef, std.math.maxInt(u64) }) |seed| {
                const count: u6 = @intCast(amount);
                const shifted: u64 = if (std.mem.eql(u8, operation, "shl")) (top << count) & mask else if (std.mem.eql(u8, operation, "lshr")) top >> count else if (bits == 64) @bitCast(@as(i64, @bitCast(top)) >> count) else @as(u32, @bitCast(@as(i32, @bitCast(@as(u32, @truncate(top)))) >> @as(u5, @intCast(amount))));
                const a = seed;
                const b = seed ^ 0xa55a55aa12345678;
                const c = seed +% amount;
                const d = ~seed;
                const e = seed *% 17;
                const f = seed ^ amount;
                const g = seed -% amount;
                const expected = (((((shifted ^ (a ^ b)) +% c) ^ d) -% e) ^ f) +% g;
                try std.testing.expectEqual(expected, run(amount | 0xfedcba9876543200, a, b, c, d, e, f, g));
            };
        };
    };
}

test "integer forms literal-shift views preserve flags identities and fixed points" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define i64 @shift(i64 %__zllvm_scalar_form_0) {
        \\entry:
        \\ %answer = ashr exact i64 -9223372036854775808, %__zllvm_scalar_form_0
        \\ ret i64 %answer
        \\}
    );
    defer module.deinit();
    try module.verify();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const original = module.functions.items[0];
    try std.testing.expect(!forms.requiresNormalization(original));
    const view = (try forms.legalize(arena.allocator(), original)) orelse return error.TestExpectedRewrite;
    try std.testing.expect(try forms.legalize(arena.allocator(), view) == null);
    try std.testing.expectEqual(@as(usize, 1), original.blocks.items[0].instructions.items.len);
    try std.testing.expect(original.blocks.items[0].instructions.items[0].kind.binary.lhs == .int);
    const retained = view.blocks.items[0].instructions.items[1];
    try std.testing.expectEqualStrings("answer", retained.result.?);
    try std.testing.expect(retained.kind.binary.op == .ashr and retained.kind.binary.flags.exact);
    try std.testing.expectEqualStrings("__zllvm_scalar_form_0", retained.kind.binary.rhs.named);
    module.functions.items[0] = view;
    defer module.functions.items[0] = original;
    try module.verify();
}

test "pair shifts execute constant projections from zero extensions" {
    for ([_]u8{ 40, 1, 7, 31, 32, 48, 56, 63, 64, 65, 96, 127 }) |amount| {
        const text = try std.fmt.allocPrint(std.testing.allocator,
            \\define i64 @run(i64 %input, i64 %live) {{
            \\entry:
            \\ %pair = zext i64 %input to i128
            \\ %shifted = lshr i128 %pair, {d}
            \\ %byte = trunc i128 %shifted to i8
            \\ %wide = zext i8 %byte to i64
            \\ %one = xor i64 %wide, %input
            \\ %result = xor i64 %one, %live
            \\ ret i64 %result
            \\}}
        , .{amount});
        defer std.testing.allocator.free(text);
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var lowered = machine.MachineFunction.init("run", .{ .int = 64 });
        defer lowered.deinit(std.testing.allocator);
        const selected = try selector.tryLower(std.testing.allocator, &lowered, module.functions.items[0]);
        if (selected == .unsupported) std.debug.print("pair projection {d}: {s}\n", .{ amount, selected.unsupported.detail() });
        try std.testing.expectEqual(selector.SelectionResult.selected, selected);
        try verify.verifyFunction(lowered);
        const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
        defer std.testing.allocator.free(bytes);
        const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(executable);
        @memcpy(executable[0..bytes.len], bytes);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(executable.ptr);
        for ([_]u64{ 0, 1, 0x0123456789abcdef, 0x8000000000000000, std.math.maxInt(u64) }) |input| for ([_]u64{ 0, 0xa55a55aa12345678, std.math.maxInt(u64) }) |live| {
            const projected: u64 = @intCast((@as(u128, input) >> @as(u7, @intCast(amount))) & 255);
            try std.testing.expectEqual(projected ^ input ^ live, run(input, live));
        };
    }
}

test "pair shifts serialize widened words with live vector projections" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
        \\define void @run(ptr %output, i64 %input, i64 %live, i64 %length) {
        \\entry:
        \\ %copy_source = alloca i64, align 8
        \\ store i64 %input, ptr %copy_source, align 8
        \\ call void @llvm.memcpy.p0.p0.i64(ptr %output, ptr %copy_source, i64 %length, i1 false)
        \\ br label %serialize
        \\serialize:
        \\ %first_word = add i64 %input, %live
        \\ %first = zext i64 %first_word to i128
        \\ %second_word = xor i64 %input, %live
        \\ %second = zext i64 %second_word to i128
        \\ %a = lshr i128 %first, 40
        \\ %b = lshr i128 %first, 48
        \\ %c = lshr i128 %first, 56
        \\ %a8 = trunc i128 %a to i8
        \\ %b8 = trunc i128 %b to i8
        \\ %c8 = trunc i128 %c to i8
        \\ %low = trunc i64 %first_word to i8
        \\ %insert = insertelement <4 x i128> poison, i128 %first, i64 0
        \\ %splat = shufflevector <4 x i128> %insert, <4 x i128> poison, <4 x i32> zeroinitializer
        \\ %shifted = lshr <4 x i128> %splat, <i128 8, i128 16, i128 24, i128 32>
        \\ %bytes = trunc <4 x i128> %shifted to <4 x i8>
        \\ store i8 %low, ptr %output, align 1
        \\ %p1 = getelementptr i8, ptr %output, i64 1
        \\ store <4 x i8> %bytes, ptr %p1, align 1
        \\ %p5 = getelementptr i8, ptr %output, i64 5
        \\ store i8 %a8, ptr %p5, align 1
        \\ %p6 = getelementptr i8, ptr %output, i64 6
        \\ store i8 %b8, ptr %p6, align 1
        \\ %p7 = getelementptr i8, ptr %output, i64 7
        \\ store i8 %c8, ptr %p7, align 1
        \\ %d = lshr i128 %second, 40
        \\ %e = lshr i128 %second, 48
        \\ %f = lshr i128 %second, 56
        \\ %d8 = trunc i128 %d to i8
        \\ %e8 = trunc i128 %e to i8
        \\ %f8 = trunc i128 %f to i8
        \\ %second_low = trunc i64 %second_word to i8
        \\ %insert2 = insertelement <4 x i128> poison, i128 %second, i64 0
        \\ %splat2 = shufflevector <4 x i128> %insert2, <4 x i128> poison, <4 x i32> zeroinitializer
        \\ %shifted2 = lshr <4 x i128> %splat2, <i128 8, i128 16, i128 24, i128 32>
        \\ %bytes2 = trunc <4 x i128> %shifted2 to <4 x i8>
        \\ %p8 = getelementptr i8, ptr %output, i64 8
        \\ store i8 %second_low, ptr %p8, align 1
        \\ %p9 = getelementptr i8, ptr %output, i64 9
        \\ store <4 x i8> %bytes2, ptr %p9, align 1
        \\ %p13 = getelementptr i8, ptr %output, i64 13
        \\ store i8 %d8, ptr %p13, align 1
        \\ %p14 = getelementptr i8, ptr %output, i64 14
        \\ store i8 %e8, ptr %p14, align 1
        \\ %p15 = getelementptr i8, ptr %output, i64 15
        \\ store i8 %f8, ptr %p15, align 1
        \\ ret void
        \\}
    );
    defer module.deinit();
    try module.verify();
    var lowered = machine.MachineFunction.init("run", .void);
    defer lowered.deinit(std.testing.allocator);
    const selected = try selector.tryLower(std.testing.allocator, &lowered, module.functions.items[0]);
    if (selected == .unsupported) std.debug.print("pair/vector serialization: {s}\n", .{selected.unsupported.detail()});
    try std.testing.expectEqual(selector.SelectionResult.selected, selected);
    try verify.verifyFunction(lowered);
    const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
    defer std.testing.allocator.free(bytes);
    const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(executable);
    @memcpy(executable[0..bytes.len], bytes);
    const run: *const fn ([*]u8, u64, u64, u64) callconv(.c) void = @ptrCast(executable.ptr);
    const values = [_]u64{ 0, 1, 0x0123456789abcdef, 0x8000000000000000, std.math.maxInt(u64) };
    for (values) |input| for (values) |live| for ([_]u64{ 0, 1, 7, 8 }) |length| {
        var output: [32]u8 = @splat(0xa5);
        var expected = output;
        for (0..8) |index| {
            const shift: u6 = @intCast(index * 8);
            expected[8 + index] = @truncate((input +% live) >> shift);
            expected[16 + index] = @truncate((input ^ live) >> shift);
        }
        run(output[8..].ptr, input, live, length);
        try std.testing.expectEqualSlices(u8, &expected, &output);
    };
}

test "integer forms execute odd-width zero extension with dirty upper bits and live aliases" {
    for ([_][2]u16{ .{ 8, 33 }, .{ 32, 39 }, .{ 33, 39 }, .{ 39, 51 }, .{ 51, 52 }, .{ 52, 63 } }) |widths| {
        const source = try std.fmt.allocPrint(std.testing.allocator,
            \\define i64 @extend(i64 %input, i64 %live) {{
            \\entry:
            \\ %narrow = trunc i64 %input to i{d}
            \\ %middle = zext i{d} %narrow to i{d}
            \\ %wide = zext i{d} %middle to i64
            \\ %mixed = xor i64 %wide, %input
            \\ %result = xor i64 %mixed, %live
            \\ ret i64 %result
            \\}}
        , .{ widths[0], widths[0], widths[1], widths[1] });
        defer std.testing.allocator.free(source);
        var module = try ir.Module.parse(std.testing.allocator, source);
        defer module.deinit();
        try module.verify();
        var output = machine.MachineFunction.init("extend", .{ .int = 64 });
        defer output.deinit(std.testing.allocator);
        const selected = try selector.tryLower(std.testing.allocator, &output, module.functions.items[0]);
        if (selected == .unsupported) std.debug.print("zero extension {d}->{d}: {s}\n", .{ widths[0], widths[1], selected.unsupported.detail() });
        try std.testing.expectEqual(selector.SelectionResult.selected, selected);
        try verify.verifyFunction(output);
        const code = try encoding.encodeFunction(std.testing.allocator, output);
        defer std.testing.allocator.free(code);
        const memory = try std.posix.mmap(null, code.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(memory);
        @memcpy(memory[0..code.len], code);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(memory.ptr);
        const values = [_]u64{ 0, 1, 255, 0x7fffffff, 0xffffffff, 1 << 39, 1 << 51, 1 << 52, 0xdeadbeef12345678, std.math.maxInt(u64) };
        const mask = (@as(u64, 1) << @as(u6, @intCast(widths[0]))) - 1;
        for (values) |input| for (values) |live| try std.testing.expectEqual((input & mask) ^ input ^ live, run(input, live));
    }
}

test "integer forms private expansion preserves source widths and reaches a fixed point" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define i31 @narrow(i31 %a, i31 %b) {
        \\entry:
        \\  %sum = add nuw i31 %a, %b
        \\  %signed = sext i31 %sum to i64
        \\  %quotient = sdiv i64 %signed, 3
        \\  %answer = trunc i64 %quotient to i31
        \\  ret i31 %answer
        \\}
    );
    defer module.deinit();
    try module.verify();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const original = module.functions.items[0];
    const expanded = (try forms.legalize(arena.allocator(), original)).?;
    try std.testing.expectEqual(@as(usize, 4), original.blocks.items[0].instructions.items.len);
    try std.testing.expect(original.blocks.items[0].instructions.items[0].kind.binary.flags.nuw);
    try std.testing.expectEqual(original.ret_ty, expanded.ret_ty);
    try std.testing.expectEqual(original.params.items.ptr, expanded.params.items.ptr);
    try std.testing.expect((try forms.legalize(arena.allocator(), expanded)) == null);
    var retained_sum = false;
    for (expanded.blocks.items[0].instructions.items) |inst| {
        if (inst.result) |name| if (std.mem.eql(u8, name, "sum")) {
            try std.testing.expect(inst.kind == .cast and inst.kind.cast.op == .trunc and inst.kind.cast.to_ty.eql(.{ .int = 31 }));
            retained_sum = true;
        };
        if (inst.kind == .binary) {
            try std.testing.expect(inst.kind.binary.ty.eql(.{ .int = 32 }) or inst.kind.binary.ty.eql(.{ .int = 64 }));
            try std.testing.expect(!inst.kind.binary.flags.any());
            try std.testing.expect(inst.kind.binary.op != .sdiv and inst.kind.binary.op != .srem);
        }
    }
    try std.testing.expect(retained_sum);
}

test "integer forms leave vectors wide integers and unsupported operands at their boundary" {
    for ([_][]const u8{
        "define i65 @wide(i65 %a, i65 %b) {\nentry:\n %sum = add i65 %a, %b\n ret i65 %sum\n}\n",
        "define <2 x i8> @vector(<2 x i8> %a, <2 x i8> %b) {\nentry:\n %sum = add <2 x i8> %a, %b\n ret <2 x i8> %sum\n}\n",
        "define i8 @undefined(i8 %a) {\nentry:\n %sum = add i8 %a, undef\n ret i8 %sum\n}\n",
        "define i128 @extend(i64 %a) {\nentry:\n %sum = sext i64 %a to i128\n ret i128 %sum\n}\n",
    }) |text| {
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        try std.testing.expect((try forms.legalize(arena.allocator(), module.functions.items[0])) == null);
    }
}

test "integer forms narrow ABI carriers admit seventeen through thirty-one bits without extension attributes" {
    for ([_]u16{ 17, 18, 23, 24, 30, 31 }) |bits| {
        const text = try std.fmt.allocPrint(std.testing.allocator,
            \\declare i{d} @callee(i{d})
            \\define i{d} @caller(i{d} %value) {{
            \\entry:
            \\  %answer = call i{d} @callee(i{d} %value)
            \\  ret i{d} %answer
            \\}}
        , .{ bits, bits, bits, bits, bits, bits, bits });
        defer std.testing.allocator.free(text);
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const expanded = (try narrow.legalize(arena.allocator(), module.functions.items[0])).?;
        try std.testing.expect(expanded.ret_ty.eql(.{ .int = 32 }));
        try std.testing.expect(expanded.params.items[0].ty.eql(.{ .int = 32 }));
        for (expanded.blocks.items[0].instructions.items) |inst| if (inst.kind == .call) {
            try std.testing.expect(inst.kind.call.ret_ty.eql(.{ .int = 32 }));
            try std.testing.expect(inst.kind.call.args.items[0].ty.eql(.{ .int = 32 }));
        };
        var excluded = module.functions.items[0];
        excluded.ret_attrs = "signext";
        try std.testing.expect((try narrow.legalize(arena.allocator(), excluded)) == null);
    }
}

test "integer forms execute signed narrow arithmetic with live values and dirty input padding" {
    const cases = [_]struct { operation: []const u8, expected: enum { shift, quotient, extend, zero52, trunc52, trunc2 } }{
        .{ .operation = "%n = trunc i64 %input to i7\n  %v = ashr i7 %n, 3\n  %wide = zext i7 %v to i64", .expected = .shift },
        .{ .operation = "%n = trunc i64 %input to i7\n  %v = ashr i7 %n, 3\n  %gate = icmp eq i64 %input, 64\n  %wide = zext i7 %v to i64", .expected = .shift },
        .{ .operation = "%n = trunc i64 %input to i31\n  %v = sdiv i31 %n, 3\n  %wide = zext i31 %v to i64", .expected = .quotient },
        .{ .operation = "%n = trunc i64 %input to i8\n  %v = sext i8 %n to i31\n  %wide = zext i31 %v to i64", .expected = .extend },
        .{ .operation = "%n = trunc i64 %input to i52\n  %v = icmp eq i52 %n, 0\n  %wide = zext i1 %v to i64", .expected = .zero52 },
        .{ .operation = "%n = trunc i64 %input to i53\n  %v = trunc i53 %n to i52\n  %wide = zext i52 %v to i64", .expected = .trunc52 },
        .{ .operation = "%n = trunc i64 %input to i52\n  %v = trunc i52 %n to i2\n  %wide = zext i2 %v to i64", .expected = .trunc2 },
    };
    for (cases) |case| {
        const text = try std.fmt.allocPrint(std.testing.allocator,
            \\define i64 @run(i64 %input, i64 %live) {{
            \\entry:
            \\  {s}
            \\  %answer = xor i64 %wide, %live
            \\  ret i64 %answer
            \\}}
        , .{case.operation});
        defer std.testing.allocator.free(text);
        var module = try ir.Module.parse(std.testing.allocator, text);
        defer module.deinit();
        try module.verify();
        var lowered = machine.MachineFunction.init("run", .{ .int = 64 });
        defer lowered.deinit(std.testing.allocator);
        try std.testing.expectEqual(selector.SelectionResult.selected, try selector.tryLower(std.testing.allocator, &lowered, module.functions.items[0]));
        try std.testing.expect(lowered.selection_owner == .composed_block or lowered.selection_owner == .composed_cfg);
        try verify.verifyFunction(lowered);
        const bytes = try encoding.encodeFunction(std.testing.allocator, lowered);
        defer std.testing.allocator.free(bytes);
        const executable = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer std.posix.munmap(executable);
        @memcpy(executable[0..bytes.len], bytes);
        const run: *const fn (u64, u64) callconv(.c) u64 = @ptrCast(executable.ptr);
        const values = [_]u64{ 0, 1, 63, 64, 127, 128, 255, 0x3fffffff, 0x40000000, 0x7fffffff, 1 << 52, 0xdeadbeef12345678, std.math.maxInt(u64) };
        for (values) |input| for (values) |live| {
            const answer: i64 = switch (case.expected) {
                .shift => (@as(i64, @intCast((input & 127) ^ 64)) - 64) >> 3,
                .quotient => @divTrunc(@as(i64, @intCast((input & 0x7fffffff) ^ 0x40000000)) - 0x40000000, 3),
                .extend => @as(i64, @intCast((input & 255) ^ 128)) - 128,
                .zero52 => @intFromBool(input & ((@as(u64, 1) << 52) - 1) == 0),
                .trunc52 => @intCast(input & ((@as(u64, 1) << 52) - 1)),
                .trunc2 => @intCast(input & 3),
            };
            const expected = @as(u64, @bitCast(answer)) & switch (case.expected) {
                .shift => @as(u64, 127),
                .trunc52 => (@as(u64, 1) << 52) - 1,
                else => 0x7fffffff,
            };
            try std.testing.expectEqual(expected ^ live, run(input, live));
        };
    }
}

test "undef integer stores retain volatile atomic and poison actions" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, "define void @ordinary(ptr %p) {\nentry:\n store i64000 undef,ptr %p,align 16\n ret void\n}\n");
    defer module.deinit();
    try module.verify();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const original = module.functions.items[0];
    const view = (try forms.legalize(arena.allocator(), original)).?;
    try std.testing.expectEqual(@as(usize, 1), original.blocks.items[0].instructions.items.len);
    try std.testing.expect(original.blocks.items[0].instructions.items[0].kind.store.value == .undef);
    try std.testing.expectEqual(@as(usize, 0), view.blocks.items[0].instructions.items.len);
    var private = module;
    private.functions = try module.functions.clone(arena.allocator());
    private.functions.items[0] = view;
    try private.verify();
    try module.verify();
    for ([_][]const u8{
        "store volatile i64 undef,ptr %p,align 8",
        "store atomic i64 undef,ptr %p monotonic,align 8",
        "store i64 poison,ptr %p,align 8",
    }) |statement| {
        const text = try std.fmt.allocPrint(a, "define void @closed(ptr %p) {{\nentry:\n {s}\n ret void\n}}\n", .{statement});
        defer a.free(text);
        var closed = try ir.Module.parse(a, text);
        defer closed.deinit();
        try closed.verify();
        try std.testing.expect((try forms.legalize(arena.allocator(), closed.functions.items[0])) == null);
        try closed.verify();
    }
}

test "native literal truncation preserves poison facts and nonnative boundaries" {
    const a = std.testing.allocator;
    for ([_][]const u8{
        "trunc nuw i64 256 to i8",
        "trunc nsw i64 128 to i8",
        "trunc i51 7 to i8",
        "trunc i64 7 to i5",
    }) |expression| {
        const to = if (std.mem.endsWith(u8, expression, "i5")) "i5" else "i8";
        const text = try std.fmt.allocPrint(a, "define {s} @closed() {{\nentry:\n %r = {s}\n ret {s} %r\n}}\n", .{ to, expression, to });
        defer a.free(text);
        var module = try ir.Module.parse(a, text);
        defer module.deinit();
        try module.verify();
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        try std.testing.expect((try forms.legalize(arena.allocator(), module.functions.items[0])) == null);
        try module.verify();
    }
}
