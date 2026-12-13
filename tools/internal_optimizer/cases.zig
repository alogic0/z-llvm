//! Independent inputs and answers from optimizer_correctness_harness.c.
//! The observer records arguments separately from the sum the C harness checks.
const std = @import("std");
const ir = @import("../internal_ir.zig");
const Value = ir.Value;
const word = Value.word;
const pointer = Value.pointer;
const S = []const u8;
const Function = enum {
    signed_div,
    signed_rem,
    signed_compare_bitpattern,
    equal_compare_bitpattern,
    unsigned_spelling_mul,
    wide_mul,
    wide_add,
    wide_sub,
    unsigned_compare_wide,
    global_local_name_collision,
    cse_sibling,
    cse_join,
    cse_loop,
    licm_counter,
    licm_load,
    sccp_loop_argument,
    global_indirect_write,
};

pub const Key = struct {
    function: Function,
    input: i32 = 0,
    rebound: bool = false,
};

pub const pipeline_names = [_]S{ "original", "early-cse,instcombine,licm,sccp,globalopt", "release-o3" };
pub const original_count = 34;
pub const rebound = Key{ .function = .global_indirect_write, .input = -3, .rebound = true };
pub const keys = blk: {
    var all: [original_count + 1]Key = undefined;
    var at: usize = 0;
    for (std.enums.values(Function)) |f| {
        const inputs: []const i32 = switch (f) {
            .global_local_name_collision => &.{9},
            .cse_sibling, .cse_join => &.{ 0, 1 },
            .cse_loop, .licm_load, .licm_counter, .sccp_loop_argument => &.{ 1, 2, 3, 4 },
            .global_indirect_write => &.{ -3, -6, -9, -12 },
            else => &.{0},
        };
        for (inputs) |input| {
            all[at] = .{ .function = f, .input = input };
            at += 1;
        }
    }
    if (at != original_count) @compileError("optimizer fixture invocation count changed");
    all[at] = rebound;
    break :blk all;
};

pub const Observation = struct {
    result: Value,
    memory: [4]i32 = @splat(0),
    escaped_cell: i32 = 1,
    pointer_intact: bool = true,
    calls: [16][2]i32 = @splat(.{ 0, 0 }),
    count: usize = 0,

    pub fn write(self: *const Observation, out: *std.Io.Writer, key: Key) !void {
        const words: usize = switch (key.function) {
            .licm_load => 4,
            .global_local_name_collision, .cse_loop, .cse_join, .cse_sibling => 1,
            .global_indirect_write => @intFromBool(key.rebound),
            else => 0,
        };
        try out.print("i{d}:0x{x},escaped={d},memory={any},pointer_intact={},calls={any}", .{ self.result.width, self.result.bits, self.escaped_cell, self.memory[0..words], self.pointer_intact, self.calls[0..self.count] });
    }
};
pub const Row = struct { key: Key, observed: Observation };
pub const Rows = [keys.len]Row;

const initial = [_]i32{ 7, -8, 123, -456 };

pub fn expected(key: Key) Observation {
    const n = key.input;
    var result: Observation = .{ .result = undefined };
    switch (key.function) {
        .global_local_name_collision => {
            result.memory[0] = 9;
            result.result = word(10);
        },
        .cse_sibling, .cse_join => {
            result.memory[0] = if (n == 0) 1 else 2;
            result.result = word(result.memory[0]);
        },
        .cse_loop => {
            result.memory[0] = 2;
            result.result = word(if (n == 1) 1 else 2);
        },
        .licm_counter => result.result = word(n),
        .licm_load => {
            result.memory = .{ 99, -8, 123, -456 };
            result.result = word(initial[@intCast(n - 1)]);
        },
        .sccp_loop_argument => {
            result.count = @intCast(n);
            for (0..result.count) |i| result.calls[i] = .{ @intCast(i), 7 };
            result.result = word(n + 6);
        },
        .global_indirect_write => {
            result.result = word(if (key.rebound) 1 else n);
            result.escaped_cell = if (key.rebound) 1 else n;
            if (key.rebound) result.memory[0] = n;
        },
        else => {
            for (ir.folds) |fold| {
                if (std.mem.eql(u8, fold.name, @tagName(key.function))) {
                    result.result = fold.expected;
                    return result;
                }
            }
            unreachable;
        },
    }
    return result;
}

fn observe(program: *const ir.Program, key: Key) !Observation {
    var m = try ir.Machine.init(program);
    const name = @tagName(key.function);
    const n = key.input;
    const escaped = try program.global("escaped_pointer");
    const cell = try m.loadPointer(escaped);
    if (cell != try program.global("escaped_cell")) return error.WrongGlobalInitializer;
    var observed: Observation = .{ .result = undefined };
    switch (key.function) {
        .global_local_name_collision, .cse_sibling, .cse_join, .cse_loop, .licm_load => {
            const collision = key.function == .global_local_name_collision;
            const values: []const i32 = if (key.function == .licm_load) &initial else if (collision) &.{9} else &.{-1};
            const base = try m.words(values);
            const args = [_]Value{
                pointer(base),
                if (key.function == .cse_sibling or key.function == .cse_join) .{ .width = 1, .bits = @intCast(n) } else word(n),
            };
            observed.result = try m.invoke(name, args[0..@as(usize, if (collision) 1 else 2)]);
            for (0..values.len) |i| observed.memory[i] = try m.loadWord(base + 4 * i);
        },
        .global_indirect_write => {
            try m.store(cell, word(1));
            const other = if (key.rebound) try m.words(&.{42}) else cell;
            if (key.rebound) try m.store(escaped, pointer(other));
            observed.result = try m.invoke(name, &.{word(n)});
            observed.pointer_intact = try m.loadPointer(escaped) == other;
            if (key.rebound) {
                observed.memory[0] = try m.loadWord(other);
                try m.store(escaped, pointer(cell));
            }
        },
        .licm_counter, .sccp_loop_argument => observed.result = try m.invoke(name, &.{word(n)}),
        else => observed.result = try m.invoke(name, &.{}),
    }
    if (key.function != .global_indirect_write) observed.pointer_intact = try m.loadPointer(escaped) == cell;
    observed.escaped_cell = try m.loadWord(cell);
    observed.count = m.call_count;
    observed.calls = m.calls;
    return observed;
}

pub fn evaluate(a: std.mem.Allocator, text: S, folded: bool) !Rows {
    var program = try ir.Program.decode(a, text);
    defer program.deinit();
    if (program.functions.len != std.enums.values(Function).len + 1 or
        !(try program.function("optimizer_observe")).observer) return error.WrongFunctionSet;
    if (folded) {
        for (ir.folds) |fold| if (!try program.isFolded(fold.name)) return error.MissedIntegerFold;
    }
    var rows: Rows = undefined;
    for (&rows, keys) |*row, key| {
        errdefer std.debug.print("optimizer-case function={s} input={d} rebound={}\n", .{ @tagName(key.function), key.input, key.rebound });
        row.* = .{ .key = key, .observed = try observe(&program, key) };
    }
    return rows;
}

pub fn firstMismatch(rows: []const Row) !?usize {
    if (rows.len != keys.len) return error.IncompleteCoverage;
    var first: ?usize = null;
    for (rows, keys, 0..) |row, key, i| {
        if (!std.meta.eql(row.key, key)) return error.WrongRow;
        if (first == null and !std.meta.eql(row.observed, expected(key))) first = i;
    }
    return first;
}

pub const Coverage = struct {
    seen: [pipeline_names.len]bool = @splat(false),

    pub fn accept(self: *Coverage, pipeline: S, rows: []const Row) !void {
        for (pipeline_names, 0..) |name, i| {
            if (!std.mem.eql(u8, name, pipeline)) continue;
            if (self.seen[i]) return error.DuplicatePipeline;
            if (try firstMismatch(rows) != null) return error.WrongAnswer;
            self.seen[i] = true;
            return;
        }
        return error.UnexpectedPipeline;
    }
    pub fn finish(self: Coverage) !void {
        for (self.seen) |seen| if (!seen) return error.IncompleteCoverage;
    }
};

test "original cases cover exactly 17 functions, 34 calls, the ordered trace and a rebound pointer" {
    const a = std.testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, ir.optimizer_fixture, a, .limited(1024 * 1024));
    defer a.free(text);
    var rows = try evaluate(a, text, false);
    try std.testing.expectEqual(null, try firstMismatch(&rows));
    try std.testing.expectError(error.MissedIntegerFold, evaluate(a, text, true));
    var covered = Coverage{};
    try covered.accept("original", &rows);
    try std.testing.expectError(error.DuplicatePipeline, covered.accept("original", &rows));
    try std.testing.expectError(error.UnexpectedPipeline, covered.accept("extra", &rows));
    try std.testing.expectError(error.IncompleteCoverage, covered.finish());
    try std.testing.expectError(error.IncompleteCoverage, firstMismatch(rows[0..original_count]));
    rows[1] = rows[0];
    try std.testing.expectError(error.WrongRow, firstMismatch(&rows));
    rows[1].key = .{ .function = .cse_loop, .input = 9 };
    try std.testing.expectError(error.WrongRow, firstMismatch(&rows));
}

test "reordering earlier observer arguments or corrupting a different global leaves the return unchanged" {
    const a = std.testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, ir.optimizer_fixture, a, .limited(1024 * 1024));
    defer a.free(text);
    var rows = try evaluate(a, text, false);
    for (&rows, 0..) |*row, i| {
        if (row.key.function != .sccp_loop_argument or row.key.input != 4) continue;
        std.mem.swap([2]i32, &row.observed.calls[0], &row.observed.calls[1]);
        try std.testing.expectEqual(i, (try firstMismatch(&rows)).?);
        row.observed = expected(row.key);
        row.observed.escaped_cell = 99;
        try std.testing.expectEqual(i, (try firstMismatch(&rows)).?);
        return;
    }
    return error.MissingWitness;
}

test "the exported pointer is observed before restoring the caller's binding" {
    const a = std.testing.allocator;
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, ir.optimizer_fixture, a, .limited(1024 * 1024));
    defer a.free(text);
    const changed = try std.mem.replaceOwned(u8, a, text, "store i32 %new, ptr %p", "store i32 %new, ptr %p\n  store ptr @escaped_cell, ptr @escaped_pointer");
    defer a.free(changed);
    const rows = try evaluate(a, changed, false);
    try std.testing.expectEqual(original_count, (try firstMismatch(&rows)).?);
    var wrong = expected(rebound);
    wrong.pointer_intact = false;
    try std.testing.expectEqual(wrong, rows[original_count].observed);
}
