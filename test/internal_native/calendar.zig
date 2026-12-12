const std = @import("std");

extern fn __month_to_secs(month: c_int, leap: c_int) callconv(.c) c_int;

pub fn main(init: std.process.Init) !void {
    var buf: [512]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buf);
    for (0..2) |leap| for (0..12) |month| {
        const seconds = __month_to_secs(@intCast(month), @intCast(leap));
        try out.interface.print("{d} {d} {d}\n", .{ leap, month, seconds });
    };
    try out.interface.flush();
}
