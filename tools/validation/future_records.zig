//! Common read-only access to validation evidence and logged policy evaluation.
const std = @import("std");
pub const u = @import("common.zig");
const Runner = @import("runner.zig").Runner;
pub const policy = @import("../storage_cleanup/policy.zig");
pub const audit = @import("../vendor/file_audit/src/root.zig").metadata;
pub const Records = struct {
    c: *u.Context,
    project: []const u8,
    work: []const u8,
    runner: Runner,
    sequence: usize = 0,

    pub fn init(c: *u.Context, project: []const u8, work: []const u8) !Records {
        if (!std.fs.path.isAbsolute(work)) return error.ExpectedAbsoluteWorkDirectory;
        // An invocation owns every log it writes. Never clobber previous evidence.
        try std.Io.Dir.cwd().createDir(c.io, work, .default_dir);
        return .{ .c = c, .project = try std.Io.Dir.cwd().realPathFileAlloc(c.io, project, c.a), .work = work, .runner = Runner.init(c, work) };
    }
    pub fn path(r: Records, relative: []const u8) ![]const u8 {
        if (!policy.relative(relative)) return error.NonCanonicalPath;
        return r.c.join(&.{ r.project, relative });
    }
    pub fn read(r: Records, relative: []const u8) ![]u8 {
        return readAbsolute(r.c, try r.path(relative));
    }
    pub fn load(r: Records, relative: []const u8) !u.Value {
        return (try u.json.parse(r.c.a, try r.read(relative))).value;
    }
    pub fn marker(r: Records, relative: []const u8) ![]const u8 {
        return std.mem.trimEnd(u8, try r.read(relative), "\n");
    }
    pub fn identity(r: Records, relative: []const u8) !u.Value {
        return fileIdentity(r.c, try r.path(relative), relative);
    }
    pub fn query(r: *Records, argv: []const []const u8) ![]const u8 {
        r.sequence += 1;
        const stem = try r.c.fmt("{s}/query-{d}", .{ r.work, r.sequence });
        try r.runner.require(argv, stem, &r.c.env);
        return r.c.read(try r.c.fmt("{s}.stdout", .{stem}));
    }
    /// Give the next jqz invocation the same bytes already read by its caller.
    /// Each Records invocation owns a fresh work directory and runs serially.
    pub fn querySnapshot(r: Records, name: []const u8, bytes: []const u8) ![]const u8 {
        const file = try r.c.fmt("{s}/query-{d}-{s}", .{ r.work, r.sequence + 1, name });
        try u.files.writeAtomic(r.c.io, .{ .path = file, .replace = false }, &.{bytes});
        return file;
    }
    pub fn filter(r: *Records, flags: []const u8, name: []const u8, bindings: []const [3][]const u8, inputs: []const []const u8) ![]const u8 {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(r.c.a, &.{ "jqz", flags });
        for (bindings) |binding| try argv.appendSlice(r.c.a, &binding);
        try argv.appendSlice(r.c.a, &.{ "-f", try r.rule(name) });
        try argv.appendSlice(r.c.a, inputs);
        return r.query(argv.items);
    }
    pub fn rule(r: Records, name: []const u8) ![]const u8 {
        return r.c.join(&.{ r.c.root, "tools/validation", name });
    }
    pub fn encode(r: Records, value: anytype) ![]const u8 {
        return std.json.Stringify.valueAlloc(r.c.a, value, .{});
    }
};

pub fn readAbsolute(c: *u.Context, path: []const u8) ![]u8 {
    return readBounded(c.a, c.io, path, 512 * 1024 * 1024);
}
pub fn readBounded(a: std.mem.Allocator, io: std.Io, path: []const u8, limit: usize) ![]u8 {
    const dir = try audit.openRoot(io, std.fs.path.dirname(path) orelse return error.InvalidPath);
    defer dir.close(io);
    const name = std.fs.path.basename(path);
    return audit.readFile(a, io, dir, name, try audit.child(a, dir, name), limit);
}
pub fn fileIdentity(c: *u.Context, path: []const u8, label: []const u8) !u.Value {
    const dir = try audit.openRoot(c.io, std.fs.path.dirname(path) orelse return error.InvalidPath);
    defer dir.close(c.io);
    const name = std.fs.path.basename(path);
    const m = try audit.child(c.a, dir, name);
    const digest = try audit.hashFile(c.a, c.io, dir, name, m);
    var value = u.object(c.a);
    try u.put(c.a, &value, "path", u.s(label));
    try u.put(c.a, &value, "bytes", u.n(m.size));
    try u.put(c.a, &value, "sha256", u.s(try c.a.dupe(u8, &std.fmt.bytesToHex(digest, .lower))));
    return value;
}
pub fn present(r: Records, relative: []const u8) !bool {
    const dir = audit.openRoot(r.c.io, try r.path(relative)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    dir.close(r.c.io);
    return true;
}
