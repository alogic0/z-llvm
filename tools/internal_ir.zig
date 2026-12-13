//! Bounded integer interpreter for the behavioral, generated and optimizer tests.
//! No compiler imports. Unknown syntax, unmodeled memory and undefined
//! arithmetic never yield an expected value.
const std = @import("std");
const ir = @import("internal_ir/decode.zig");
const Width = ir.Width;
const Allocator = std.mem.Allocator;
pub const Value = struct {
    width: Width,
    bits: u128,

    pub fn pointer(bits: u128) Value {
        return .{ .width = 0, .bits = bits };
    }
    pub fn word(n: i32) Value {
        return .{ .width = 32, .bits = @as(u32, @bitCast(n)) };
    }
};

pub const Program = struct {
    arena: std.heap.ArenaAllocator,
    functions: []const ir.Function,
    globals: []const ir.Global,
    probe: usize,

    /// The caller may release the input text after parsing.
    pub fn decode(allocator: Allocator, source: []const u8) !Program {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const module = try ir.decodeModule(arena.allocator(), source);
        return .{ .arena = arena, .functions = module.functions, .globals = module.globals, .probe = module.functions.len };
    }

    pub fn parse(allocator: Allocator, source: []const u8) !Program {
        var program = try decode(allocator, source);
        errdefer program.deinit();
        program.probe = ir.findFunction(program.functions, "probe") orelse return error.InvalidIR;
        const entry = program.functions[program.probe];
        if (entry.returns != 32 or entry.argc != 2 or entry.slots.items[0].width != 32 or
            entry.slots.items[1].width != 32) return error.InvalidIR;
        return program;
    }

    pub fn deinit(self: *Program) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn eval(self: *const Program, x: i32, y: i32) !i32 {
        if (self.probe >= self.functions.len) return error.InvalidIR;
        var machine = try Machine.init(self);
        const value = try machine.call(self.probe, &.{ @as(u32, @bitCast(x)), @as(u32, @bitCast(y)) }, 0);
        return @bitCast(@as(u32, @intCast(value)));
    }

    pub fn function(self: *const Program, name: []const u8) !ir.Function {
        return self.functions[ir.findFunction(self.functions, name) orelse return error.MissingFixture];
    }

    pub fn isFolded(self: *const Program, name: []const u8) !bool {
        const f = try self.function(name);
        if (f.blocks.items.len != 1) return false;
        const list = f.blocks.items[0].instructions.items;
        return list.len == 1 and list[0].kind == .ret and list[0].args[0] == .immediate;
    }

    pub fn global(self: *const Program, name: []const u8) !u128 {
        for (self.globals, 0..) |g, i| if (std.mem.eql(u8, g.name, name)) return ir.address(i);
        return error.MissingGlobal;
    }
};

pub fn evaluate(allocator: Allocator, source: []const u8, x: i32, y: i32) !i32 {
    var program = try Program.parse(allocator, source);
    defer program.deinit();
    return program.eval(x, y);
}

fn signed(bits: u128, width: Width) i128 {
    const shift: u7 = @intCast(128 - width);
    return @as(i128, @bitCast(bits << shift)) >> shift;
}

fn binary(op: ir.Alu, width: Width, a: u128, b: u128) !u128 {
    const result: u128 = switch (op) {
        .add => a +% b,
        .sub => a -% b,
        .mul => a *% b,
        .@"and" => a & b,
        .@"or" => a | b,
        .xor => a ^ b,
        .shl, .lshr, .ashr => blk: {
            if (b >= width) return error.UndefinedBehavior;
            const count: u7 = @intCast(b);
            if (op == .shl) break :blk a << count;
            if (op == .lshr) break :blk a >> count;
            break :blk @bitCast(signed(a, width) >> count);
        },
        .udiv, .urem => blk: {
            if (b == 0) return error.UndefinedBehavior;
            break :blk if (op == .udiv) a / b else a % b;
        },
        .sdiv, .srem => blk: {
            if (b == 0 or (a == (@as(u128, 1) << @intCast(width - 1)) and b == ir.mask(width)))
                return error.UndefinedBehavior;
            const lhs = signed(a, width);
            const rhs = signed(b, width);
            break :blk @bitCast(if (op == .sdiv) @divTrunc(lhs, rhs) else @rem(lhs, rhs));
        },
    };
    return result & ir.mask(width);
}

fn compare(predicate: ir.Predicate, width: Width, a: u128, b: u128) bool {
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

// Bounded x86-64 little-endian storage. A pointer cell carries an object
// identity, never a host address. Reject type punning through pointer cells.
const Cell = struct {
    bytes: u8,
    alignment: u8,
    immutable: bool = false,
    pointer: bool = false,
    initialized: u128 = 0,
    bits: u128 = 0,

    fn shift(self: *const Cell, ptr: u128, width: Width, alignment: u8) !u7 {
        const offset: u64 = @truncate(ptr);
        if (self.pointer != (width == 0)) return error.UnsupportedIR;
        const size = if (self.pointer) @as(u8, 8) else width / 8;
        if (size > self.bytes or offset > self.bytes - size) return error.UndefinedBehavior;
        if (offset % alignment != 0) return error.UndefinedBehavior;
        if (self.alignment < alignment) return error.UnsupportedIR;
        return @intCast(offset * 8);
    }

    fn store(self: *Cell, ptr: u128, width: Width, alignment: u8, value: u128) !void {
        if (self.immutable) return error.UndefinedBehavior;
        const count = try self.shift(ptr, width, alignment);
        const mask = if (width == 0) std.math.maxInt(u128) else ir.mask(width) << count;
        self.bits = (self.bits & ~mask) | (value << count);
        self.initialized |= mask;
    }

    fn load(self: *const Cell, ptr: u128, width: Width, alignment: u8) !u128 {
        const count = try self.shift(ptr, width, alignment);
        const mask = if (width == 0) std.math.maxInt(u128) else ir.mask(width) << count;
        if (self.initialized & mask != mask) return error.UndefinedBehavior;
        return (self.bits & mask) >> count;
    }
};

const ExecutionError = error{ InvalidIR, UnsupportedIR, UndefinedBehavior, ResourceLimit, StepLimit };
pub const Machine = struct {
    functions: []const ir.Function,
    remaining: usize = 8192,
    active: u32 = 0,
    objects: [ir.max_slots]Cell = undefined,
    used: usize = 0,
    calls: [16][2]i32 = @splat(.{ 0, 0 }),
    call_count: usize = 0,
    // Local IR calls take integer arguments only, so callees cannot access
    // their callers' stack. Global effects still propagate through calls.
    global_access: ir.Access = .readwrite,

    pub fn init(program: *const Program) !Machine {
        var m = Machine{ .functions = program.functions };
        for (program.globals) |g| {
            _ = try m.alloc(.{
                .bytes = if (g.width == 0) 8 else g.width / 8,
                .alignment = g.alignment,
                .pointer = g.width == 0,
                .immutable = g.immutable,
                .initialized = std.math.maxInt(u128),
                .bits = g.initial.?,
            });
        }
        return m;
    }

    fn alloc(self: *Machine, new: Cell) !u128 {
        if (self.used == self.objects.len) return error.ResourceLimit;
        self.objects[self.used] = new;
        defer self.used += 1;
        return ir.address(self.used);
    }

    fn object(self: *Machine, ptr: u128) !*Cell {
        const id = ptr >> 64;
        if (id >= self.used) return error.UndefinedBehavior;
        return &self.objects[@intCast(id)];
    }

    const Origin = enum { other, argument, readonly };

    fn origin(operand: ir.Value, origins: []const Origin) Origin {
        return if (operand == .local) origins[operand.local] else .other;
    }

    fn access(self: *Machine, ptr: u128, base: usize, permission: ir.Access, source: Origin, write: bool) !*Cell {
        const id = ptr >> 64;
        if (id < base) {
            const allowed = if (source == .other) self.global_access else permission;
            if (allowed == .none or (write and (allowed == .read or source == .readonly))) return error.UndefinedBehavior;
        }
        return self.object(ptr);
    }

    pub fn words(self: *Machine, initial: []const i32) !u128 {
        if (initial.len == 0 or initial.len > 4) return error.ResourceLimit;
        const base = try self.alloc(.{ .bytes = @intCast(4 * initial.len), .alignment = 4 });
        for (initial, 0..) |v, i| try self.store(base + 4 * i, Value.word(v));
        return base;
    }

    pub fn store(self: *Machine, ptr: u128, value: Value) !void {
        if (value.width != 32 and value.width != 0) return error.UnsupportedIR;
        try (try self.object(ptr)).store(ptr, value.width, 1, value.bits);
    }

    pub fn loadWord(self: *Machine, ptr: u128) !i32 {
        return @bitCast(@as(u32, @intCast(try (try self.object(ptr)).load(ptr, 32, 4))));
    }

    pub fn loadPointer(self: *Machine, ptr: u128) !u128 {
        return (try self.object(ptr)).load(ptr, 0, 8);
    }

    pub fn invoke(self: *Machine, name: []const u8, args: []const Value) !Value {
        const index = ir.findFunction(self.functions, name) orelse return error.MissingFixture;
        const f = self.functions[index];
        if (f.argc != args.len) return error.InvalidSignature;
        var bits: [ir.max_arguments]u128 = undefined;
        for (args, 0..) |arg, i| {
            if (arg.width != f.slots.items[i].width) return error.InvalidSignature;
            if (arg.width != 0 and arg.bits > ir.mask(arg.width)) return error.InvalidArgument;
            bits[i] = arg.bits;
        }
        return .{ .width = f.returns, .bits = try self.call(index, bits[0..args.len], 0) };
    }

    fn call(self: *Machine, index: usize, args: []const u128, depth: usize) ExecutionError!u128 {
        if (depth == 16) return error.ResourceLimit;
        const f = self.functions[index];
        if (f.observer) {
            if (self.global_access != .readwrite) return error.UndefinedBehavior;
            if (self.call_count == self.calls.len) return error.ResourceLimit;
            const pair = &self.calls[self.call_count];
            for (pair, args) |*item, arg| item.* = @bitCast(@as(u32, @intCast(arg)));
            self.call_count += 1;
            const sum = std.math.add(i32, pair[0], pair[1]) catch return error.UndefinedBehavior;
            return @as(u32, @bitCast(sum));
        }
        const base = self.used;
        defer self.used = base;
        const inherited = self.global_access;
        defer self.global_access = inherited;
        self.global_access = switch (f.access) {
            .none, .argmem => .none,
            .read => if (inherited == .none) .none else .read,
            .readwrite => inherited,
        };
        const bit = @as(u32, 1) << @intCast(index);
        if (f.norecurse and self.active & bit != 0) return error.UndefinedBehavior;
        const caller = self.active;
        self.active |= bit;
        defer self.active = caller;
        var locals: [ir.max_slots]u128 = undefined;
        @memcpy(locals[0..args.len], args);
        var origins: [ir.max_slots]Origin = @splat(.other);
        for (0..args.len) |i| {
            if (f.slots.items[i].width == 0) origins[i] = if (f.readonly[i]) .readonly else .argument;
        }
        var incoming: [ir.max_slots]u128 = undefined;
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
                const value: u128 = switch (ins.kind) {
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
                        const extended: u128 = if (cast == .sext) @bitCast(signed(a, ins.width)) else a;
                        break :blk extended & ir.mask(width);
                    },
                    .call => |callee| blk: {
                        var values: [ir.max_arguments]u128 = undefined;
                        for (values[0..callee.count], ins.args[0..callee.count]) |*v, operand| v.* = operand.read(&locals);
                        break :blk try self.call(callee.index, values[0..callee.count], depth + 1);
                    },
                    .alloca => |alignment| try self.alloc(.{ .bytes = ins.width / 8, .alignment = alignment }),
                    .gep => |width| blk: {
                        origins[ins.result.?] = origin(ins.args[0], &origins);
                        const delta: u64 = @truncate(@as(u128, @bitCast(signed(b, width))));
                        const offset: u64 = @truncate(a);
                        break :blk (a & ~ir.mask(64)) | (offset +% delta *% (ins.width / 8));
                    },
                    .load => |alignment| try (try self.access(a, base, f.access, origin(ins.args[0], &origins), false)).load(a, ins.width, alignment),
                    .store => |alignment| {
                        // A stack address must never survive its frame.
                        if (ins.width == 0 and a >> 64 >= base) return error.UnsupportedIR;
                        try (try self.access(b, base, f.access, origin(ins.args[1], &origins), true)).store(b, ins.width, alignment, a);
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

// The first five checks are also part of the generated program suite.
pub const folds = [_]struct { name: []const u8, expected: Value }{
    .{ .name = "signed_div", .expected = .{ .width = 8, .bits = 255 } },
    .{ .name = "signed_rem", .expected = .{ .width = 8, .bits = 255 } },
    .{ .name = "signed_compare_bitpattern", .expected = Value.word(1) },
    .{ .name = "equal_compare_bitpattern", .expected = Value.word(1) },
    .{ .name = "unsigned_spelling_mul", .expected = .{ .width = 64, .bits = 1 } },
    .{ .name = "wide_mul", .expected = .{ .width = 128, .bits = 0 } },
    .{ .name = "wide_add", .expected = .{ .width = 128, .bits = 1 << 127 } },
    .{ .name = "wide_sub", .expected = .{ .width = 128, .bits = (1 << 127) - 1 } },
    .{ .name = "unsigned_compare_wide", .expected = Value.word(1) },
};

pub fn checkOptimizerIntegers(a: Allocator, text: []const u8, folded: bool) !usize {
    var program = try Program.decode(a, text);
    defer program.deinit();
    const rows = folds[0..5];
    for (rows) |row| {
        if (folded and !try program.isFolded(row.name)) return error.MissedIntegerFold;
        var m = try Machine.init(&program);
        const answer = try m.invoke(row.name, &.{});
        if (!std.meta.eql(answer, row.expected)) return error.IncorrectIntegerFold;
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
        prefix ++ "%a = add i129 0, 1 ret i32 0 }",
        "define i32 @probe(i32 %x, i32 %y) #0 { ret i32 0 } attributes #0 = { noreturn }",
    };
    for (unsupported) |source| try testing.expectError(error.UnsupportedIR, Program.parse(testing.allocator, source));
    const recursive = "define i32 @probe(i32 %x, i32 %y) #1 { %r = call i32 @probe(i32 %x, i32 %y) ret i32 %r } attributes #1 = { norecurse }";
    try testing.expectError(error.UndefinedBehavior, evaluate(testing.allocator, recursive, 0, 0));
}

test "declared widths include bit 32 and both signed endpoints at 128 bits" {
    const text =
        \\define i64 @product() { ret i64 4294967297 }
        \\define i128 @largest() { ret i128 340282366920938463463374607431768211455 }
        \\define i128 @lowest() { ret i128 -170141183460469231731687303715884105728 }
        \\define i128 @rot() { %v = shl i128 1, 127 ret i128 %v }
    ;
    var p = try Program.decode(testing.allocator, text);
    defer p.deinit();
    var m = try Machine.init(&p);
    try testing.expectEqual(Value{ .width = 64, .bits = 4294967297 }, try m.invoke("product", &.{}));
    try testing.expectEqual(Value{ .width = 128, .bits = std.math.maxInt(u128) }, try m.invoke("largest", &.{}));
    for ([_][]const u8{ "lowest", "rot" }) |name| {
        try testing.expectEqual(Value{ .width = 128, .bits = 1 << 127 }, try m.invoke(name, &.{}));
    }
    try testing.expectError(error.InvalidIR, Program.decode(testing.allocator, "define i128 @v(){ret i128 -170141183460469231731687303715884105729}"));
    try testing.expectError(error.InvalidIR, Program.decode(testing.allocator, "define i128 @v(){ret i128 340282366920938463463374607431768211456}"));
}

test "object identities survive forward references, indexed loads and namespace collisions" {
    const text =
        \\@p = global ptr @cell
        \\@cell = internal global i32 1
        \\define i32 @pick(ptr %cell, i32 %index) {
        \\  %p = load ptr, ptr @p
        \\  store i32 11, ptr %p
        \\  %a = load i32, ptr @cell
        \\  %slot = getelementptr i32, ptr %cell, i32 %index
        \\  %b = load i32, ptr %slot
        \\  %result = add i32 %a, %b
        \\  ret i32 %result
        \\}
    ;
    var p = try Program.decode(testing.allocator, text);
    defer p.deinit();
    var m = try Machine.init(&p);
    const array = Value.pointer(try m.words(&.{ 20, 31 }));
    try testing.expectEqual(Value.word(42), try m.invoke("pick", &.{ array, Value.word(1) }));
    try testing.expectEqual(11, try m.loadWord(try p.global("cell")));
    for ([_]i32{ -1, 2 }) |index| try testing.expectError(error.UndefinedBehavior, m.invoke("pick", &.{ array, Value.word(index) }));
    try testing.expectError(error.InvalidSignature, m.invoke("pick", &.{ Value.word(0), Value.word(0) }));
    try testing.expectError(error.InvalidIR, Program.decode(testing.allocator, "@p = global ptr @absent"));
    try testing.expectError(error.InvalidIR, Program.decode(testing.allocator, "@p = global i32 0 @p = global i32 2"));
    try testing.expectError(error.InvalidIR, Program.decode(testing.allocator, "@p = global i32 0 define i32 @p(){ret i32 0}"));
}

test "memory permissions constrain indexed arguments and nested global effects" {
    const source =
        \\@cell = internal global i32 1
        \\define i32 @write(ptr readonly captures(none) %p) {
        \\  %q = getelementptr i32, ptr %p, i32 1
        \\  store i32 2, ptr %q
        \\  ret i32 0
        \\}
        \\define i32 @read(ptr %p) #0 {
        \\  %q = getelementptr i32, ptr %p, i32 1
        \\  %v = load i32, ptr %q
        \\  ret i32 %v
        \\}
        \\define i32 @store() { store i32 2, ptr @cell ret i32 0 }
        \\define i32 @outer() #1 { %v = call i32 @store() ret i32 %v }
        \\attributes #0 = { memory(argmem: readwrite) }
        \\attributes #1 = { memory(read) }
    ;
    var p = try Program.decode(testing.allocator, source);
    defer p.deinit();
    var m = try Machine.init(&p);
    const base = Value.pointer(try m.words(&.{ 5, 6 }));
    try testing.expectError(error.UndefinedBehavior, m.invoke("write", &.{base}));
    try testing.expectEqual(Value.word(6), try m.invoke("read", &.{base}));
    try testing.expectError(error.UndefinedBehavior, m.invoke("outer", &.{}));
    try testing.expectEqual(@as(i32, 1), try m.loadWord(try p.global("cell")));
}
