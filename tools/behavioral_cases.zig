//! Fixed corpus shared by the external and project-owned behavioral checks.
const std = @import("std");
pub const cases = [_][]const u8{ "arguments_branches", "loops_memory", "nested_calls", "register_pressure" };
pub const modes = [_][]const u8{ "ReleaseFast", "ReleaseSafe", "ReleaseSmall" };
pub const seeds = [_]u32{ 1, 7, 0x5eed1234, 0xdeadbeef };

pub fn generated(a: std.mem.Allocator, seed: u32) ![]u8 {
    return std.fmt.allocPrint(a,
        \\define i32 @probe(i32 %x, i32 %y) {{
        \\entry:
        \\  %a = add i32 %x, {d}
        \\  %b = xor i32 %a, %y
        \\  %q = sdiv i32 %b, {d}
        \\  %s = ashr i32 %q, 2
        \\  %n = trunc i32 %s to i16
        \\  %wide = zext i16 %n to i32
        \\  %u = lshr i32 %b, 3
        \\  %t = add i32 %wide, %y
        \\  %r = xor i32 %t, %u
        \\  ret i32 %r
        \\}}
    , .{ @as(i32, @bitCast(seed)), @as(u32, 1) << @as(u5, @intCast(2 + seed % 5)) });
}

pub fn clangOpt(mode: []const u8) []const u8 {
    return if (std.mem.eql(u8, mode, "ReleaseSmall")) "-Oz" else if (std.mem.eql(u8, mode, "ReleaseFast")) "-O3" else "-O2";
}

pub fn isComposed(owner: []const u8) bool {
    return std.mem.eql(u8, owner, "composed_block") or std.mem.eql(u8, owner, "composed_cfg");
}

pub fn emitArgs(zllvm: []const u8, kind: []const u8, input: []const u8) [5][]const u8 {
    return .{ zllvm, "--target=x86_64-unknown-linux-gnu", "--generic-cfg-selector", kind, input };
}
