//! account_validation_storage PROJECT OWNER READBACK_LAYOUT NEW_WORK EXPECTED LAYOUT...
const std = @import("std");
const records = @import("validation/future_records.zig");
const u = records.u;
const R = records.Records;
const j = u.json;
const closure = @import("validation/storage_closure.zig");
const eq = std.mem.eql;
const dirname = std.fs.path.dirname;
const basename = std.fs.path.basename;
const prefix = "local-state/retirements/automatic-storage-cleanup/";
const Report = struct { path: []const u8, identity: u.Value, document: u.Value };
const Reports = std.StringArrayHashMapUnmanaged(Report);

fn reportName(path: []const u8) bool {
    if (path.len <= prefix.len + "/report.json".len or !std.mem.startsWith(u8, path, prefix) or !std.mem.endsWith(u8, path, "/report.json")) return false;
    var parts = std.mem.splitScalar(u8, path[prefix.len .. path.len - "/report.json".len], '-');
    for (0..2) |_| {
        const part = parts.next() orelse return false;
        if (part.len == 0) return false;
        for (part) |ch| if (!std.ascii.isDigit(ch)) return false;
    }
    return parts.next() == null;
}
fn readReport(r: *R, path: []const u8) !Report {
    if (!reportName(path)) return error.InvalidCollectorPath;
    const bytes = try r.read(path);
    const document = (try j.parse(r.c.a, bytes)).value;
    const identity = try u.toValue(r.c.a, .{ .path = path, .bytes = bytes.len, .sha256 = try u.digestBytes(r.c.a, bytes) });
    return .{ .path = path, .identity = identity, .document = document };
}
fn addReport(r: *R, reports: *Reports, path: []const u8) !void {
    if (reports.contains(path)) return;
    try reports.put(r.c.a, path, try readReport(r, path));
}
fn completedRemoval(document: u.Value, root: []const u8) !?usize {
    if (!j.is(try j.field(document, "status"), "complete") or !j.is(try j.field(document, "mode"), "apply")) return null;
    var matches: usize = 0;
    var removed: ?usize = null;
    for (try j.arr(document, "actions"), 0..) |action, i| {
        if (!j.is(try j.field(action, "path"), root)) continue;
        matches += 1;
        if (j.is(try j.field(action, "status"), "removed")) removed = i;
    }
    if (removed != null and matches != 1) return error.DuplicateAction;
    return removed;
}
fn discover(r: *R, reports: *Reports, directory: []const u8, log: []const u8) !void {
    const dir = try records.audit.openRoot(r.c.io, try r.path(directory));
    defer dir.close(r.c.io);
    var it = dir.iterate();
    while (try it.next(r.c.io)) |entry| {
        if (entry.kind != .directory) continue;
        const name = try r.c.fmt("{s}/{s}/{s}", .{ directory, entry.name, log });
        const bytes = r.read(name) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const at = std.mem.lastIndexOf(u8, line, prefix) orelse continue;
            if (reportName(line[at..])) try addReport(r, reports, line[at..]);
        }
    }
}
const Layout = struct { path: []const u8, stage: []const u8, key: []const u8, root: []const u8 };
fn layoutInfo(r: *R, group: []const u8, path: []const u8) !Layout {
    const stage = dirname(path) orelse return error.InvalidLayout;
    if (!records.policy.candidate(stage) or !eq(u8, dirname(stage) orelse "", group)) return error.WrongStage;
    const suffix = ".storage-layout.json";
    const file = basename(path);
    if (!std.mem.endsWith(u8, file, suffix) or file.len == suffix.len) return error.InvalidLayout;
    const key = file[0 .. file.len - suffix.len];
    for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return error.InvalidLayout;
    const root = try r.c.fmt("local-state/tmp/validations/{s}/.workspaces/{s}", .{ stage["local-state/validations/".len..], key });
    const v = try r.load(path);
    if (!eq(u8, try j.str(v, "schema"), "zllvm-storage-workspace-v1") or !eq(u8, try j.str(v, "key"), key) or
        !eq(u8, try j.str(v, "temporary_root"), root) or !eq(u8, try j.str(v, "evidence_root"), stage)) return error.LayoutScope;
    return .{ .path = path, .stage = stage, .key = key, .root = root };
}
fn removedRow(r: *R, l: Layout, report: Report, index: usize) !u.Value {
    const journal = try r.c.fmt("{s}/actions.jsonl", .{dirname(report.path).?});
    const journal_id = try r.identity(journal);
    const layout_id = try r.identity(l.path);
    const bytes = try r.filter("-e", "provider_switch_storage/workspace.jqz", &.{
        .{ "--slurpfile", "layout", try r.path(l.path) },
        .{ "--arg", "root", l.root },
        .{ "--arg", "key", l.key },
        .{ "--arg", "evidence", l.stage },
        .{ "--arg", "producer", l.path },
        .{ "--arg", "report", report.path },
        .{ "--arg", "journal_path", journal },
        .{ "--argjson", "index", try r.c.fmt("{d}", .{index}) },
        .{ "--arg", "layout_hash", try j.str(layout_id, "sha256") },
        .{ "--arg", "report_hash", try j.str(report.identity, "sha256") },
        .{ "--arg", "journal_hash", try j.str(journal_id, "sha256") },
    }, &.{try r.path(report.path)});
    const row = (try j.parse(r.c.a, bytes)).value;
    _ = try r.query(&.{ "jqz", "--ndjson", "-se", "--argjson", "row", bytes, "-f", try r.rule("provider_switch_storage/journal.jqz"), try r.path(journal) });
    if (!j.eql(journal_id, try r.identity(journal)) or !j.eql(layout_id, try r.identity(l.path)) or
        !j.eql(report.identity, try r.identity(report.path))) return error.StorageEvidenceChanged;
    return row;
}

/// Observe one snapshot. An absent workspace and an already flushed removal
/// journal can precede both the "removed" action and the terminal report.
pub fn observeOnce(r: *R, path: []const u8) !?[]const u8 {
    const stage = dirname(path) orelse return error.InvalidLayout;
    const layout = try layoutInfo(r, dirname(stage) orelse return error.InvalidLayout, path);
    if (try records.present(r.*, layout.root)) return null;
    const result_path = try r.c.fmt("{s}/{s}.json", .{ stage, layout.key });
    const since = try j.integer(try j.field(try r.load(result_path), "started_ns"));
    const transaction_root = std.mem.trimEnd(u8, prefix, "/");
    const dir = records.audit.openRoot(r.c.io, try r.path(transaction_root)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(r.c.io);
    var selected: ?Report = null;
    var index: usize = 0;
    var it = dir.iterate();
    while (try it.next(r.c.io)) |entry| {
        if (entry.kind != .directory) continue;
        const dash = std.mem.indexOfScalar(u8, entry.name, '-') orelse continue;
        const stamp = std.fmt.parseInt(i128, entry.name[0..dash], 10) catch continue;
        if (stamp <= since) continue;
        const candidate = try r.c.fmt("{s}{s}/report.json", .{ prefix, entry.name });
        if (!reportName(candidate)) continue;
        // A directory can exist before the collector publishes its first report.
        var scratch = std.heap.ArenaAllocator.init(r.c.gpa);
        defer scratch.deinit();
        var context = r.c.*;
        context.a = scratch.allocator();
        var scan = r.*;
        scan.c = &context;
        const report = readReport(&scan, candidate) catch |err| switch (err) {
            error.FileNotFound => continue,
            error.FileChanged => return null,
            else => return err,
        };
        const action = try completedRemoval(report.document, layout.root) orelse continue;
        if (selected != null) return error.AmbiguousRemoval;
        // Retain only the selected transaction across iterations.
        const stable = try readReport(r, candidate);
        if (!j.eql(stable.identity, report.identity)) return null;
        selected = stable;
        index = action;
    }
    const report = selected orelse return null;
    const row = try removedRow(r, layout, report, index);
    if (try records.present(r.*, layout.root)) return error.RemovedRootPresent;
    const rows_path = try r.c.join(&.{ r.work, "removed-rows.json" });
    try r.c.writeJson(rows_path, [_]u.Value{row});
    return try r.query(&.{ "jqz", "-e", "-f", try r.rule("provider_switch_storage/ledger.jqz"), rows_path });
}

fn observe(r: *R, path: []const u8) !void {
    while (true) {
        // Long waits discard the previous transaction scan between observations.
        var arena = std.heap.ArenaAllocator.init(r.c.gpa);
        defer arena.deinit();
        var context = r.c.*;
        context.a = arena.allocator();
        var poll = r.*;
        poll.c = &context;
        poll.runner.context = &context;
        if (try observeOnce(&poll, path)) |ledger| {
            try u.files.writeAtomic(context.io, .{ .path = try context.join(&.{ r.work, "removed.json" }), .replace = false }, &.{ledger});
            try std.Io.File.stdout().writeStreamingAll(context.io, ledger);
            return;
        }
        try context.io.sleep(.fromSeconds(15), .awake);
    }
}
fn heldRow(r: *R, l: Layout, owner: []const u8, terminal: []const u8, collector_exit: []const u8) !u.Value {
    const base = try r.c.fmt("{s}/release-{s}", .{ owner, basename(l.stage) });
    const exit = r.marker(try r.c.fmt("{s}.exit", .{base})) catch |err| switch (err) {
        error.FileNotFound => "null",
        else => return err,
    };
    const log = if (eq(u8, exit, "null")) "" else try r.c.fmt("{s}.log", .{base});
    if (log.len != 0) {
        _ = try std.fmt.parseInt(u8, exit, 10);
        _ = try r.identity(log);
    }
    const bytes = try r.filter("-e", "future_validation/held.jqz", &.{
        .{ "--arg", "root", l.root },
        .{ "--arg", "layout", l.path },
        .{ "--arg", "evidence", l.stage },
        .{ "--arg", "log", log },
        .{ "--argjson", "exit", exit },
        .{ "--argjson", "collector_exit", collector_exit },
    }, &.{try r.path(terminal)});
    return (try j.parse(r.c.a, bytes)).value;
}
pub fn account(r: *R, owner: []const u8, readback: []const u8, expected: usize, layouts: []const []const u8) ![]const u8 {
    if (expected == 0 or layouts.len != expected) return error.WrongLayoutCount;
    const storage = dirname(owner) orelse return error.InvalidOwner;
    if (!eq(u8, basename(storage), "storage")) return error.InvalidOwner;
    const group = dirname(storage) orelse return error.InvalidOwner;
    const terminal = try r.marker(try r.c.fmt("{s}/collection.path", .{owner}));
    var reports: Reports = .empty;
    try addReport(r, &reports, terminal);
    const terminal_status = try j.str(reports.get(terminal).?.document, "status");
    if (!eq(u8, terminal_status, "complete") and !eq(u8, terminal_status, "failed")) return error.CollectorNotTerminal;
    try discover(r, &reports, group, "launcher.log");
    try discover(r, &reports, storage, "collector.log");
    const log = try r.c.fmt("{s}/collector.log", .{owner});
    const exit = try r.marker(try r.c.fmt("{s}/terminal.exit", .{owner}));
    const read = try layoutInfo(r, group, readback);
    const readback_present = try records.present(r.*, read.root);
    const record = try r.filter("-e", "future_validation/collector.jqz", &.{
        .{ "--slurpfile", "layout", try r.path(readback) },
        .{ "--argjson", "present", if (readback_present) "true" else "false" },
        .{ "--argjson", "exit", exit },
        .{ "--argjson", "file", try r.encode(reports.get(terminal).?.identity) },
        .{ "--argjson", "log", try r.encode(try r.identity(log)) },
    }, &.{try r.path(terminal)});
    const collector = try r.c.join(&.{ r.work, "collector.json" });
    try r.c.write(collector, record);
    _ = try closure.verify(r.c.a, r.c.io, r.project, collector, try r.path(owner));
    var roots: std.StringHashMapUnmanaged(bool) = .empty;
    var held = u.array(r.c.a);
    var removed = u.array(r.c.a);
    for (layouts) |path| {
        const l = try layoutInfo(r, group, path);
        const exists = try records.present(r.*, l.root);
        const slot = try roots.getOrPut(r.c.a, l.root);
        if (slot.found_existing) return error.DuplicateLayout;
        slot.value_ptr.* = exists;
        var found: ?Report = null;
        var index: usize = 0;
        for (reports.values()) |report| {
            if (try completedRemoval(report.document, l.root)) |i| {
                if (found != null) return error.AmbiguousRemoval;
                found = report;
                index = i;
            }
        }
        if (exists) {
            if (found != null) return error.RemovedRootPresent;
            try u.add(&held, try heldRow(r, l, owner, terminal, exit));
        } else {
            const removal = found orelse return error.MissingRemoval;
            try u.add(&removed, try removedRow(r, l, removal, index));
        }
    }
    if ((roots.get(read.root) orelse return error.MissingReadbackLayout) != readback_present) return error.PhysicalStateChanged;
    const checked = try closure.verify(r.c.a, r.c.io, r.project, collector, try r.path(owner));
    try r.c.write(try r.c.join(&.{ r.work, "checked-collector.json" }), checked);
    for (reports.values()) |report| {
        if (j.is(try j.field(report.document, "status"), "complete") and !j.eql(report.identity, try r.identity(report.path))) return error.StorageEvidenceChanged;
    }
    var it = roots.iterator();
    while (it.next()) |kv| if (kv.value_ptr.* != try records.present(r.*, kv.key_ptr.*)) return error.PhysicalStateChanged;
    const rows_path = try r.c.join(&.{ r.work, "removed-rows.json" });
    try r.c.writeJson(rows_path, removed);
    const ledger = if (removed.array.items.len == 0) "{\"stages\":[],\"total_scoped_allocated_file_bytes\":0}\n" else try r.query(&.{ "jqz", "-e", "-f", try r.rule("provider_switch_storage/ledger.jqz"), rows_path });
    const removed_path = try r.c.join(&.{ r.work, "removed.json" });
    try r.c.write(removed_path, ledger);
    const held_path = try r.c.join(&.{ r.work, "present.json" });
    try r.c.writeJson(held_path, held);
    return r.filter("-ne", "future_validation/final.jqz", &.{
        .{ "--slurpfile", "verified", removed_path },
        .{ "--slurpfile", "terminal", collector },
        .{ "--slurpfile", "present", held_path },
        .{ "--argjson", "expected", try r.c.fmt("{d}", .{expected}) },
        .{ "--arg", "status", if (held.array.items.len == 0) "physically_closed" else "retained_by_recorded_guard" },
    }, &.{});
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len == 5 and eq(u8, args[1], "observe")) {
        var r = try R.init(&c, args[2], args[4]);
        return observe(&r, args[3]);
    }
    if (args.len < 7) return error.ExpectedProjectOwnerReadbackNewWorkCountAndLayouts;
    var r = try R.init(&c, args[1], args[4]);
    const result = account(&r, args[2], args[3], try std.fmt.parseInt(usize, args[5], 10), args[6..]) catch |err| {
        if (c.diagnostic) |d| std.log.err("{s}", .{d});
        return err;
    };
    try c.write(try c.join(&.{ r.work, "final.json" }), result);
    try std.Io.File.stdout().writeStreamingAll(c.io, result);
}
