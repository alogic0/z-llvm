//! Exercises the production accounting path on a saved ledger and disposable native collector fixtures.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const account = @import("account_validation_storage.zig").account;
const observeOnce = @import("account_validation_storage.zig").observeOnce;
const group = "local-state/validations/fixture/batch-01/group";
const owner = group ++ "/storage/close-01";
const report = "local-state/retirements/automatic-storage-cleanup/123-1/report.json";
const journal = "local-state/retirements/automatic-storage-cleanup/123-1/actions.jsonl";
const stages = [_][]const u8{ group ++ "/first", group ++ "/second" };
const layouts = [_][]const u8{ stages[0] ++ "/checks.storage-layout.json", stages[1] ++ "/checks.storage-layout.json" };
fn write(r: rec.Records, path: []const u8, bytes: []const u8) !void {
    const full = try r.path(path);
    try r.c.mkdir(std.fs.path.dirname(full).?);
    try r.c.write(full, bytes);
}
const Case = enum { held, mixed, missing, absent_journal, ambiguous };

fn releaseOrder(c: *u.Context, project: []const u8, batch: []const u8, tmp: []const u8, out: []const u8) !void {
    const group_path = try c.fmt("{s}/select-body-current-release-audit-01", .{batch});
    const layout = try c.fmt("{s}/checks-01/checks.storage-layout.json", .{group_path});
    var real = try rec.Records.init(c, project, try c.join(&.{ out, "release-order-command" }));
    const original = try real.read(try c.fmt("{s}/storage.json", .{group_path}));
    const work = try c.join(&.{ out, "release-order" });
    const ledger = try real.query(&.{
        c.env.get("ZIG") orelse "zig", "run",     "-O",    "ReleaseFast", try c.join(&.{ c.root, "tools/account_validation_storage.zig" }),
        "--",                          "observe", project, layout,        work,
    });
    if (!std.mem.eql(u8, ledger, original) or
        !std.mem.eql(u8, try c.read(try c.join(&.{ work, "removed.json" })), original)) return error.ReleaseOrderLedgerDiffers;

    // Copy only the immutable inputs into a private project. Simulate the
    // journal and the collector's successive atomic report publications.
    const project_copy = try c.join(&.{ tmp, "transaction-order" });
    try c.mkdir(project_copy);
    var r = try rec.Records.init(c, project_copy, try c.join(&.{ out, "transaction-order" }));
    const stage_result = try c.fmt("{s}/checks-01/checks.json", .{group_path});
    const transaction = "local-state/retirements/automatic-storage-cleanup/1795450708358640606-3377084";
    const saved_report = transaction ++ "/report.json";
    const saved_journal = transaction ++ "/actions.jsonl";
    for ([_][]const u8{ layout, stage_result, saved_journal }) |file| try write(r, file, try real.read(file));
    if (try observeOnce(&r, layout) != null) return error.JournalOnlyAccepted;
    const complete = try real.read(saved_report);
    var snapshot = (try u.json.parse(c.a, complete)).value;
    for ([_][]const u8{ "reviewed", "applying" }) |status| {
        try u.put(c.a, &snapshot, "status", u.s(status));
        try write(r, saved_report, try r.encode(snapshot));
        if (try observeOnce(&r, layout) != null) return error.IntermediateReportAccepted;
    }
    if (r.sequence != 0) return error.PrematureVerifierInvocation;
    try write(r, saved_report, complete);
    const final = try observeOnce(&r, layout) orelse return error.CompletedRemovalMissed;
    if (!std.mem.eql(u8, final, original)) return error.ReleaseOrderLedgerDiffers;
    try c.write(try c.join(&.{ r.work, "removed.json" }), final);
}
fn fixture(c: *u.Context, tmp: []const u8, out: []const u8, case: Case) !void {
    const name = @tagName(case);
    const project = try c.join(&.{ tmp, name });
    try c.mkdir(project);
    var r = try rec.Records.init(c, project, try c.join(&.{ out, name }));
    var actions = u.array(c.a);
    for (stages, layouts, 0..) |stage, layout, i| {
        const root = try c.fmt("local-state/tmp/validations/fixture/batch-01/group/{s}/.workspaces/checks", .{std.fs.path.basename(stage)});
        const removed = i == 1 and case != .held;
        if (!removed) try c.mkdir(try r.path(root));
        try write(r, layout, try r.encode(.{ .schema = "zllvm-storage-workspace-v1", .key = "checks", .evidence_root = stage, .temporary_root = root, .state = "disposable", .lifetime = "validation" }));
        const fields = .{ .path = root, .producer = layout, .run_root = stage, .kind = "temporary_workspace", .metadata = .{ .kind = "directory" }, .status = if (removed) "removed" else "skipped", .reason = if (removed) @as(?[]const u8, null) else @as(?[]const u8, "active consumer"), .allocated_bytes = @as(usize, 4096), .reclaimed_file_bytes = @as(usize, if (removed) 4096 else 0), .file_count = 1, .measured = true, .retained = .{.{ .path = layout, .sha256 = try u.json.str(try r.identity(layout), "sha256") }} };
        try u.add(&actions, (try u.json.parse(c.a, try r.encode(fields))).value);
    }
    const any_removed = case != .held;
    try write(r, report, try r.encode(.{
        .schema = "zllvm-storage-cleanup-v1",
        .status = "complete",
        .mode = "apply",
        // A real no-candidate collection skips the deletion integrity check.
        .current_integrity_verified = any_removed,
        .actions = actions,
        .removed = @as(usize, if (any_removed) 1 else 0),
        .reclaimed_allocated_file_bytes = @as(usize, if (any_removed) 4096 else 0),
    }));
    const line = "{\"phase\":\"removed\",\"action\":1,\"reclaimed_file_bytes\":4096}\n";
    if (case != .held and case != .absent_journal) try write(r, journal, switch (case) {
        .missing => "",
        .ambiguous => line ++ line,
        else => line,
    });
    try write(r, owner ++ "/collection.path", report ++ "\n");
    try write(r, owner ++ "/terminal.exit", "0\n");
    try write(r, owner ++ "/release-first.exit", "1\n");
    try write(r, owner ++ "/release-first.log", "active consumer\n");
    try write(r, owner ++ "/collector.log", "Cleanup complete: " ++ report ++ "\n");
    if (account(&r, owner, layouts[0], 2, layouts[0..1])) |_| return error.OmittedLayoutAccepted else |err| if (err != error.WrongLayoutCount) return err;
    const bytes = account(&r, owner, layouts[0], 2, &layouts) catch |err| {
        if (case == .absent_journal and err == error.FileNotFound) {
            try c.write(try c.join(&.{ r.work, "expected-rejection.txt" }), "FileNotFound: " ++ journal ++ "\n");
            return;
        }
        if ((case == .missing or case == .ambiguous) and err == error.ValidationFailed) {
            // Prove that the deliberately malformed journal, specifically, was rejected.
            const last = try c.read(try c.fmt("{s}/query-{d}.stderr", .{ r.work, r.sequence }));
            if (std.mem.indexOf(u8, last, "removal_journal_mismatch") == null) return error.UnexpectedRejection;
            try c.write(try c.join(&.{ r.work, "expected-rejection.txt" }), last);
            return;
        }
        return err;
    };
    if (case != .held and case != .mixed) return error.BadJournalAccepted;
    const v = (try u.json.parse(c.a, bytes)).value;
    const removed: usize = if (case == .held) 0 else 1;
    if ((try u.json.arr(v, "present_roots")).len != 2 - removed or (try u.json.arr(v, "removed_roots")).len != removed or
        (try u.json.arr(v, "distinct_removal_reports")).len != removed or
        try u.json.integer(try u.json.field(v, "removed_files")) != removed or
        try u.json.integer(try u.json.field(v, "scoped_reclaimed_allocated_file_bytes")) != removed * 4096 or
        try u.json.integer(try u.json.field(v, "checked_layouts")) != 2) return error.WrongFixtureDisposition;
    const first = (try u.json.arr(v, "present_roots"))[0];
    if (!u.json.is(try u.json.field(v, "status"), "retained_by_recorded_guard") or
        !u.json.is(try u.json.field(first, "reason"), "active consumer") or
        !u.json.is(try u.json.field(first, "release_log"), owner ++ "/release-first.log") or
        try u.json.integer(try u.json.field(first, "release_exit")) != 1) return error.WrongHoldReason;
    try c.write(try c.join(&.{ r.work, "final.json" }), bytes);
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 3) return error.ExpectedProjectAndSavedGroup;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, args[1], try c.join(&.{ out, "genuine" }));
    const historical_script = try c.fmt("{s}/storage/account.sh", .{args[2]});
    const other_script = try c.fmt("{s}/select-body-current-attempts-01/storage/account.sh", .{std.fs.path.dirname(args[2]).?});
    const scripts = .{ try r.identity(historical_script), try r.identity(other_script) };
    if (!std.mem.eql(u8, try u.json.str(scripts[0], "sha256"), try u.json.str(scripts[1], "sha256"))) return error.DifferentAccountingScripts;
    try c.writeJson(try c.join(&.{ out, "original-account-scripts.json" }), scripts);
    const saved = try r.load(try c.fmt("{s}/storage/final.json", .{args[2]}));
    var paths: std.ArrayList([]const u8) = .empty;
    for (try u.json.arr(saved, "removed_roots")) |row| try paths.append(c.a, try u.json.str(row, "layout"));
    const bytes = try account(&r, try c.fmt("{s}/storage/close-01", .{args[2]}), try c.fmt("{s}/readback-01/checks.storage-layout.json", .{args[2]}), 8, paths.items);
    const original = try r.read(try c.fmt("{s}/storage/final.json", .{args[2]}));
    if (!std.mem.eql(u8, original, bytes)) return error.HistoricalLedgerBytesDiffer;
    try c.write(try c.join(&.{ r.work, "final.json" }), bytes);
    for ([_]Case{ .held, .mixed, .missing, .absent_journal, .ambiguous }) |case| try fixture(&c, tmp, out, case);
    try releaseOrder(&c, args[1], std.fs.path.dirname(args[2]).?, tmp, out);
    try c.write(try c.join(&.{ out, "qualification.txt" }), "Historical ledger byte-identical. All-held, mixed, missing and ambiguous journal controls passed. Release-order ledger byte-identical. Journal-only, reviewed and applying snapshots stayed pending before verifier entry.\n");
}
