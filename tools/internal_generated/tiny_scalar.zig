const std = @import("std");

extern fn sideEffectFree() callconv(.c) void;
extern fn add(i32, i32) callconv(.c) i32;

pub fn main(init: std.process.Init) !void {
    // The saved IR uses add nsw. Each pair has a representable signed sum.
    const inputs = [_][2]i32{
        .{ 0, 0 },          .{ 19, 23 },          .{ -7, 6 },
        .{ 2147483646, 1 }, .{ -2147483647, -1 },
    };
    var buffer: [128]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    sideEffectFree();
    for (inputs) |pair| try out.interface.print("{d}\n", .{add(pair[0], pair[1])});
    try out.interface.flush();
}
