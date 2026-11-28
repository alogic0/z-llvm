//! Read-only verification of explicitly supplied native collector transactions.
const std = @import("std");
const rec = @import("future_records.zig");
const u = rec.u;
const eq = std.mem.eql;
const basename = std.fs.path.basename;
const dirname = std.fs.path.dirname;
pub const prefix = "local-state/retirements/automatic-storage-cleanup/";

pub fn reportName(path: []const u8) bool {
    if (path.len <= prefix.len + "/report.json".len or !std.mem.startsWith(u8, path, prefix) or !std.mem.endsWith(u8, path, "/report.json")) return false;
    var parts = std.mem.splitScalar(u8, path[prefix.len .. path.len - "/report.json".len], '-');
    for (0..2) |_| {
        const part = parts.next() orelse return false;
        if (part.len == 0) return false;
        for (part) |ch| if (!std.ascii.isDigit(ch)) return false;
    }
    return parts.next() == null;
}

pub const Layout = struct { path: []const u8, stage: []const u8, key: []const u8, root: []const u8 };
pub fn layoutPath(c: *u.Context, path: []const u8) !Layout {
    const stage = dirname(path) orelse return error.InvalidLayout;
    if (!rec.policy.relative(path) or !rec.policy.candidate(stage)) return error.InvalidLayout;
    const suffix = ".storage-layout.json";
    const file = basename(path);
    if (!std.mem.endsWith(u8, file, suffix) or file.len == suffix.len) return error.InvalidLayout;
    const key = file[0 .. file.len - suffix.len];
    for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return error.InvalidLayout;
    const root = try c.fmt("local-state/tmp/validations/{s}/.workspaces/{s}", .{ stage["local-state/validations/".len..], key });
    return .{ .path = path, .stage = stage, .key = key, .root = root };
}

/// Both the logged accounting modes and the read-only CLI execute these same
/// policies. Keep row bytes intact, including the collector's integer counts.
pub fn verifiedRow(r: anytype, l: Layout, report: []const u8, journal: []const u8, index: usize, hashes: [3][]const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(r.c.a, &.{ "jqz", "-e", "--slurpfile", "layout", try r.path(l.path) });
    for ([_][2][]const u8{
        .{ "root", l.root },           .{ "key", l.key },             .{ "evidence", l.stage },
        .{ "producer", l.path },       .{ "report", report },         .{ "journal_path", journal },
        .{ "layout_hash", hashes[0] }, .{ "report_hash", hashes[1] }, .{ "journal_hash", hashes[2] },
    }) |binding| try argv.appendSlice(r.c.a, &.{ "--arg", binding[0], binding[1] });
    try argv.appendSlice(r.c.a, &.{ "--argjson", "index", try r.c.fmt("{d}", .{index}), "-f", try r.rule("provider_switch_storage/workspace.jqz"), try r.path(report) });
    const row = try r.query(argv.items);
    _ = try r.query(&.{ "jqz", "--ndjson", "-se", "--argjson", "row", row, "-f", try r.rule("provider_switch_storage/journal.jqz"), try r.path(journal) });
    return row;
}

pub const Direct = struct {
    c: *u.Context,
    project: []const u8,
    status: u8 = 1,

    pub fn relative(r: Direct, arg: []const u8) []const u8 {
        const base = std.mem.trimEnd(u8, r.project, "/");
        if (arg.len > base.len and std.mem.startsWith(u8, arg, base) and arg[base.len] == '/') return arg[base.len + 1 ..];
        return arg;
    }

    pub fn path(r: Direct, name: []const u8) ![]const u8 {
        return r.c.join(&.{ r.project, name });
    }

    pub fn rule(r: Direct, name: []const u8) ![]const u8 {
        return r.c.join(&.{ r.c.root, "tools/validation", name });
    }

    pub fn query(r: *Direct, argv: []const []const u8) ![]const u8 {
        return r.command(argv, null);
    }

    pub fn command(r: *Direct, argv: []const []const u8, input: ?[]const u8) ![]const u8 {
        const c = r.c;
        // Anonymous input keeps the verifier read-only and avoids argv size
        // limits on large ledgers and audit snapshots.
        const file: ?std.Io.File = if (input != null) .{
            .handle = try std.posix.memfd_createZ("storage-verification", std.os.linux.MFD.CLOEXEC),
            .flags = .{ .nonblocking = false },
        } else null;
        defer if (file) |f| f.close(c.io);
        if (file) |f| try f.writePositionalAll(c.io, input.?, 0);
        var child = std.process.spawn(c.io, .{
            .argv = argv,
            .cwd = .{ .path = r.project },
            .environ_map = &c.env,
            .stdin = if (file) |f| .{ .file = f } else .ignore,
            .stdout = .pipe,
            .stderr = .inherit,
        }) catch |err| {
            r.status = if (err == error.FileNotFound) 127 else 126;
            return err;
        };
        defer child.kill(c.io);
        var buffer: [4096]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(c.io, &buffer);
        const bytes = try reader.interface.allocRemaining(c.a, .unlimited);
        const result = try child.wait(c.io);
        if (!result.success()) {
            const code = u.returnCode(result);
            r.status = @intCast(if (code < 0) 128 - code else @min(code, 255));
            return error.ChildFailed;
        }
        return bytes;
    }

    fn fingerprint(r: *Direct, relative_path: []const u8) ![]const u8 {
        const directory = dirname(relative_path).?;
        const name = basename(relative_path);
        const full_dir = try r.path(directory);
        const dir = try rec.audit.openRoot(r.c.io, full_dir);
        defer dir.close(r.c.io);
        if ((try rec.audit.child(r.c.a, dir, name)).kind != .file) return error.ExpectedCanonicalRegularFile;
        const override = r.c.env.get("ZIG_FILE_AUDIT") orelse "";
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(r.c.a, &.{ if (override.len != 0) override else "zig-file-audit", "scan", directory, "--hash", "--max-depth", "0" });
        var it = dir.iterate();
        while (try it.next(r.c.io)) |entry| {
            if (!eq(u8, entry.name, name)) try argv.appendSlice(r.c.a, &.{ "--exclude", try r.c.a.dupe(u8, entry.name) });
        }
        const snapshot = try r.query(argv.items);
        const hash = try r.command(&.{ "jqz", "-er", "--arg", "dir", full_dir, "--arg", "name", name, "-f", try r.rule("provider_switch_storage/file-identity.jqz") }, snapshot);
        return std.mem.trimEnd(u8, hash, "\n");
    }

    fn requireAbsent(r: Direct, relative_path: []const u8) !void {
        var dir = try std.Io.Dir.openDirAbsolute(r.c.io, r.project, .{ .follow_symlinks = false });
        defer dir.close(r.c.io);
        var parts = std.mem.splitScalar(u8, relative_path, '/');
        while (parts.next()) |part| {
            const info = rec.audit.child(r.c.a, dir, part) catch |err| switch (err) {
                error.FileNotFound => return,
                else => return err,
            };
            if (info.kind == .symlink) return error.SymlinkInWorkspacePath;
            if (parts.peek() == null) return error.RemovedRootPresent;
            if (info.kind != .directory) return error.InvalidWorkspaceAncestor;
            const next = try dir.openDir(r.c.io, part, .{ .follow_symlinks = false });
            dir.close(r.c.io);
            dir = next;
        }
    }

    pub fn pair(r: *Direct, layout_arg: []const u8, report_arg: []const u8) ![]const u8 {
        const l = try layoutPath(r.c, r.relative(layout_arg));
        const report = r.relative(report_arg);
        if (!reportName(report)) return error.InvalidCollectorPath;
        const journal = try r.c.fmt("{s}/actions.jsonl", .{dirname(report).?});
        const paths = [_][]const u8{ l.path, report, journal };
        var hashes: [paths.len][]const u8 = undefined;
        for (paths, &hashes) |p, *hash| hash.* = try r.fingerprint(p);
        const matches = try r.query(&.{ "jqz", "--arg", "root", l.root, ".actions | each | .path == $root", try r.path(report) });
        var flags = std.mem.tokenizeScalar(u8, matches, '\n');
        var i: usize = 0;
        var index: ?usize = null;
        while (flags.next()) |flag| : (i += 1) {
            if (eq(u8, flag, "true")) {
                if (index != null) return error.DuplicateAction;
                index = i;
            } else if (!eq(u8, flag, "false")) return error.InvalidActionQueryOutput;
        }
        const row = try verifiedRow(r, l, report, journal, index orelse return error.MissingRemoval, hashes);
        for (paths, hashes) |p, hash| {
            if (!eq(u8, hash, try r.fingerprint(p))) return error.StorageEvidenceChanged;
        }
        try r.requireAbsent(l.root);
        return row;
    }
};

fn verify(r: *Direct, args: []const []const u8) !void {
    var rows: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        var arena = std.heap.ArenaAllocator.init(r.c.gpa);
        defer arena.deinit();
        var context = r.c.*;
        context.a = arena.allocator();
        var pair_reader = r.*;
        pair_reader.c = &context;
        const row = pair_reader.pair(args[i], args[i + 1]) catch |err| {
            r.status = pair_reader.status;
            std.log.err("{s} ({s}, {s})", .{ @errorName(err), args[i], args[i + 1] });
            return err;
        };
        try rows.appendSlice(r.c.a, std.mem.trimEnd(u8, row, "\n"));
        try rows.append(r.c.a, '\n');
    }
    const ledger = try r.command(&.{ "jqz", "--ndjson", "-se", "-f", try r.rule("provider_switch_storage/ledger.jqz") }, rows.items);
    try std.Io.File.stdout().writeStreamingAll(r.c.io, ledger);
}

pub fn run(c: *u.Context, args: []const []const u8) !void {
    if (args.len < 3 or args.len % 2 != 1) {
        try std.Io.File.stderr().writeStreamingAll(c.io, "usage: verify PROJECT_ROOT LAYOUT REPORT [LAYOUT REPORT ...]\n");
        std.process.exit(2);
    }
    var r: Direct = .{ .c = c, .project = try std.Io.Dir.cwd().realPathFileAlloc(c.io, args[0], c.a) };
    verify(&r, args[1..]) catch |err| {
        if (err != error.ChildFailed) std.log.err("storage verification failed: {s}", .{@errorName(err)});
        std.process.exit(r.status);
    };
}
