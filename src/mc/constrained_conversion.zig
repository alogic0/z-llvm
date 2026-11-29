//! SSE2 has signed truncation to a 64-bit integer. For a u64 destination,
//! subtract exactly 2^63 on the upper half and put that bit back afterwards.
//! The selected path executes a single CVTT, so a valid high input does not
//! raise a spurious invalid exception from an unused signed conversion.
const std = @import("std");

fn signed(comptime double: bool, comptime high_input: bool) [5]u8 {
    // CVTTSS2SIQ / CVTTSD2SIQ from XMM0 or the private XMM14 scratch.
    return .{ if (double) 0xf2 else 0xf3, if (high_input) 0x49 else 0x48, 0x0f, 0x2c, if (high_input) 0xc6 else 0xc0 };
}
fn unsignedBytes(comptime double: bool) []const u8 {
    const threshold: u64 = if (double) 0x43e0000000000000 else 0x5f000000;
    const imm = std.mem.toBytes(std.mem.nativeToLittle(u64, threshold));
    // The register allocator uses XMM0..7. XMM14, XMM15 and R11 are private
    // caller-saved scratch in this macro; XMM0 may still be live afterwards.
    const threshold_to_r11 = [_]u8{ 0x49, 0xbb } ++ imm;
    const r11_to_xmm15 = [_]u8{ 0x66, 0x4d, 0x0f, 0x6e, 0xfb };
    const compare = (if (double) [_]u8{0x66} else [_]u8{}) ++ [_]u8{ 0x41, 0x0f, 0x2e, 0xc7 };
    const copy = [_]u8{ 0x44, 0x0f, 0x28, 0xf0 }; // MOVAPS XMM0 -> XMM14
    const subtract = [_]u8{ if (double) 0xf2 else 0xf3, 0x45, 0x0f, 0x5c, 0xf7 };
    const high = copy ++ subtract ++ signed(double, true) ++ [_]u8{ 0x48, 0x0f, 0xba, 0xe8, 63 }; // BTSQ
    const low = signed(double, false);
    return &(threshold_to_r11 ++ r11_to_xmm15 ++ compare ++ [_]u8{ 0x72, high.len + 2 } ++ high ++ [_]u8{ 0xeb, low.len } ++ low);
}
const signed32 = signed(false, false);
const signed64 = signed(true, false);
const unsigned32 = unsignedBytes(false);
const unsigned64 = unsignedBytes(true);

pub fn bytes(double: bool, unsigned: bool) []const u8 {
    return if (unsigned) (if (double) unsigned64 else unsigned32) else (if (double) &signed64 else &signed32);
}
pub fn write(writer: anytype, double: bool, unsigned: bool) !void {
    const suffix: []const u8 = if (double) "sd" else "ss";
    if (unsigned) {
        try writer.print("\tmovabsq ${d}, %r11\n\tmovq %r11, %xmm15\n", .{@as(u64, if (double) 0x43e0000000000000 else 0x5f000000)});
        try writer.print("\tucomi{s} %xmm15, %xmm0\n\tjb 1f\n\tmovaps %xmm0, %xmm14\n\tsub{s} %xmm15, %xmm14\n", .{ suffix, suffix });
        try writer.print("\tcvtt{s}2siq %xmm14, %rax\n\tbtsq $63, %rax\n\tjmp 2f\n1:\n", .{suffix});
    }
    try writer.print("\tcvtt{s}2siq %xmm0, %rax\n", .{suffix});
    if (unsigned) try writer.writeAll("2:\n");
}
