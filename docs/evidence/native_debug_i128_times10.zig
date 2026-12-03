const std = @import("std");

noinline fn times10(input: i128) struct { u128, u1 } {
    const result = @mulWithOverflow(input, @as(i128, 10));
    return .{ @bitCast(result[0]), result[1] };
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const low = try std.fmt.parseInt(u64, args[1], 16);
    const high = try std.fmt.parseInt(u64, args[2], 16);
    const bits, const flag = times10(@bitCast((@as(u128, high) << 64) | low));
    std.debug.print("flag={d} bits={x:0>32}\n", .{ flag, bits });
}
