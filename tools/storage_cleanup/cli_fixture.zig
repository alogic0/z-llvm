//! Isolated fixture owner for tests that exercise the real storage executables.
const std = @import("std");
pub const u = @import("../validation/common.zig");
pub const S = []const u8;
const cwd = std.Io.Dir.cwd();
const audit = @import("../vendor/file_audit/src/root.zig").metadata;
const ExpectedPath = enum { absent, file, directory };
pub const Observation = struct {
    code: i64,
    stdout: S,
    stderr: S,
};

// Some fixture commands build the real collector. Wait for completion and
// keep cancellation and descendant cleanup active throughout long builds.
pub fn runCommand(c: *u.Context, argv: []const S, env: *const std.process.Environ.Map, dir: std.process.Child.Cwd, out: std.Io.File, err: std.Io.File) !std.process.Child.Term {
    var child = try u.process.Child.spawn(c.gpa, c.io, .{ .argv = argv, .cwd = dir, .environ_map = env, .search_path = true, .stdout = .{ .file = out }, .stderr = .{ .file = err }, .cancellation = u.cancellation() });
    defer child.deinit();
    return child.waitUntil(.{ .nanoseconds = std.math.maxInt(i96) }, u.cancellation());
}
pub const Fixture = struct {
    c: *u.Context,
    root: S,
    env: std.process.Environ.Map,
    collector: S,

    pub fn init(c: *u.Context, root: S, collector: S) !Fixture {
        u.installSignals();
        var env = try c.env.clone(c.a);
        for ([_]S{ "ZLLVM_STORAGE_ROOT", "ZLLVM_SOURCE_ROOT", "ZLLVM_REQUIRE_MANAGED_STORAGE", "ZLLVM_EVIDENCE_ROOT", "ZLLVM_TEMPORARY_ROOT", "ZLLVM_RUN_ROOT", "ZLLVM_TEMP_ROOT", "TMPDIR", "ZIG_LOCAL_CACHE_DIR", "ZIG_GLOBAL_CACHE_DIR" }) |key| _ = env.swapRemove(key);
        try env.put("ZLLVM_PROJECT_ROOT", root);
        try env.put("CLEANUP_TEST_BINARY", collector);
        try c.mkdir(std.fs.path.dirname(root).?);
        try cwd.createDir(c.io, root, .default_dir);
        var f = Fixture{ .c = c, .root = root, .env = env, .collector = collector };
        try f.write(".zigversion", "0.17.0\n");
        try f.write("src/main.zig", "pub fn main() void {}\n");
        try f.write("docs/storage_cleanup_policy.json", "{\"schema\":1,\"minimum_idle_hours\":0}\n");
        try f.holds(&.{});
        return f;
    }
    pub fn path(f: Fixture, p: S) !S {
        return f.c.join(&.{ f.root, p });
    }
    pub fn fmt(f: Fixture, comptime format: S, args: anytype) !S {
        return f.c.fmt(format, args);
    }
    pub fn write(f: Fixture, p: S, bytes: S) !void {
        const full = try f.path(p);
        try f.c.mkdir(std.fs.path.dirname(full).?);
        try f.c.write(full, bytes);
    }
    pub fn read(f: Fixture, p: S) !S {
        return f.c.read(try f.path(p));
    }
    pub fn json(f: Fixture, p: S, value: anytype) !void {
        try f.write(p, try std.json.Stringify.valueAlloc(f.c.a, value, .{}));
    }
    pub fn holds(f: Fixture, paths: []const S) !void {
        try f.json("local-state/storage-cleanup/holds.json", .{ .schema = 1, .paths = paths });
    }
    pub fn expectPath(f: Fixture, p: S, expected: ExpectedPath) !void {
        const stat = cwd.statFile(f.c.io, try f.path(p), .{}) catch |err| {
            if (err == error.FileNotFound and expected == .absent) return;
            return f.c.fail("expected {s} at {s}, got {s}", .{ @tagName(expected), p, @errorName(err) });
        };
        if ((expected == .file and stat.kind == .file) or (expected == .directory and stat.kind == .directory)) return;
        return f.c.fail("expected {s} at {s}, observed {s}", .{ @tagName(expected), p, @tagName(stat.kind) });
    }
    pub fn expectText(f: Fixture, p: S, bytes: S) !void {
        if (!std.mem.eql(u8, try f.read(p), bytes)) return f.c.fail("unexpected contents of {s}/{s}", .{ f.root, p });
    }
    pub fn observe(f: Fixture, argv: []const S, log: S) !Observation {
        const stdout_name = try f.path("fixture-command.stdout");
        const stderr_name = try f.path("fixture-command.stderr");
        const term = blk: {
            const out = try cwd.createFile(f.c.io, stdout_name, .{});
            defer out.close(f.c.io);
            const err = try cwd.createFile(f.c.io, stderr_name, .{});
            defer err.close(f.c.io);
            break :blk try runCommand(f.c, argv, &f.env, .{ .path = f.root }, out, err);
        };
        const stdout = try f.c.read(stdout_name);
        const stderr = try f.c.read(stderr_name);
        try f.write(log, try std.mem.concat(f.c.a, u8, &.{ stdout, stderr }));
        if (term != .exited) return f.c.fail("fixture command did not exit normally: {s}/{s}: {any}", .{ f.root, log, term });
        return .{ .code = term.exited, .stdout = stdout, .stderr = stderr };
    }
    pub fn expect(f: Fixture, argv: []const S, log: S, code: ?i64) !Observation {
        const out = try f.observe(argv, log);
        if (if (code) |expected| expected != out.code else out.code == 0) return f.c.fail("unexpected exit {d} for {s}/{s}\n{s}{s}", .{ out.code, f.root, log, out.stdout, out.stderr });
        return out;
    }
    pub fn clean(f: Fixture, args: []const S, log: S, code: ?i64) !Observation {
        return f.expect(try std.mem.concat(f.c.a, S, &.{ &.{f.collector}, args }), log, code);
    }
    pub fn query(f: Fixture, path_name: S, params: []const S, predicate: S) !void {
        const args = try std.mem.concat(f.c.a, S, &.{ &.{ f.env.get("JQZ") orelse "jqz", "-e" }, params, &.{ try f.fmt("assert({s},{{file:input_filename(),observed:.}})", .{predicate}), path_name } });
        const out = try f.observe(args, "query.log");
        if (out.code != 0) {
            std.debug.print("{s}", .{out.stderr});
            std.process.exit(@intCast(out.code));
        }
    }
    pub fn receipt(f: Fixture, log: S) !?S {
        var lines = std.mem.tokenizeScalar(u8, try f.read(log), '\n');
        while (lines.next()) |line| for ([_]S{ "Review complete: ", "Cleanup complete: " }) |prefix| {
            if (std.mem.startsWith(u8, line, prefix)) return line[prefix.len..];
        };
        return null;
    }
    pub fn digest(f: Fixture, name: S) !S {
        const abs = if (std.fs.path.isAbsolute(name)) name else try f.path(name);
        var dir = try audit.openRoot(f.c.io, std.fs.path.dirname(abs).?);
        defer dir.close(f.c.io);
        const leaf = std.fs.path.basename(abs);
        const digest_bytes = try audit.hashFile(f.c.gpa, f.c.io, dir, leaf, try audit.child(f.c.gpa, dir, leaf));
        return f.c.a.dupe(u8, &std.fmt.bytesToHex(digest_bytes, .lower));
    }

    pub fn copySelf(f: Fixture, name: S) !void {
        const self = try cwd.realPathFileAlloc(f.c.io, "/proc/self/exe", f.c.a);
        try cwd.copyFile(self, cwd, try f.path(name), f.c.io, .{ .permissions = .executable_file, .make_path = true });
    }

    pub fn metadata(f: Fixture, relative: S) !audit.Metadata {
        const full = try f.path(relative);
        var dir = try audit.openRoot(f.c.io, std.fs.path.dirname(full).?);
        defer dir.close(f.c.io);
        return audit.child(f.c.gpa, dir, std.fs.path.basename(full));
    }

    pub fn logContains(f: Fixture, log: S, needle: S) !void {
        if (std.mem.indexOf(u8, try f.read(log), needle) == null) return f.c.fail("missing {s} in {s}/{s}", .{ needle, f.root, log });
    }

    pub fn preserve(f: Fixture, names: []const S) ![]S {
        const hashes = try f.c.a.alloc(S, names.len);
        for (names, hashes) |name, *h| h.* = try f.digest(name);
        return hashes;
    }
    pub fn verify(f: Fixture, names: []const S, hashes: []const S) !void {
        for (names, hashes) |name, h| if (!std.mem.eql(u8, try f.digest(name), h)) return f.c.fail("changed evidence {s}", .{name});
    }
};
