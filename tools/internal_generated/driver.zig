//! Only the arguments cross the boundary into the executable under test.
const std = @import("std");

pub const Input = struct { x: i32, y: i32 };

pub const inputs = blk: {
    const values = [_]i32{ -1, 0, 1, 7, -17, 127, 128, 255, 256, 32767, 32768, -32769, 65535, 65536, std.math.minInt(i32), std.math.maxInt(i32) };
    var pairs: [values.len * 3]Input = undefined;
    for (values, 0..) |x, i| {
        pairs[3 * i] = .{ .x = x, .y = 1 };
        pairs[3 * i + 1] = .{ .x = x, .y = -%x };
        pairs[3 * i + 2] = .{ .x = x, .y = values[values.len - i - 1] };
    }
    break :blk pairs;
};

extern fn probe(i32, i32) callconv(.c) i32;

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (inputs, 0..) |pair, index| {
        try stdout.interface.print("{d} {d} {d} {d}\n", .{ index, pair.x, pair.y, probe(pair.x, pair.y) });
    }
    try stdout.interface.flush();
}
