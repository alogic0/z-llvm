//! Native caller for observations missing from the original C harness.
//! Leave expected values and comparison in the independent runner.
const std = @import("std");
extern var escaped_pointer: *i32;
extern fn sccp_loop_argument(n: i32) callconv(.c) i32;
extern fn global_indirect_write(n: i32) callconv(.c) i32;
var calls: [4][2]i32 = undefined;
var count: usize = 0;

export fn optimizer_observe(value: i32, bias: i32) callconv(.c) i32 {
    if (count < calls.len) calls[count] = .{ value, bias };
    count += 1;
    return value +% bias;
}

pub fn main(init: std.process.Init) !void {
    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    for (1..5) |n| {
        count = 0;
        const result = sccp_loop_argument(@intCast(n));
        try out.print("loop {d} result {d} calls {d}", .{ n, result, count });
        for (calls[0..@min(count, calls.len)]) |pair| try out.print(" {d},{d}", .{ pair[0], pair[1] });
        try out.writeByte('\n');
    }
    const original = escaped_pointer;
    original.* = 1;
    var other: i32 = 42;
    escaped_pointer = &other;
    const result = global_indirect_write(-3);
    const intact = escaped_pointer == &other;
    escaped_pointer = original;
    try out.print("store {d} {d} {d} pointer_intact={}\n", .{ result, original.*, other, intact });
    try out.flush();
}
