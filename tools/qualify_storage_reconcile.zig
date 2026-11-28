//! Public CLI controls for batch reconciliation under a disposable storage owner.
const std = @import("std");
const support = @import("storage_cleanup/cli_fixture.zig");
const u = support.u;
const S = support.S;
const Fixture = support.Fixture;
const batch = "local-state/validations/example/batch";
const old_stage = batch ++ "/a";
const old = old_stage ++ "/checks.storage-layout.json";
const root = "local-state/tmp/validations/example/batch/a/.workspaces/checks";
const big: u64 = 9_007_199_254_740_993;

fn writeLayout(f: *Fixture, stage: S, key: S, exists: bool) !void {
    const temp = try f.fmt("local-state/tmp/{s}/.workspaces/{s}", .{ stage["local-state/".len..], key });
    try f.json(try f.fmt("{s}/{s}.storage-layout.json", .{ stage, key }), .{
        .schema = "zllvm-storage-workspace-v1",
        .key = key,
        .temporary_root = temp,
        .evidence_root = stage,
        .state = "disposable",
        .lifetime = "validation",
    });
    if (exists) try f.c.mkdir(try f.path(temp));
}

fn runCase(f: *Fixture, tool: S, name: S, mode: S, scope: S, output: S, flag: S, floor: S, code: i64) !support.Observation {
    return f.expect(&.{ tool, "reconcile", f.root, batch, scope, output, mode, flag, floor }, try f.fmt("{s}.log", .{name}), code);
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    errdefer if (c.diagnostic) |detail| std.log.err("{s}", .{detail});
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 2) return error.ExpectedAccountExecutable;
    const tool = try std.Io.Dir.cwd().realPathFileAlloc(c.io, args[1], c.a);
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ExpectedManagedWorkspace;
    var f = try Fixture.init(&c, try c.join(&.{ tmp, "owner" }), tool);
    try f.env.put("ZLLVM_PROJECT_ROOT", c.root); // Query policies live in the source checkout.
    try writeLayout(&f, batch ++ "/b", "checks", true);
    try writeLayout(&f, batch ++ "/b/inner", "nested", true);
    try writeLayout(&f, old_stage, "checks", false);
    try c.mkdir(std.fs.path.dirname(try f.path(root)).?);
    const marker = "retention.md";
    try f.write(marker, "fixture horizon\n");
    const stat = try std.Io.Dir.cwd().statFile(c.io, try f.path(marker), .{});
    const stamp = @divFloor(stat.mtime.nanoseconds, std.time.ns_per_s) * std.time.ns_per_s;
    const floor = try f.fmt("{d}", .{stamp});
    const tx = try f.fmt("local-state/retirements/automatic-storage-cleanup/{d}-1", .{stamp});
    const report = try f.fmt("{s}/report.json", .{tx});
    const journal = try f.fmt("{s}/actions.jsonl", .{tx});
    try f.json(report, .{
        .schema = "zllvm-storage-cleanup-v1",
        .status = "complete",
        .mode = "apply",
        .current_integrity_verified = true,
        .actions = .{.{
            .producer = old,
            .path = root,
            .run_root = old_stage,
            .kind = "temporary_workspace",
            .metadata = .{ .kind = "directory" },
            .measured = true,
            .reason = null,
            .status = "removed",
            .file_count = 1,
            .allocated_bytes = big,
            .reclaimed_file_bytes = big,
            .retained = .{.{ .path = old, .sha256 = try f.digest(old) }},
        }},
        .removed = 1,
        .reclaimed_allocated_file_bytes = big,
    });
    try f.json(journal, .{ .phase = "removed", .action = 0, .reclaimed_file_bytes = big });
    const mixed = try runCase(&f, tool, "mixed", "direct", "interim", try f.path("mixed"), "--since-ns", floor, 0);
    if (!std.mem.eql(u8, mixed.stdout, "true\n{\"key\":\"removed\",\"count\":1}\n{\"key\":\"present\",\"count\":1}\n")) return error.UnexpectedDirectPopulation;
    const actions = try f.read("mixed/interim-removals.jsonl");
    const expected = try f.fmt("{{\"layout\":\"{s}\",\"path\":\"{s}\",\"report\":\"{s}\",\"reclaimed\":9007199254740993}}\n", .{ old, root, report });
    if (!std.mem.eql(u8, actions, expected)) return error.RemovalBytesChanged;
    _ = try runCase(&f, tool, "nested", "recursive", "interim", try f.path("nested"), "--since-file", marker, 0);
    try f.logContains("nested.log", "{\"key\":\"present\",\"count\":2}");
    try f.logContains("nested/layouts.txt", "/b/inner/nested.storage-layout.json");
    try f.expectText("nested/interim-removals.jsonl", expected);
    const rejected = try f.path("rejected");
    _ = try runCase(&f, tool, "final-present", "direct", "final", rejected, "--since-file", marker, 1);
    try f.logContains("final-present.log", "FinalWorkspacePresent");
    _ = try runCase(&f, tool, "after", "direct", "interim", rejected, "--since-ns", try f.fmt("{d}", .{stamp + 1}), 1);
    try f.logContains("after.log", "MissingRemoval");
    _ = try runCase(&f, tool, "overlap", "direct", "interim", try f.path(root), "--since-ns", floor, 1);
    try f.logContains("overlap.log", "OutputOverlapsWorkspace");
    try f.expectPath(root, .absent);
    const alias = try f.path("workspace-link");
    try std.Io.Dir.cwd().symLink(c.io, std.fs.path.dirname(try f.path(root)).?, alias, .{ .is_directory = true });
    _ = try runCase(&f, tool, "alias", "direct", "interim", try f.path("workspace-link/checks"), "--since-ns", floor, 1);
    try f.expectPath(root, .absent);
    try std.Io.Dir.cwd().deleteFile(c.io, alias);
    try f.json(journal, .{ .phase = "removed", .action = 0, .reclaimed_file_bytes = big - 1 });
    _ = try runCase(&f, tool, "wrong-journal", "direct", "interim", rejected, "--since-ns", floor, 1);
    try f.logContains("wrong-journal.log", "removal_journal_mismatch");
    try f.expectPath("rejected", .absent);
    try c.print("Reconciliation passed direct and recursive mixed-ledger, exact large integer, inclusive floors, final/present, output-overlap, alias and rejected-journal controls.\n", .{});
}
