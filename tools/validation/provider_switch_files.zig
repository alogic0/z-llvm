const std = @import("std");
const audit = @import("../vendor/file_audit/src/root.zig").metadata;
const u = @import("common.zig");

pub fn read(c: *const u.Context, path: []const u8) ![]u8 {
    const dir = try audit.openRoot(c.io, std.fs.path.dirname(path) orelse return error.ExpectedAbsoluteFile);
    defer dir.close(c.io);
    const name = std.fs.path.basename(path);
    return audit.readFile(c.a, c.io, dir, name, try audit.child(c.a, dir, name), 512 * 1024 * 1024);
}

pub fn digest(c: *const u.Context, path: []const u8) ![]const u8 {
    const dir = try audit.openRoot(c.io, std.fs.path.dirname(path) orelse return error.ExpectedAbsoluteFile);
    defer dir.close(c.io);
    const name = std.fs.path.basename(path);
    const hash = try audit.hashFile(c.a, c.io, dir, name, try audit.child(c.a, dir, name));
    return c.a.dupe(u8, &std.fmt.bytesToHex(hash, .lower));
}

pub fn load(c: *const u.Context, comptime T: type, path: []const u8, expected: ?[]const u8) !T {
    const bytes = try read(c, path);
    if (expected) |hash| if (!std.mem.eql(u8, try u.digestBytes(c.a, bytes), hash)) return error.FileHashMismatch;
    return (try std.json.parseFromSlice(T, c.a, bytes, .{ .ignore_unknown_fields = true })).value;
}
