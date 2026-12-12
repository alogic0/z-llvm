//! A bounded reference interpreter for the integer @probe(i32, i32) tests.
//! No compiler imports. Unknown syntax, unmodeled memory and undefined
//! arithmetic never yield an expected value.
const std = @import("std");
const ir = @import("internal_ir/decode.zig");
const Width = ir.Width;
const Allocator = std.mem.Allocator;

pub const Program = struct {
    arena: std.heap.ArenaAllocator,
    functions: []const ir.Function,
    probe: usize,

    /// The caller may release the input text after parsing.
    pub fn parse(allocator: Allocator, source: []const u8) !Program {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const functions = try ir.decodeModule(arena.allocator(), source);
        const probe = ir.findFunction(functions, "probe") orelse return error.InvalidIR;
        const entry = functions[probe];
        if (entry.returns != 32 or entry.argc != 2 or entry.slots.items[0].width != 32 or
            entry.slots.items[1].width != 32) return error.InvalidIR;
        return .{ .arena = arena, .functions = functions, .probe = probe };
    }

    pub fn deinit(self: *Program) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn eval(self: *const Program, x: i32, y: i32) !i32 {
        var machine: Machine = .{ .functions = self.functions };
        const value = try machine.call(self.probe, &.{ @as(u32, @bitCast(x)), @as(u32, @bitCast(y)) }, 0);
        return @bitCast(@as(u32, @intCast(value)));
    }
};

pub fn evaluate(allocator: Allocator, source: []const u8, x: i32, y: i32) !i32 {
    var program = try Program.parse(allocator, source);
    defer program.deinit();
    return program.eval(x, y);
}

fn signed(bits: u64, width: Width) i64 {
    const shift: u6 = @intCast(64 - width);
    return @as(i64, @bitCast(bits << shift)) >> shift;
}

fn binary(op: ir.Alu, width: Width, a: u64, b: u64) !u64 {
    const result: u64 = switch (op) {
        .add => a +% b,
        .sub => a -% b,
        .mul => a *% b,
        .@"and" => a & b,
        .@"or" => a | b,
        .xor => a ^ b,
        .shl, .lshr, .ashr => blk: {
            if (b >= width) return error.UndefinedBehavior;
            const count: u6 = @intCast(b);
            if (op == .shl) break :blk a << count;
            if (op == .lshr) break :blk a >> count;
            break :blk @bitCast(signed(a, width) >> count);
        },
        .udiv, .urem => blk: {
            if (b == 0) return error.UndefinedBehavior;
            break :blk if (op == .udiv) a / b else a % b;
        },
        .sdiv, .srem => blk: {
            if (b == 0 or (a == (@as(u64, 1) << @intCast(width - 1)) and b == ir.mask(width)))
                return error.UndefinedBehavior;
            const lhs = signed(a, width);
            const rhs = signed(b, width);
            break :blk @bitCast(if (op == .sdiv) @divTrunc(lhs, rhs) else @rem(lhs, rhs));
        },
    };
    return result & ir.mask(width);
}

fn compare(predicate: ir.Predicate, width: Width, a: u64, b: u64) bool {
    return switch (predicate) {
        .eq => a == b,
        .ne => a != b,
        .ult => a < b,
        .ule => a <= b,
        .ugt => a > b,
        .uge => a >= b,
        .slt => signed(a, width) < signed(b, width),
        .sle => signed(a, width) <= signed(b, width),
        .sgt => signed(a, width) > signed(b, width),
        .sge => signed(a, width) >= signed(b, width),
    };
}

// Only scalar, non-escaping stack slots are admitted. Each access starts at
// byte zero. The low bits hold the initialized prefix in x86-64 byte order.
const Cell = struct {
    capacity: Width,
    alignment: u8,
    initialized: Width = 0,
    bits: u64 = 0,

    fn check(self: Cell, width: Width, alignment: u8) !void {
        if (width > self.capacity) return error.UndefinedBehavior;
        if (alignment > self.alignment) return error.UnsupportedIR;
    }

    fn store(self: *Cell, width: Width, alignment: u8, value: u64) !void {
        try self.check(width, alignment);
        self.bits = (self.bits & ~ir.mask(width)) | value;
        self.initialized = @max(self.initialized, width);
    }

    fn load(self: Cell, width: Width, alignment: u8) !u64 {
        try self.check(width, alignment);
        if (self.initialized < width) return error.UndefinedBehavior;
        return self.bits & ir.mask(width);
    }
};

const ExecutionError = error{ InvalidIR, UnsupportedIR, UndefinedBehavior, ResourceLimit, StepLimit };
const Machine = struct {
    functions: []const ir.Function,
    remaining: usize = 8192,
    active: u32 = 0,

    fn call(self: *Machine, index: usize, args: []const u64, depth: usize) ExecutionError!u64 {
        if (depth == 16) return error.ResourceLimit;
        const f = self.functions[index];
        const bit = @as(u32, 1) << @intCast(index);
        if (f.norecurse and self.active & bit != 0) return error.UndefinedBehavior;
        const caller = self.active;
        self.active |= bit;
        defer self.active = caller;
        var locals: [ir.max_slots]u64 = undefined;
        @memcpy(locals[0..args.len], args);
        var objects: [ir.max_slots]Cell = undefined;
        var incoming: [ir.max_slots]u64 = undefined;
        var block: usize = 0;
        var previous: ?usize = null;
        while (true) {
            const instructions = f.blocks.items[block].instructions.items;
            if (instructions.len > self.remaining) return error.StepLimit;
            self.remaining -= instructions.len;
            // All PHIs observe the predecessor's register file. In particular,
            // a loop may swap two registers on the same edge.
            var count: usize = 0;
            for (instructions) |ins| {
                if (ins.kind != .phi) break;
                for (ins.kind.phi) |edge| {
                    if (edge.from == previous) {
                        incoming[count] = edge.value.read(&locals);
                        break;
                    }
                } else return error.InvalidIR;
                count += 1;
            }
            for (instructions[0..count], 0..) |ins, i| locals[ins.result.?] = incoming[i];
            for (instructions[count..]) |ins| {
                const a = ins.args[0].read(&locals);
                const b = ins.args[1].read(&locals);
                const value: u64 = switch (ins.kind) {
                    .phi => unreachable,
                    .ret => return a,
                    .jump => |target| {
                        previous = block;
                        block = if (target.no != null and a == 0) target.no.? else target.yes;
                        break;
                    },
                    .alu => |op| try binary(op, ins.width, a, b),
                    .cmp => |pred| @intFromBool(compare(pred, ins.width, a, b)),
                    .select => if (a != 0) b else ins.args[2].read(&locals),
                    .cast => |cast| blk: {
                        const width = f.slots.items[ins.result.?].width;
                        const extended: u64 = if (cast == .sext) @bitCast(signed(a, ins.width)) else a;
                        break :blk extended & ir.mask(width);
                    },
                    .call => |callee| blk: {
                        var values: [ir.max_arguments]u64 = undefined;
                        for (values[0..callee.count], ins.args[0..callee.count]) |*v, operand| v.* = operand.read(&locals);
                        break :blk try self.call(callee.index, values[0..callee.count], depth + 1);
                    },
                    .alloca => |alignment| blk: {
                        objects[ins.result.?] = .{ .capacity = ins.width, .alignment = alignment };
                        break :blk ins.result.?;
                    },
                    .load => |alignment| try objects[a].load(ins.width, alignment),
                    .store => |alignment| {
                        try objects[b].store(ins.width, alignment, a);
                        continue;
                    },
                };
                locals[ins.result.?] = value;
            } else return error.InvalidIR;
        }
    }
};

const prefix = "define i32 @probe(i32 %x, i32 %y) { entry: ";
const testing = std.testing;

test "modular i4 arithmetic and comparisons agree with widened arithmetic for every input" {
    const source = prefix ++
        \\%lhs = trunc i32 %x to i4
        \\%rhs = trunc i32 %y to i4
        \\%r = add i4 %lhs, %rhs
        \\%a = sext i4 %r to i32
        \\%b = zext i4 %r to i32
        \\%lt = icmp slt i4 %lhs, %rhs
        \\%result = select i1 %lt, i32 %a, i32 %b
        \\ret i32 %result }
    ;
    var program = try Program.parse(testing.allocator, source);
    defer program.deinit();
    for (0..16) |i| for (0..16) |j| {
        const x = @as(i32, @intCast(i)) - 8;
        const y = @as(i32, @intCast(j)) - 8;
        const sum = @mod(x + y, 16);
        const expected = if (x < y and sum >= 8) sum - 16 else sum;
        try testing.expectEqual(expected, try program.eval(x, y));
    };
}

test "unknown semantics, malformed SSA and invalid operand widths have no executable result" {
    const invalid = [_][]const u8{
        prefix ++ "%v = add i8 %x, 1 ret i32 0 }",
        prefix ++ "%v = add i32 %later, 1 %later = add i32 %x, 1 ret i32 %v }",
        prefix ++ "%v = add i32 %x, 1 %v = sub i32 %x, 1 ret i32 %v }",
        prefix ++ "br i1 true, label %left, label %right left: %v = add i32 %x, 1 ret i32 %v right: ret i32 %v }",
        prefix ++ "br label %end end: %v = phi i32 [ 0, %entry ], [ 1, %entry ] ret i32 %v }",
        prefix ++ "br i1 false, label %left, label %end left: br label %end end: %v = phi i32 [ %x, %left ] ret i32 %v }",
        prefix ++ "%v = call i32 @missing(i32 %x) ret i32 %v }",
        prefix ++ "%a = trunc i32 %x to i64 ret i32 0 }",
    };
    for (invalid) |source| try testing.expectError(error.InvalidIR, evaluate(testing.allocator, source, 1, 2));
    try testing.expectError(error.UnsupportedIR, evaluate(testing.allocator, prefix ++ "ret i32 undef }", 0, 0));
    try testing.expectError(error.UnsupportedIR, evaluate(testing.allocator, prefix ++ "%v = add nsw i32 %x, 1 ret i32 %v }", 0, 0));
}

test "simultaneous loop PHIs, bounded execution and division toward zero" {
    const source = prefix ++
        \\br label %loop
        \\loop:
        \\%i = phi i32 [ 0, %entry ], [ %n, %loop ]
        \\%a = phi i32 [ %x, %entry ], [ %b, %loop ]
        \\%b = phi i32 [ %y, %entry ], [ %a, %loop ]
        \\%n = add i32 %i, 1
        \\%done = icmp eq i32 %i, 1
        \\br i1 %done, label %exit, label %loop
        \\exit:
        \\%d = sdiv i32 %b, 8
        \\ret i32 %d }
    ;
    try testing.expectEqual(@as(i32, -1), try evaluate(testing.allocator, source, -9, 33));
    try testing.expectError(error.StepLimit, evaluate(testing.allocator, prefix ++ "br label %loop loop: br label %loop }", 0, 0));
    try testing.expectError(error.ResourceLimit, evaluate(testing.allocator, prefix ++ "%r = call i32 @probe(i32 %x, i32 %y) ret i32 %r }", 0, 0));
}

test "bounded initialized stack objects and invalid arithmetic" {
    const slot = prefix ++ "%s = alloca [1 x i32], align 4 ";
    const read = "%v = load i32, ptr %s, align 4 ret i32 %v }";
    try testing.expectEqual(@as(i32, 0x1234abcd), try evaluate(testing.allocator, slot ++
        "store i32 %x, ptr %s, align 4 store i16 43981, ptr %s, align 2 " ++ read, 0x12340000, 0));
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, slot ++ "store i8 0, ptr %s " ++ read, 0, 0));
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, slot ++ "store i64 0, ptr %s, align 4 " ++ read, 0, 0));
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, prefix ++ "%r = sdiv i32 %x, %y ret i32 %r }", std.math.minInt(i32), -1));
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, prefix ++ "%r = srem i32 %x, %y ret i32 %r }", 7, 0));
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, prefix ++ "%r = lshr i32 %x, %y ret i32 %r }", 1, 32));
}

test "optimized branch fixture distinguishes signed-comparison and PHI mutations without codegen" {
    const a = testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "test/behavioral/arguments_branches.ll", a, .limited(4096));
    defer a.free(text);
    // This fixture's release-o3 body stays unchanged. Include its emitted
    // function attribute group so that this test exercises the optimized form.
    const tagged = try std.mem.replaceOwned(u8, a, text, ") {", ") #0 {");
    defer a.free(tagged);
    const enhanced = try std.mem.concat(a, u8, &.{ tagged, "\nattributes #0 = { nofree norecurse nosync nounwind memory(none) }\n" });
    defer a.free(enhanced);
    const inverted = try std.mem.replaceOwned(u8, a, enhanced, "icmp slt", "icmp sgt");
    defer a.free(inverted);
    const stale = try std.mem.replaceOwned(u8, a, enhanced, "[ %a, %neg ]", "[ %x, %neg ]");
    defer a.free(stale);

    // -9/8 truncates toward zero. A sign inversion takes the logical shift
    // of 0xfffffff7 instead. The stale PHI gives us the original dividend.
    try testing.expectEqual(@as(i32, -1), try evaluate(a, enhanced, -9, 0));
    try testing.expectEqual(@as(i32, 536870910), try evaluate(a, inverted, -9, 0));
    try testing.expectEqual(@as(i32, -9), try evaluate(a, stale, -9, 0));
    try testing.expectEqual(@as(i32, 4), try evaluate(a, stale, 24, 1));
}

pub const optimizer_fixture = "test/opt/inputs/optimizer_correctness.ll";

/// Interpret the five supported integer regressions in the original module
/// and in each serialized pipeline result. Keep their attribute declarations.
pub fn checkOptimizerIntegers(a: Allocator, text: []const u8, folded: bool) !usize {
    const rows = [_]struct { signature: []const u8, conversion: []const u8, expected: i32 }{
        .{ .signature = "i8 @signed_div()", .conversion = "%r = sext i8 %v to i32 ret i32 %r", .expected = -1 },
        .{ .signature = "i8 @signed_rem()", .conversion = "%r = sext i8 %v to i32 ret i32 %r", .expected = -1 },
        .{ .signature = "i32 @signed_compare_bitpattern()", .conversion = "ret i32 %v", .expected = 1 },
        .{ .signature = "i32 @equal_compare_bitpattern()", .conversion = "ret i32 %v", .expected = 1 },
        .{ .signature = "i64 @unsigned_spelling_mul()", .conversion = "%r = trunc i64 %v to i32 ret i32 %r", .expected = 1 },
    };
    for (rows) |row| {
        const marker = try std.mem.concat(a, u8, &.{ "define ", row.signature });
        defer a.free(marker);
        if (std.mem.count(u8, text, marker) != 1) return error.MissingFixture;
        const pos = std.mem.indexOf(u8, text, marker).?;
        const end = std.mem.indexOfScalarPos(u8, text, pos, '}') orelse return error.MissingFixture;
        const function = text[pos .. end + 1];
        const body = std.mem.indexOfScalar(u8, function, '{') orelse return error.MissingFixture;
        var attributes: []const u8 = "";
        if (std.mem.indexOfScalar(u8, function[0..body], '#')) |start| {
            const group = std.mem.trimEnd(u8, function[start..body], " \t");
            const label = try std.mem.concat(a, u8, &.{ "attributes ", group, " =" });
            defer a.free(label);
            const declaration = std.mem.indexOf(u8, text, label) orelse return error.MissingAttributes;
            attributes = std.mem.sliceTo(text[declaration..], '\n');
        }
        if (folded and std.mem.indexOfScalar(u8, function[body..], '=') != null) return error.MissedIntegerFold;
        const source = try std.mem.concat(a, u8, &.{ prefix, "%v = call ", row.signature, " ", row.conversion, " }\n", function, "\n", attributes });
        defer a.free(source);
        if (row.expected != try evaluate(a, source, 0, 0)) return error.IncorrectIntegerFold;
    }
    return rows.len;
}

test "historical integer optimizer regressions evaluate using the declared bit width" {
    const a = testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, optimizer_fixture, a, .limited(1024 * 1024));
    defer a.free(text);
    try testing.expectEqual(5, try checkOptimizerIntegers(a, text, false));
    try testing.expectError(error.MissedIntegerFold, checkOptimizerIntegers(a, text, true));
    const altered = try std.mem.replaceOwned(u8, a, text, "sdiv i8 %t, 2", "sdiv i8 %t, 3");
    defer a.free(altered);
    try testing.expectError(error.IncorrectIntegerFold, checkOptimizerIntegers(a, altered, false));
}

test "reject invalid names, duplicate labels, malformed edges and mismatched calls at parse time" {
    const bad = [_][]const u8{
        prefix ++ "ret i32 %missing }",
        prefix ++ "ret i32 0 %extra = add i32 1, 2 }",
        prefix ++ "%entry = add i32 %x, 1 ret i32 %entry }",
        prefix ++ "%0 = add i32 %x, 1 %00 = add i32 %y, 1 ret i32 %00 }",
        prefix ++ "br label %loop loop: br label %entry }",
        prefix ++ "br label %none }",
        prefix ++ "br label %left left: ret i32 0 left: ret i32 1 }",
        prefix ++ "br i1 %x, label %left, label %right left: ret i32 %x right: ret i32 %y }",
        prefix ++ "br label %b b: %v = add i32 %x, 1 %p = phi i32 [ %x, %entry ] ret i32 %p }",
        prefix ++ "br i1 true, label %a, label %b a: %v = add i32 %x, 1 br label %b b: %r = phi i32 [ %v, %entry ], [ %x, %a ] ret i32 %r }",
        prefix ++ "%c = call i32 @other(i8 2) ret i32 %c } define i32 @other(i32 %p) { ret i32 %p }",
        prefix ++ "%c = call i32 @other(i32 2) ret i32 %c } define i32 @other() { ret i32 0 }",
        prefix ++ "ret i32 0 } define i32 @probe(i32 %a, i32 %b) { ret i32 1 }",
        prefix ++ "ret i32 0",
        prefix ++ "ret i32 4294967296 }",
        prefix ++ "ret i32 -2147483649 }",
        prefix ++ "%s = alloca i32, align 3 ret i32 0 }",
        "define i32 @probe(i32 %x, i32 %y) #0 { ret i32 0 }",
        "define i32 @probe(i32 %x, i32 %x) { ret i32 0 }",
    };
    for (bad) |source| try testing.expectError(error.InvalidIR, Program.parse(testing.allocator, source));
}

test "unknown flags and poisoned results never produce expected values" {
    const unsupported = [_][]const u8{
        prefix ++ "%a = add nuw i32 %x, 1 ret i32 %a }",
        prefix ++ "%a = sdiv exact i32 %x, 2 ret i32 %a }",
        prefix ++ "%a = freeze i32 %x ret i32 %a }",
        prefix ++ "%a = trunc i32 %x to i8 %b = zext nneg i8 %a to i32 ret i32 %b }",
        prefix ++ "%a = add i32 %x, poison ret i32 %a }",
        prefix ++ "%a = add i128 0, 1 ret i32 0 }",
        "define i32 @probe(i32 %x, i32 %y) #0 { ret i32 0 } attributes #0 = { noreturn }",
    };
    for (unsupported) |source| try testing.expectError(error.UnsupportedIR, Program.parse(testing.allocator, source));
    const recursive = "define i32 @probe(i32 %x, i32 %y) #1 { %r = call i32 @probe(i32 %x, i32 %y) ret i32 %r } attributes #1 = { norecurse }";
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, recursive, 0, 0));
}
