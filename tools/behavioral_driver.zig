//! Only the inputs and their identities enter the process under test.
const std = @import("std");

pub const Input = struct { x: i32, y: i32 };
pub const originals = blk: {
    @setEvalBranchQuota(4000);
    var rows: [272]Input = undefined;
    const edges = [_]i32{ std.math.minInt(i32), -1025, -257, -17, -9, -1, 0, 1, 7, 8, 17, 255, std.math.maxInt(i32) };
    for (edges, 0..) |x, i| for (0..16) |y| {
        rows[i * 16 + y] = .{ .x = x, .y = @intCast(y) };
    };
    var seed: u32 = 0x5eed1234;
    for (rows[edges.len * 16 ..]) |*pair| {
        seed = seed *% 1664525 +% 1013904223;
        pair.* = .{ .x = @bitCast(seed), .y = @intCast((seed >> 16) & 15) };
    }
    break :blk rows;
};
pub const nested = originals ++ [_]Input{ .{ .x = 0, .y = 16 }, .{ .x = 0, .y = -17 } };

extern fn probe(i32, i32) callconv(.c) i32;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const rows: []const Input = if (args.len == 1) &originals else if (args.len == 2 and std.mem.eql(u8, args[1], "--nested")) &nested else return error.UnknownOption;
    var buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (rows, 0..) |row, index| {
        try out.interface.print("{d} {d} {d} {d}\n", .{ index, row.x, row.y, probe(row.x, row.y) });
    }
    try out.interface.flush();
}
