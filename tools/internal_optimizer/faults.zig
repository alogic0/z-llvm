//! Deliberately alter valid IR. Only a verified, executable wrong answer on
//! the specified input counts as a detected fault.
const std = @import("std");
const ir = @import("../internal_ir.zig");
const cases = @import("cases.zig");
const S = []const u8;

pub const Fault = enum {
    bit32,
    bit127,
    signed_comparison,
    stale_load,
    dropped_store,
    suppressed_call,
    swapped_arguments,
    direct_store,
    namespace_collision,

    pub fn applies(self: Fault, folded: bool) bool {
        return switch (self) {
            .bit32, .bit127 => folded,
            .signed_comparison, .stale_load, .namespace_collision => !folded,
            else => true,
        };
    }

    pub fn mutate(self: Fault, a: std.mem.Allocator, text: S) ![]u8 {
        const change: struct { S, S } = switch (self) {
            .bit32 => .{ "ret i64 1\n", "ret i64 4294967297\n" },
            .bit127 => .{ "ret i128 -170141183460469231731687303715884105728\n", "ret i128 0\n" },
            .signed_comparison => .{ "icmp ugt i128", "icmp sgt i128" },
            .stale_load => .{ "%x = load i32, ptr %p\n  store i32 2, ptr %p", "%x = add i32 1, 0\n  store i32 2, ptr %p" },
            .dropped_store => .{ "store i32 99, ptr %p", "" },
            .suppressed_call => .{ "call i32 @optimizer_observe(i32 %i, i32 7)", "add i32 %i, 7" },
            .swapped_arguments => .{ "@optimizer_observe(i32 %i, i32 7)", "@optimizer_observe(i32 7, i32 %i)" },
            .direct_store => .{ "store i32 %new, ptr %p", "store i32 %new, ptr @escaped_cell" },
            .namespace_collision => .{ "%global = load i32, ptr @reference_collision", "%global = load i32, ptr %reference_collision" },
        };
        if (std.mem.count(u8, text, change[0]) != 1) return error.UnexpectedMutationTarget;
        return std.mem.replaceOwned(u8, a, text, change[0], change[1]);
    }

    pub fn witness(self: Fault) cases.Row {
        const key: cases.Key = switch (self) {
            .bit32 => .{ .function = .unsigned_spelling_mul },
            .bit127 => .{ .function = .wide_add },
            .signed_comparison => .{ .function = .unsigned_compare_wide },
            .stale_load => .{ .function = .cse_loop, .input = 2 },
            .dropped_store => .{ .function = .licm_load, .input = 1 },
            .suppressed_call, .swapped_arguments => .{ .function = .sccp_loop_argument, .input = 1 },
            .direct_store => cases.rebound,
            .namespace_collision => .{ .function = .global_local_name_collision, .input = 9 },
        };
        var wrong = cases.expected(key);
        switch (self) {
            .bit32 => wrong.result.bits = 0x100000001,
            .bit127, .signed_comparison => wrong.result.bits = 0,
            .stale_load => wrong.result.bits = 1,
            .dropped_store => wrong.memory[0] = 7,
            .suppressed_call => {
                wrong.count = 0;
                wrong.calls[0] = .{ 0, 0 };
            },
            .swapped_arguments => wrong.calls[0] = .{ 7, 0 },
            .direct_store => {
                wrong.result = ir.Value.word(-3);
                wrong.escaped_cell = -3;
                wrong.memory[0] = 42;
            },
            .namespace_collision => wrong.result.bits = 18,
        }
        return .{ .key = key, .observed = wrong };
    }

    pub fn check(self: Fault, rows: []const cases.Row) !usize {
        const i = try cases.firstMismatch(rows) orelse return error.MissedFault;
        if (!std.meta.eql(rows[i], self.witness())) return error.WrongWitness;
        return i;
    }
};

/// Reproduce the historical wrapper, independently of the full-width result.
pub fn proveLegacyMiss(a: std.mem.Allocator, changed: S) !void {
    const wrapped = try std.mem.concat(a, u8, &.{
        \\define i32 @probe(i32 %x, i32 %y) {
        \\  %v = call i64 @unsigned_spelling_mul()
        \\  %r = trunc i64 %v to i32
        \\  ret i32 %r
        \\}
        \\
        ,
        changed,
    });
    defer a.free(wrapped);
    if (try ir.evaluate(a, wrapped, 0, 0) != 1) return error.WrongLegacyWitness;
    if (ir.checkOptimizerIntegers(a, changed, true)) |_| return error.MissedFault else |err| {
        if (err != error.IncorrectIntegerFold) return err;
    }
}

test "each control demands its own mismatch and valid input" {
    const a = std.testing.allocator;
    const source = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, ir.optimizer_fixture, a, .limited(1024 * 1024));
    defer a.free(source);
    for (std.enums.values(Fault)) |fault| {
        if (!fault.applies(false)) continue;
        const changed = try fault.mutate(a, source);
        defer a.free(changed);
        var rows = try cases.evaluate(a, changed, false);
        const i = try fault.check(&rows);
        rows[i].observed.result.bits ^= 16;
        try std.testing.expectError(error.WrongWitness, fault.check(&rows));
    }
}

test "a bit 32 mutation passes legacy truncation and fails the checked five folds" {
    const a = std.testing.allocator;
    const text =
        \\define i8 @signed_div() { ret i8 -1 }
        \\define i8 @signed_rem() { ret i8 -1 }
        \\define i32 @signed_compare_bitpattern() { ret i32 1 }
        \\define i32 @equal_compare_bitpattern() { ret i32 1 }
        \\define i64 @unsigned_spelling_mul() {
        \\ret i64 1
        \\}
    ;
    try std.testing.expectEqual(5, try ir.checkOptimizerIntegers(a, text, true));
    const changed = try Fault.bit32.mutate(a, text);
    defer a.free(changed);
    try proveLegacyMiss(a, changed);
    var p = try ir.Program.decode(a, changed);
    defer p.deinit();
    var m = try ir.Machine.init(&p);
    try std.testing.expectEqual(ir.Value{ .width = 64, .bits = 4294967297 }, try m.invoke("unsigned_spelling_mul", &.{}));
}
