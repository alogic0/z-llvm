const std = @import("std");
const ir = @import("../ir.zig");
const pass_manager = @import("../pass_manager.zig");
const pipelines = @import("../pipelines.zig");

fn optimize(input: []const u8, passes: []const u8) !ir.Module {
    var module = try ir.Module.parse(std.testing.allocator, input);
    errdefer module.deinit();
    try module.verify();
    var pm = pass_manager.ModulePassManager.init(std.testing.allocator);
    defer pm.deinit();
    try pipelines.addPasses(&pm, passes);
    var context: pass_manager.Context = .{ .allocator = std.testing.allocator };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    _ = try pm.run(&module, &context, &output.writer, false);
    try module.verify();
    return module;
}

fn expectReturn(module: ir.Module, block: usize, value: i128) !void {
    const ret = module.functions.items[0].blocks.items[block].terminator.?.ret;
    try std.testing.expect(ret.value.?.eql(.{ .int = value }));
}

test "optimizer regression: early-cse restores sibling store facts after overwrite or barrier" {
    for ([_][]const u8{ "store i32 2, ptr %p", "call void @clobber(ptr %p)" }) |mutation| {
        const input = try std.fmt.allocPrint(std.testing.allocator,
            \\declare void @clobber(ptr)
            \\define i32 @f(ptr %p, i1 %cond) {{
            \\entry:
            \\  store i32 1, ptr %p
            \\  br i1 %cond, label %left, label %right
            \\left:
            \\  {s}
            \\  ret i32 2
            \\right:
            \\  %x = load i32, ptr %p
            \\  ret i32 %x
            \\}}
        , .{mutation});
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "early-cse");
        defer module.deinit();
        try expectReturn(module, 2, 1);
    }
}

test "optimizer regression: early-cse does not forward stale stores into joins or loops" {
    const inputs = [_][]const u8{
        \\define i32 @f(ptr %p, i1 %cond) {
        \\entry:
        \\  store i32 1, ptr %p
        \\  br i1 %cond, label %left, label %right
        \\left:
        \\  store i32 2, ptr %p
        \\  br label %join
        \\right:
        \\  br label %join
        \\join:
        \\  %x = load i32, ptr %p
        \\  ret i32 %x
        \\}
        ,
        \\define i32 @f(ptr %p, i1 %cond) {
        \\entry:
        \\  store i32 1, ptr %p
        \\  br label %loop
        \\loop:
        \\  %x = load i32, ptr %p
        \\  store i32 2, ptr %p
        \\  br i1 %cond, label %loop, label %exit
        \\exit:
        \\  ret i32 %x
        \\}
        ,
    };
    for (inputs) |input| {
        var module = try optimize(input, "early-cse");
        defer module.deinit();
        const function = module.functions.items[0];
        const ret = function.blocks.items[function.blocks.items.len - 1].terminator.?.ret;
        try std.testing.expect(ret.value.?.eql(.{ .named = "x" }));
    }
}

test "optimizer regression: signed division and remainder normalize narrow bitpatterns" {
    var module = try optimize(
        \\define i8 @f() {
        \\entry:
        \\  %t = trunc i32 -2 to i8
        \\  %x = sdiv i8 %t, 2
        \\  ret i8 %x
        \\}
    , "instcombine");
    defer module.deinit();
    try expectReturn(module, 0, -1);

    const Case = struct { op: []const u8, bits: u16, lhs: i128, rhs: i128, expected: i128 };
    for ([_]Case{
        .{ .op = "sdiv", .bits = 8, .lhs = 254, .rhs = 2, .expected = -1 },
        .{ .op = "sdiv", .bits = 8, .lhs = 6, .rhs = 254, .expected = -3 },
        .{ .op = "srem", .bits = 8, .lhs = 253, .rhs = 2, .expected = -1 },
        .{ .op = "srem", .bits = 16, .lhs = 65531, .rhs = 65533, .expected = -2 },
        .{ .op = "sdiv exact", .bits = 8, .lhs = 250, .rhs = 2, .expected = -3 },
        .{ .op = "sdiv", .bits = 128, .lhs = std.math.minInt(i128), .rhs = 2, .expected = @divExact(std.math.minInt(i128), 2) },
    }) |case| {
        const input = try std.fmt.allocPrint(
            std.testing.allocator,
            "define i{d} @f() {{\nentry:\n  %x = {s} i{d} {d}, {d}\n  ret i{d} %x\n}}\n",
            .{ case.bits, case.op, case.bits, case.lhs, case.rhs, case.bits },
        );
        defer std.testing.allocator.free(input);
        var folded = try optimize(input, "instcombine");
        defer folded.deinit();
        try expectReturn(folded, 0, case.expected);
    }
}

test "optimizer regression: constant arithmetic wraps without host overflow" {
    const Case = struct { op: []const u8, bits: u16, lhs: i128, rhs: i128, expected: i128 };
    for ([_]Case{
        .{ .op = "mul", .bits = 128, .lhs = 1 << 64, .rhs = 1 << 64, .expected = 0 },
        .{ .op = "add", .bits = 128, .lhs = std.math.maxInt(i128), .rhs = 1, .expected = std.math.minInt(i128) },
        .{ .op = "sub", .bits = 128, .lhs = std.math.minInt(i128), .rhs = 1, .expected = std.math.maxInt(i128) },
        .{ .op = "mul", .bits = 128, .lhs = std.math.minInt(i128), .rhs = -1, .expected = std.math.minInt(i128) },
        .{ .op = "mul", .bits = 64, .lhs = std.math.maxInt(u64), .rhs = std.math.maxInt(u64), .expected = 1 },
        .{ .op = "add", .bits = 127, .lhs = (1 << 126) - 1, .rhs = 1, .expected = -(1 << 126) },
        .{ .op = "mul", .bits = 127, .lhs = 1 << 100, .rhs = 1 << 100, .expected = 0 },
    }) |case| {
        const input = try std.fmt.allocPrint(
            std.testing.allocator,
            "define i{d} @f() {{\nentry:\n  %x = {s} i{d} {d}, {d}\n  ret i{d} %x\n}}\n",
            .{ case.bits, case.op, case.bits, case.lhs, case.rhs, case.bits },
        );
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "instcombine");
        defer module.deinit();
        try expectReturn(module, 0, case.expected);
    }
}

test "optimizer regression: signed division preserves undefined and inexact cases" {
    for ([_][]const u8{
        "sdiv i8 7, 0",
        "sdiv i8 128, 255",
        "srem i8 128, 255",
        "sdiv exact i8 253, 2",
        "sdiv i128 -170141183460469231731687303715884105728, -1",
        "srem i128 -170141183460469231731687303715884105728, -1",
    }) |expression| {
        const ty = if (std.mem.indexOf(u8, expression, "i128") != null) "i128" else "i8";
        const input = try std.fmt.allocPrint(
            std.testing.allocator,
            "define {s} @f() {{\nentry:\n  %x = {s}\n  ret {s} %x\n}}\n",
            .{ ty, expression, ty },
        );
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "instcombine");
        defer module.deinit();
        try std.testing.expect(module.functions.items[0].blocks.items[0].terminator.?.ret.value.?.eql(.{ .named = "x" }));
    }
}

test "optimizer regression: licm keeps a returned induction update inside its loop" {
    var module = try optimize(
        \\define i32 @f(i32 %n) {
        \\entry:
        \\  br label %loop
        \\loop:
        \\  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
        \\  %next = add i32 %i, 1
        \\  %done = icmp eq i32 %next, %n
        \\  br i1 %done, label %exit, label %loop
        \\exit:
        \\  ret i32 %next
        \\}
    , "licm");
    defer module.deinit();
    try std.testing.expectEqualStrings("next", module.functions.items[0].blocks.items[1].instructions.items[1].result.?);
}

test "optimizer regression: licm sinks loads before exit memory effects" {
    for ([_][]const u8{ "store i32 99, ptr %p", "call void @clobber(ptr %p)" }) |effect| {
        const input = try std.fmt.allocPrint(std.testing.allocator,
            \\declare void @clobber(ptr)
            \\define i32 @f(ptr %p, i32 %n) {{
            \\entry:
            \\  br label %loop
            \\loop:
            \\  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
            \\  %q = getelementptr i32, ptr %p, i32 %i
            \\  %x = load i32, ptr %q
            \\  %next = add i32 %i, 1
            \\  %done = icmp eq i32 %next, %n
            \\  br i1 %done, label %exit, label %loop
            \\exit:
            \\  {s}
            \\  ret i32 %x
            \\}}
        , .{effect});
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "licm");
        defer module.deinit();
        const exit = module.functions.items[0].blocks.items[2];
        // A positive sinking case: the load must precede the exit store/call.
        try std.testing.expect(exit.instructions.items[1].kind == .gep);
        try std.testing.expect(exit.instructions.items[2].kind == .load);
        try std.testing.expect(exit.instructions.items[3].kind == .store or exit.instructions.items[3].kind == .call);
    }
}

test "optimizer regression: licm preserves other users of sunk loads and geps" {
    for ([_][]const u8{
        "%other = icmp eq i32 %x, 0",
        "%other = icmp eq ptr %q, %p",
        "%other = insertelement <2 x i32> poison, i32 %x, i32 0",
    }) |other_use| {
        const input = try std.fmt.allocPrint(std.testing.allocator,
            \\define i32 @f(ptr %p, i32 %n) {{
            \\entry:
            \\  br label %loop
            \\loop:
            \\  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
            \\  %q = getelementptr i32, ptr %p, i32 %i
            \\  %x = load i32, ptr %q
            \\  {s}
            \\  %next = add i32 %i, 1
            \\  %done = icmp eq i32 %next, %n
            \\  br i1 %done, label %exit, label %loop
            \\exit:
            \\  ret i32 %x
            \\}}
        , .{other_use});
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "licm");
        defer module.deinit();
        const loop = module.functions.items[0].blocks.items[1];
        try std.testing.expect(loop.instructions.items[1].kind == .gep);
        try std.testing.expect(loop.instructions.items[2].kind == .load);
    }
}

test "optimizer review: sccp preserves changing loop call arguments" {
    var module = try optimize(
        \\declare i32 @observe(i32, i32)
        \\define i32 @f() {
        \\entry:
        \\  br label %loop
        \\loop:
        \\  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
        \\  %v = call i32 @observe(i32 %i, i32 7)
        \\  %next = add i32 %i, 1
        \\  %done = icmp eq i32 %next, 3
        \\  br i1 %done, label %exit, label %loop
        \\exit:
        \\  ret i32 %v
        \\}
    , "sccp");
    defer module.deinit();
    const call = module.functions.items[0].blocks.items[1].instructions.items[1].kind.call;
    try std.testing.expect(call.args.items[0].value.eql(.{ .named = "i" }));
    try std.testing.expect(call.args.items[1].value.eql(.{ .int = 7 }));
}

test "optimizer review: sccp still folds calls with proven constant arguments" {
    var module = try optimize(
        \\declare i32 @llvm.umin.i32(i32, i32)
        \\define i32 @f() {
        \\entry:
        \\  %n = add i32 3, 4
        \\  %v = call i32 @llvm.umin.i32(i32 %n, i32 9)
        \\  ret i32 %v
        \\}
    , "sccp");
    defer module.deinit();
    try expectReturn(module, 0, 7);
}

test "optimizer review: comparisons use integer bitpatterns and signedness" {
    const Case = struct { pred: []const u8, bits: u16, lhs: i128, rhs: i128, expected: i128 };
    for ([_]Case{
        .{ .pred = "slt", .bits = 8, .lhs = 255, .rhs = 0, .expected = 1 },
        .{ .pred = "sgt", .bits = 8, .lhs = 0, .rhs = 255, .expected = 1 },
        .{ .pred = "sle", .bits = 8, .lhs = 255, .rhs = -1, .expected = 1 },
        .{ .pred = "sge", .bits = 8, .lhs = -1, .rhs = 255, .expected = 1 },
        .{ .pred = "eq", .bits = 8, .lhs = 255, .rhs = -1, .expected = 1 },
        .{ .pred = "ne", .bits = 8, .lhs = 255, .rhs = -1, .expected = 0 },
        .{ .pred = "slt", .bits = 1, .lhs = 1, .rhs = 0, .expected = 1 },
        .{ .pred = "eq", .bits = 1, .lhs = 1, .rhs = -1, .expected = 1 },
        .{ .pred = "slt", .bits = 16, .lhs = 32768, .rhs = 32767, .expected = 1 },
        .{ .pred = "slt", .bits = 64, .lhs = std.math.maxInt(u64), .rhs = 0, .expected = 1 },
        .{ .pred = "slt", .bits = 127, .lhs = std.math.maxInt(i128), .rhs = 0, .expected = 1 },
        .{ .pred = "slt", .bits = 128, .lhs = std.math.minInt(i128), .rhs = 0, .expected = 1 },
        .{ .pred = "ult", .bits = 8, .lhs = 255, .rhs = 0, .expected = 0 },
        .{ .pred = "uge", .bits = 8, .lhs = -1, .rhs = 255, .expected = 1 },
        .{ .pred = "ugt", .bits = 128, .lhs = -1, .rhs = std.math.maxInt(i128), .expected = 1 },
        .{ .pred = "ule", .bits = 128, .lhs = 0, .rhs = -1, .expected = 1 },
    }) |case| {
        const input = try std.fmt.allocPrint(std.testing.allocator, "define i1 @f() {{\nentry:\n  %v = icmp {s} i{d} {d}, {d}\n  ret i1 %v\n}}\n", .{ case.pred, case.bits, case.lhs, case.rhs });
        defer std.testing.allocator.free(input);
        for ([_][]const u8{ "instcombine", "sccp" }) |passes| {
            var module = try optimize(input, passes);
            defer module.deinit();
            try expectReturn(module, 0, case.expected);
        }
    }
}

test "optimizer review: globalopt preserves globals referenced outside functions" {
    for ([_][]const u8{
        "@p = global ptr @g",
        "@p = global [1 x ptr] [ptr @g]",
        "@p = global { ptr } { ptr @g }",
        "@p = global ptr getelementptr (i32, ptr @g, i64 0)",
        "@p = alias i32, ptr @g",
        "module asm \".quad g\"",
    }) |reference| {
        const input = try std.fmt.allocPrint(std.testing.allocator,
            \\@g = internal global i32 1
            \\{s}
            \\define i32 @f() {{
            \\entry:
            \\  %v = load i32, ptr @g
            \\  ret i32 %v
            \\}}
        , .{reference});
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "globalopt");
        defer module.deinit();
        try std.testing.expectEqualStrings("g", module.globals.items[0].name);
        try std.testing.expect(module.functions.items[0].blocks.items[0].terminator.?.ret.value.?.eql(.{ .named = "v" }));
    }
}

test "optimizer review: globalopt still folds globals without escaping references" {
    var module = try optimize(
        \\@g = internal global i32 7
        \\@other = global i32 2
        \\@p = global ptr @other
        \\define i32 @f() {
        \\entry:
        \\  %v = load i32, ptr @g
        \\  ret i32 %v
        \\}
    , "globalopt");
    defer module.deinit();
    try expectReturn(module, 0, 7);
    try std.testing.expectEqual(@as(usize, 2), module.globals.items.len);
}

test "optimizer review: globalopt treats opaque instruction references as escapes" {
    for ([_][]const u8{
        "store i32 9, ptr getelementptr (i32, ptr @g, i64 0)",
        "%other = load i32, ptr getelementptr (i32, ptr @g, i64 0)",
    }) |reference| {
        const input = try std.fmt.allocPrint(std.testing.allocator,
            \\@g = internal global i32 1
            \\define i32 @f() {{
            \\entry:
            \\  {s}
            \\  %v = load i32, ptr @g
            \\  ret i32 %v
            \\}}
        , .{reference});
        defer std.testing.allocator.free(input);
        var module = try optimize(input, "globalopt");
        defer module.deinit();
        try std.testing.expectEqual(@as(usize, 1), module.globals.items.len);
        try std.testing.expect(module.functions.items[0].blocks.items[0].terminator.?.ret.value.?.eql(.{ .named = "v" }));
    }
}

test "early-cse remaps a PHI incoming edge from a later dominator subtree" {
    var module = try optimize(
        \\define i32 @pick(i32 %input, i1 %condition) {
        \\entry:
        \\  %base = and i32 %input, 255
        \\  br i1 %condition, label %arm, label %join
        \\join:
        \\  %x = phi i32 [ 1000, %entry ], [ %duplicate, %arm ]
        \\  ret i32 %x
        \\arm:
        \\  %duplicate = and i32 %input, 255
        \\  br label %join
        \\}
    , "early-cse");
    defer module.deinit();
    const f = module.functions.items[0];
    try std.testing.expect(f.blocks.items[2].instructions.items[0].removed);
    try std.testing.expect(f.blocks.items[1].instructions.items[0].kind.phi.incoming.items[1].value.eql(.{ .named = "base" }));
}

test "sccp joins executable values outside its folding repertoire" {
    const a = std.testing.allocator;
    for ([_]struct { ty: []const u8, operation: []const u8, other: []const u8 }{
        .{ .ty = "double", .operation = "fsub double -0.0, 1.0", .other = "1.0" },
        .{ .ty = "i64", .operation = "ptrtoint ptr @global to i64", .other = "7" },
    }) |case| {
        const text = try std.fmt.allocPrint(a,
            \\@global = global i32 3
            \\define {0s} @choose(i1 %c) {{
            \\entry:
            \\  br i1 %c, label %alt, label %join
            \\alt:
            \\  %v = {1s}
            \\  br label %join
            \\join:
            \\  %r = phi {0s} [ %v, %alt ], [ {2s}, %entry ]
            \\  ret {0s} %r
            \\}}
        , .{ case.ty, case.operation, case.other });
        defer a.free(text);
        var module = try optimize(text, "sccp");
        defer module.deinit();
        const joined = module.functions.items[0].blocks.items[2];
        try std.testing.expect(!joined.instructions.items[0].removed);
        try std.testing.expect(joined.terminator.?.ret.value.? == .named);
    }
}

test "mem2reg supplies PHI values on edges from unreachable blocks" {
    var module = try optimize(
        \\define i32 @pick(i1 %condition) {
        \\entry:
        \\  %p = alloca i32
        \\  store i32 7, ptr %p
        \\  br i1 %condition, label %alt, label %join
        \\alt:
        \\  store i32 9, ptr %p
        \\  br label %join
        \\dead:
        \\  br i1 %condition, label %join, label %join
        \\join:
        \\  %v = load i32, ptr %p
        \\  ret i32 %v
        \\}
    , "mem2reg");
    defer module.deinit();
    const f = module.functions.items[0];
    const phi = f.blocks.items[f.blockIndex("join").?].instructions.items[0].kind.phi;
    try std.testing.expectEqual(4, phi.incoming.items.len);
}

test "GVN splits edges from numbered blocks with valid unique local names" {
    var module = try optimize(
        \\define i32 @pick(i32 %x, i1 %a, i1 %b) {
        \\entry:
        \\  br i1 %a, label %0, label %1
        \\0:
        \\  %v = sub i32 %x, 1
        \\  br label %2
        \\1:
        \\  br i1 %b, label %2, label %other
        \\2:
        \\  %3 = sub i32 %x, 1
        \\  ret i32 %3
        \\other:
        \\  ret i32 0
        \\}
    , "gvn");
    defer module.deinit();
    const f = module.functions.items[0];
    try std.testing.expectEqual(6, f.blocks.items.len);
    for (f.blocks.items) |block| {
        try std.testing.expect(ir.identifiers.isValid(block.name));
        for (block.instructions.items) |inst| {
            if (inst.result) |name| try std.testing.expect(ir.identifiers.isValid(name));
        }
    }
}
