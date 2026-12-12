//! Specifications run in the controller, outside the subject executable.
const std = @import("std");
const driver = @import("behavioral_driver.zig");
const Input = driver.Input;
const S = []const u8;

pub const Model = union(enum) {
    arguments_branches,
    loops_memory,
    nested_calls,
    register_pressure,
    generated: u32,

    pub fn fixed(id: S) !Model {
        if (std.mem.eql(u8, id, "arguments_branches")) return .arguments_branches;
        if (std.mem.eql(u8, id, "loops_memory")) return .loops_memory;
        if (std.mem.eql(u8, id, "nested_calls")) return .nested_calls;
        if (std.mem.eql(u8, id, "register_pressure")) return .register_pressure;
        return error.MissingSpecification;
    }

    pub fn inputs(self: Model) []const Input {
        return if (self == .nested_calls) &driver.nested else &driver.originals;
    }

    pub fn expected(self: Model, x: i32, y: i32) i32 {
        return switch (self) {
            .arguments_branches => if (x < 0) @divTrunc(x, 8) ^ y else @divTrunc(x, 8) +% y,
            .loops_memory => blk: {
                std.debug.assert(y >= 0 and y <= 15);
                var value = x;
                for (0..@intCast(y)) |i| value = (value ^ @as(i32, @intCast(i))) +% 7;
                break :blk value;
            },
            .nested_calls => (@divTrunc(x, 16) ^ y) +% @divTrunc(y, 16),
            .register_pressure => blk: {
                var acc = y;
                for (1..13) |i| acc ^= x +% @as(i32, @intCast(i));
                break :blk acc;
            },
            .generated => |seed| blk: {
                const bits = (@as(u32, @bitCast(x)) +% seed) ^ @as(u32, @bitCast(y));
                const divisor: i32 = switch (seed % 5) {
                    0 => 4,
                    1 => 8,
                    2 => 16,
                    3 => 32,
                    else => 64,
                };
                const quotient = @divTrunc(@as(i32, @bitCast(bits)), divisor);
                const low = @mod(@divFloor(quotient, 4), 65536);
                break :blk (low +% y) ^ @as(i32, @intCast(bits / 8));
            },
        };
    }
};

pub const Fault = struct {
    name: S,
    before: S,
    after: S,
    witness: Input,
    wrong: i32,
};

pub fn mutation(model: Model) Fault {
    return switch (model) {
        .arguments_branches => .{ .name = "shift-for-sdiv", .before = "sdiv i32 %x, 8", .after = "ashr i32 %x, 3", .witness = .{ .x = -9, .y = 0 }, .wrong = -2 },
        .nested_calls => .{ .name = "dropped-call-result", .before = "add i32 %a, %b", .after = "add i32 %a, 0", .witness = .{ .x = 0, .y = 16 }, .wrong = 16 },
        .loops_memory => .{ .name = "lost-store", .before = "store i32 %new,", .after = "store i32 %old,", .witness = .{ .x = 0, .y = 1 }, .wrong = 0 },
        .register_pressure => .{ .name = "lost-live-operand", .before = "xor i32 %a10, %v11", .after = "xor i32 %a10, 0", .witness = .{ .x = 0, .y = 0 }, .wrong = 0 },
        .generated => .{ .name = "dirty-upper-bits", .before = "  %t = add i32 %wide,", .after = "  %dirty = xor i32 %wide, 65536\n  %t = add i32 %dirty,", .witness = .{ .x = 0, .y = 0 }, .wrong = model.expected(0, 0) ^ 65536 },
    };
}

pub const Mismatch = struct { index: usize, expected: i32, actual: i32 };

/// Require a complete ordered transcript even for a deliberately faulty object.
pub fn compare(model: Model, output: S, fault: ?Fault) !?Mismatch {
    var first: ?Mismatch = null;
    var detected = false;
    var rest = output;
    for (model.inputs(), 0..) |row, i| {
        const end = std.mem.indexOfScalar(u8, rest, '\n') orelse return error.MissingRow;
        var buf: [96]u8 = undefined;
        const prefix = try std.fmt.bufPrint(&buf, "{d} {d} {d} ", .{ i, row.x, row.y });
        if (!std.mem.startsWith(u8, rest[0..end], prefix)) return error.RowIdentityMismatch;
        const actual = try std.fmt.parseInt(i32, rest[prefix.len..end], 10);
        if (!std.mem.eql(u8, rest[prefix.len..end], try std.fmt.bufPrint(&buf, "{d}", .{actual}))) return error.InvalidResult;
        rest = rest[end + 1 ..];
        const expected = model.expected(row.x, row.y);
        if (actual != expected) {
            if (first == null) first = .{ .index = i, .expected = expected, .actual = actual };
            if (fault) |f| {
                if (row.x == f.witness.x and row.y == f.witness.y and actual == f.wrong) detected = true;
            }
        }
    }
    if (rest.len != 0) return error.ExtraRow;
    if (fault != null and !detected) return error.UndetectedFault;
    return first;
}

test "boundary answers independent of production folding and interpretation" {
    const expect = std.testing.expectEqual;
    try expect(-1, Model.expected(.arguments_branches, -9, 0));
    try expect(17, Model.expected(.nested_calls, 0, 16));
    try expect(-18, Model.expected(.nested_calls, 0, -17));
    try expect(13, Model.expected(.loops_memory, 0, 2));
    try expect(12, Model.expected(.register_pressure, 0, 0));
    try expect(0, Model.expected(.{ .generated = 1 }, -1, 0));
    // b = -8, q = -1, low = 65535, logical right shift = 0x1fffffff.
    try expect(0x1fff0000, Model.expected(.{ .generated = 1 }, -9, 0));
}

test "missing, duplicated and trailing rows fail independently of value mismatches" {
    const m: Model = .nested_calls;
    var rows = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer rows.deinit();
    for (m.inputs(), 0..) |row, i| try rows.writer.print("{d} {d} {d} {d}\n", .{ i, row.x, row.y, m.expected(row.x, row.y) });
    const valid = rows.written();
    try std.testing.expect(try compare(m, valid, null) == null);
    try std.testing.expectError(error.UndetectedFault, compare(m, valid, mutation(m)));
    try std.testing.expectError(error.MissingRow, compare(m, valid[0 .. valid.len - 1], null));
    const first = std.mem.indexOfScalar(u8, valid, '\n').? + 1;
    try std.testing.expectError(error.RowIdentityMismatch, compare(m, valid[first..], null));
    const duplicate = try std.mem.concat(std.testing.allocator, u8, &.{ valid[0..first], valid });
    defer std.testing.allocator.free(duplicate);
    try std.testing.expectError(error.RowIdentityMismatch, compare(m, duplicate, null));
    const extra_sign = try std.mem.concat(std.testing.allocator, u8, &.{ "0 -2147483648 0 -0134217728\n", valid[first..] });
    defer std.testing.allocator.free(extra_sign);
    try std.testing.expectError(error.InvalidResult, compare(m, extra_sign, null));
    try rows.writer.writeByte('\n');
    try std.testing.expectError(error.ExtraRow, compare(m, rows.written(), null));
}
