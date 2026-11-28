//! Reconcile an ordered batch of managed layouts against native retirement evidence.
const std = @import("std");
const records = @import("future_records.zig");
const pairs = @import("provider_switch_pairs.zig");
const u = records.u;
const S = []const u8;
const eq = std.mem.eql;
const Row = struct {
    layout: pairs.Layout,
    layout_hash: S,
    state: S,
    lifetime: S,
    removal: ?struct { report: S, hash: S } = null,
};
const Rows = std.StringArrayHashMapUnmanaged(Row);
const Discovery = enum { direct, recursive };

fn metadata(r: *pairs.Direct, name: S) !records.audit.Metadata {
    const parent = try records.audit.openRoot(r.c.io, try r.path(std.fs.path.dirname(name) orelse "."));
    defer parent.close(r.c.io);
    return records.audit.child(r.c.a, parent, std.fs.path.basename(name));
}

fn decimal(text: S) !i128 {
    if (text.len == 0) return error.InvalidTimestamp;
    for (text) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidTimestamp;
    return std.fmt.parseInt(i128, text, 10);
}

fn timeFloor(r: *pairs.Direct, flag: S, arg: S) !i128 {
    if (eq(u8, flag, "--since-ns")) return decimal(arg);
    if (!eq(u8, flag, "--since-file")) return error.ExpectedTimeFloor;
    const name = r.relative(arg);
    if (!records.policy.relative(name)) return error.NonCanonicalPath;
    const info = try metadata(r, name);
    if (info.kind != .file) return error.ExpectedRegularTimeMarker;
    // stat -c %Y returns whole Unix seconds, including for pre-epoch times.
    return @divFloor(@as(i128, info.mtime_ns), std.time.ns_per_s) * std.time.ns_per_s;
}

fn less(_: void, lhs: S, rhs: S) bool {
    return std.mem.lessThan(u8, lhs, rhs);
}

fn discover(r: *pairs.Direct, batch: S, mode: Discovery) ![]const S {
    const dir = try records.audit.openRoot(r.c.io, try r.path(batch));
    defer dir.close(r.c.io);
    var names: std.ArrayList(S) = .empty;
    switch (mode) {
        .direct => {
            var it = dir.iterate();
            while (try it.next(r.c.io)) |entry| {
                if (entry.name[0] == '.' or (entry.kind != .directory and entry.kind != .sym_link)) continue;
                const path = try r.c.fmt("{s}/{s}/checks.storage-layout.json", .{ batch, entry.name });
                const info = metadata(r, path) catch |err| switch (err) {
                    error.FileNotFound => continue,
                    else => return err,
                };
                if (info.kind != .file) return error.ExpectedRegularLayout;
                try names.append(r.c.a, path);
            }
            std.mem.sort(S, names.items, {}, less);
        },
        .recursive => {
            // Preserve the recursive recipe's discovery order, including hidden layouts.
            const listing = try r.query(&.{ "zigrep", "--no-config", "--hidden", "--no-ignore", "--files", "-g", "*.storage-layout.json", batch });
            var lines = std.mem.tokenizeScalar(u8, listing, '\n');
            while (lines.next()) |name| {
                if (!records.policy.within(batch, name)) return error.LayoutOutsideBatch;
                try names.append(r.c.a, name);
            }
        },
    }
    if (names.items.len == 0) return error.NoLayouts;
    return names.items;
}

fn readLayout(r: *pairs.Direct, name: S) !Row {
    const layout = try pairs.layoutPath(r.c, name);
    const bytes = try records.readAbsolute(r.c, try r.path(name));
    const j = u.json;
    const v = (try j.parse(r.c.a, bytes)).value;
    if (!j.is(try j.field(v, "schema"), "zllvm-storage-workspace-v1") or
        !j.is(try j.field(v, "key"), layout.key) or
        !j.is(try j.field(v, "evidence_root"), layout.stage) or
        !j.is(try j.field(v, "temporary_root"), layout.root)) return error.LayoutScope;
    return .{ .layout = layout, .layout_hash = try u.digestBytes(r.c.a, bytes), .state = try j.str(v, "state"), .lifetime = try j.str(v, "lifetime") };
}

fn present(r: *pairs.Direct, root: S) !bool {
    const dir = records.audit.openRoot(r.c.io, try r.path(root)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    dir.close(r.c.io);
    return true;
}

fn findRemovals(r: *pairs.Direct, rows: *Rows, floor: i128) !void {
    var roots: std.StringHashMapUnmanaged(S) = .empty;
    for (rows.values()) |row| try roots.putNoClobber(r.c.a, row.layout.root, row.layout.path);
    const dir = records.audit.openRoot(r.c.io, try r.path(std.mem.trimEnd(u8, pairs.prefix, "/"))) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(r.c.io);
    var it = dir.iterate();
    while (try it.next(r.c.io)) |entry| {
        const dash = std.mem.indexOfScalar(u8, entry.name, '-') orelse continue;
        const stamp = decimal(entry.name[0..dash]) catch continue;
        if (stamp < floor) continue;
        // Free each potentially large collector report as soon as its matching actions are indexed.
        var arena = std.heap.ArenaAllocator.init(r.c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}{s}/report.json", .{ pairs.prefix, entry.name });
        if (!pairs.reportName(path)) continue;
        if (entry.kind != .directory) return error.InvalidCollectorDirectory;
        const absolute = try std.fs.path.join(a, &.{ r.project, path });
        const bytes = records.readBounded(a, r.c.io, absolute, 512 * 1024 * 1024) catch |err| switch (err) {
            error.FileNotFound => continue, // The transaction directory precedes publication.
            else => return err,
        };
        const Action = struct { status: ?S = null, producer: ?S = null, path: ?S = null };
        const report = try std.json.parseFromSlice(struct { actions: []const Action }, a, bytes, .{ .ignore_unknown_fields = true });
        var hash: ?S = null;
        for (report.value.actions) |action| {
            if (!eq(u8, action.status orelse "", "removed")) continue;
            const producer = action.producer orelse "";
            const root = action.path orelse "";
            const row = rows.getPtr(producer) orelse {
                if (roots.contains(root)) return error.RemovalProducerMismatch;
                continue;
            };
            if (!eq(u8, row.layout.root, root)) return error.RemovalPathMismatch;
            if (row.removal != null) return error.AmbiguousRemoval;
            if (hash == null) hash = try u.digestBytes(r.c.a, bytes);
            row.removal = .{ .report = try r.c.a.dupe(u8, path), .hash = hash.? };
        }
    }
}

fn appendRow(c: *u.Context, stream: *std.ArrayList(u8), value: anytype) !void {
    try stream.appendSlice(c.a, try std.json.Stringify.valueAlloc(c.a, value, .{}));
    try stream.append(c.a, '\n');
}

fn publish(c: *u.Context, absolute: S, scope: S, ledger: S, removals: S, listing: ?S) !void {
    const parent = try records.audit.openRoot(c.io, std.fs.path.dirname(absolute) orelse return error.InvalidOutputPath);
    defer parent.close(c.io);
    var random: [8]u8 = undefined;
    c.io.random(&random);
    const stage = try c.fmt(".reconcile-{x}", .{&random});
    try parent.createDir(c.io, stage, .fromMode(0o700));
    errdefer parent.deleteTree(c.io, stage) catch {};
    const dir = try parent.openDir(c.io, stage, .{ .follow_symlinks = false });
    defer dir.close(c.io);
    try dir.writeFile(c.io, .{ .sub_path = try c.fmt("{s}-storage.jsonl", .{scope}), .data = ledger });
    try dir.writeFile(c.io, .{ .sub_path = try c.fmt("{s}-removals.jsonl", .{scope}), .data = removals });
    if (listing) |bytes| try dir.writeFile(c.io, .{ .sub_path = "layouts.txt", .data = bytes });
    try parent.renamePreserve(stage, parent, std.fs.path.basename(absolute), c.io);
}

fn reconcile(r: *pairs.Direct, args: []const S) !void {
    const batch = r.relative(args[0]);
    if (!records.policy.validationRun(batch)) return error.InvalidBatch;
    const scope = args[1];
    if (!records.policy.relative(scope) or std.mem.indexOfScalar(u8, scope, '/') != null) return error.InvalidScope;
    const mode = std.meta.stringToEnum(Discovery, args[3]) orelse return error.InvalidDiscoveryMode;
    const floor = try timeFloor(r, args[4], args[5]);
    const output = try std.fs.path.resolve(r.c.a, &.{ try std.Io.Dir.cwd().realPathFileAlloc(r.c.io, ".", r.c.a), args[2] });
    var rows: Rows = .empty;
    var listing: std.ArrayList(u8) = .empty;
    for (try discover(r, batch, mode)) |name| {
        if (rows.contains(name)) return error.DuplicateLayout;
        const row = try readLayout(r, name);
        if (records.policy.overlaps(output, try r.path(row.layout.root))) return error.OutputOverlapsWorkspace;
        try rows.put(r.c.a, name, row);
        if (mode == .recursive) {
            try listing.appendSlice(r.c.a, name);
            try listing.append(r.c.a, '\n');
        }
    }
    try findRemovals(r, &rows, floor);
    var ledger: std.ArrayList(u8) = .empty;
    var removals: std.ArrayList(u8) = .empty;
    var stdout: std.ArrayList(u8) = .empty;
    for (rows.values()) |row| {
        const l = row.layout;
        if (row.removal) |found| {
            // Reuse the explicit pair verifier's layout/report/journal binding and physical check.
            var arena = std.heap.ArenaAllocator.init(r.c.gpa);
            defer arena.deinit();
            var ctx = r.c.*;
            ctx.a = arena.allocator();
            var verifier = r.*;
            verifier.c = &ctx;
            const bytes = verifier.pair(l.path, found.report) catch |err| {
                r.status = verifier.status;
                std.log.err("removal verification failed for {s} in {s}", .{ l.path, found.report });
                return err;
            };
            const proof = (try u.json.parse(ctx.a, bytes)).value;
            if (!u.json.is(try u.json.field(proof, "report_sha256"), found.hash) or
                !u.json.is(try u.json.field(proof, "layout_sha256"), row.layout_hash)) return error.StorageEvidenceChanged;
            const reclaimed = try u.json.field(proof, "reclaimed_allocated_file_bytes");
            try appendRow(r.c, &removals, .{ .layout = l.path, .path = l.root, .report = found.report, .reclaimed = reclaimed });
            try appendRow(r.c, &ledger, .{ .layout = l.path, .path = l.root, .disposition = "removed", .report = found.report, .reclaimed = reclaimed });
            try stdout.appendSlice(r.c.a, "true\n");
        } else {
            if (!try present(r, l.root)) return error.MissingRemoval;
            if (eq(u8, scope, "final")) return error.FinalWorkspacePresent;
            try appendRow(r.c, &ledger, .{ .layout = l.path, .path = l.root, .disposition = "present", .state = row.state, .lifetime = row.lifetime });
        }
    }
    try stdout.appendSlice(r.c.a, try r.command(&.{ "jqz", "--ndjson", "count_by(.disposition)" }, ledger.items));
    for (rows.values()) |row| {
        if (try present(r, row.layout.root) != (row.removal == null)) return error.PhysicalStateChanged;
        const id = try records.fileIdentity(r.c, try r.path(row.layout.path), row.layout.path);
        if (!u.json.is(try u.json.field(id, "sha256"), row.layout_hash)) return error.StorageEvidenceChanged;
    }
    try publish(r.c, output, scope, ledger.items, removals.items, if (mode == .recursive) listing.items else null);
    try std.Io.File.stdout().writeStreamingAll(r.c.io, stdout.items);
}

pub fn run(c: *u.Context, args: []const S) !void {
    if (args.len != 7) {
        try std.Io.File.stderr().writeStreamingAll(c.io, "usage: reconcile PROJECT BATCH SCOPE NEW_OUTPUT direct|recursive --since-ns NS|--since-file FILE\n");
        std.process.exit(2);
    }
    var r = pairs.Direct{ .c = c, .project = try std.Io.Dir.cwd().realPathFileAlloc(c.io, args[0], c.a) };
    reconcile(&r, args[1..]) catch |err| {
        if (err != error.ChildFailed) std.log.err("storage reconciliation failed for {s}: {s}", .{ args[1], @errorName(err) });
        std.process.exit(r.status);
    };
}
