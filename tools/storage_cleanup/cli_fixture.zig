//! Isolated fixture owner for tests that exercise the real storage executables.
const std = @import("std");
pub const u = @import("../validation/common.zig");
pub const S = []const u8;
const cwd = std.Io.Dir.cwd();
pub const Observation = struct {
    code: i64,
    stdout: S,
    stderr: S,
};
pub const Fixture = struct {
    c: *u.Context,
    root: S,
    env: std.process.Environ.Map,
    collector: S,

    pub fn init(c: *u.Context, root: S, collector: S) !Fixture {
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
    pub fn expectPath(f: Fixture, p: S, exists: bool) !void {
        _ = cwd.statFile(f.c.io, try f.path(p), .{}) catch |err| {
            if (err == error.FileNotFound and !exists) return;
            return f.c.fail("expected existence={any} for {s}, got {s}", .{ exists, p, @errorName(err) });
        };
        if (!exists) return f.c.fail("expected {s} to have been removed", .{p});
    }
    pub fn expectText(f: Fixture, p: S, bytes: S) !void {
        if (!std.mem.eql(u8, try f.read(p), bytes)) return f.c.fail("unexpected contents of {s}/{s}", .{ f.root, p });
    }
    pub fn observe(f: Fixture, argv: []const S, log: S) !Observation {
        const result = try u.process.runReport(f.c.gpa, f.c.io, .{ .spawn = .{ .argv = argv, .cwd = .{ .path = f.root }, .environ_map = &f.env, .search_path = true, .cancellation = u.cancellation() }, .timeout_ms = 120_000, .stdout_limit = 8 * 1024 * 1024, .stderr_limit = 8 * 1024 * 1024 });
        defer result.deinit(f.c.gpa);
        try f.write(log, try std.mem.concat(f.c.a, u8, &.{ result.stdout, result.stderr }));
        if (result.outcome != .completed or result.cleanup_failure != null or result.term.? != .exited) return f.c.fail("fixture command did not exit normally: {s}/{s}: {s}", .{ f.root, log, result.stderr });
        return .{ .code = result.term.?.exited, .stdout = try f.c.a.dupe(u8, result.stdout), .stderr = try f.c.a.dupe(u8, result.stderr) };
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
        const audit = @import("../vendor/file_audit/src/root.zig").metadata;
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
