//! Exercise recovery only against private managed fixture owners.
const std = @import("std");
const s = @import("storage_cleanup/cli_fixture.zig");
const r = @import("storage_cleanup/recovery_cli_fixture.zig");
const S = s.S;
const Trial = r.Trial;
const cwd = std.Io.Dir.cwd();
const linux = std.os.linux;
const Scenario = enum { ordinary, positive, @"changed-receipt", @"changed-layout", @"changed-job", @"changed-tree", @"changed-diagnosis", pin, hold, @"other-job", raw, @"excluded-tree", @"known-monitor", @"missing-child", @"denied-authorization", @"wrong-receipt-path", symlink, @"external-hardlink", @"held-release-owner", @"held-release-ancestor", @"retained-member", fifo, @"readonly-directory", @"weaker-policy", @"equal-null-digests", @"equal-malformed-digests", @"live-pid", @"live-family", pending, @"rollback-command", @"rollback-descriptor", @"interrupted-application" };

fn mutation(t: *Trial, kind: Scenario) !void {
    const f = t.f;
    switch (kind) {
        .@"changed-receipt", .@"changed-layout", .@"changed-job" => {
            const path: S = switch (kind) {
                .@"changed-receipt" => r.rec,
                .@"changed-layout" => r.layout,
                else => r.job,
            };
            try f.write(path, try f.fmt("{s}\n", .{try f.read(path)}));
        },
        .@"changed-tree" => try f.write(r.cache, "changed\n"),
        .@"changed-diagnosis" => try f.write(r.run ++ "/diagnosis.md", "changed\n"),
        .pin, .@"weaker-policy" => {
            try f.write("current.sha256", try f.fmt("{s}  {s}\n", .{ try f.digest(r.cache), r.cache }));
            try f.json("docs/storage_cleanup_policy.json", .{ .schema = 1, .minimum_idle_hours = 0, .current_manifests = .{"current.sha256"} });
            if (kind == .@"weaker-policy") {
                try f.holds(&.{r.run});
                try f.json("local-state/storage-cleanup/weaker-holds.json", .{ .schema = 1, .paths = .{} });
                try f.json("docs/weaker-policy.json", .{ .schema = 1, .minimum_idle_hours = 0, .current_manifests = .{}, .holds_file = "local-state/storage-cleanup/weaker-holds.json" });
            }
        },
        .hold => try f.holds(&.{r.run}),
        .@"other-job" => try f.write("local-state/storage-cleanup/jobs/17-99999995.json", try f.read(r.job)),
        .raw => {
            try f.write(r.workspace ++ "/profile.events.jsonl", "raw fixture detail\n");
            try t.plan();
        },
        .@"excluded-tree" => {
            try t.update(r.run ++ "/tree.json", &.{}, "update(.,.options.exclude_paths,[\"local-cache\"])");
            try t.update(r.plan_file, &.{ "--arg", "sha", try f.digest(r.run ++ "/tree.json") }, "update(.,.records[0].tree.sha256,$sha)");
        },
        .@"known-monitor" => {
            try t.update(r.rec, &.{}, "update(update(update(.,.status,\"finished\"),.actual_returncode,0),.returncode,0)");
            try t.plan();
        },
        .@"missing-child" => try cwd.deleteFile(f.c.io, try f.path(r.run ++ "/build.json")),
        .@"denied-authorization" => try t.update(r.plan_file, &.{}, "update(.,.records[0].disposal_authorized,false)"),
        .@"wrong-receipt-path" => {
            try f.write(r.run ++ "/other.json", try f.read(r.rec));
            try t.update(r.plan_file, &.{ "--arg", "path", r.run ++ "/other.json" }, "update(.,.records[0].original_receipt.path,$path)");
        },
        .symlink => {
            try f.write("retained.txt", "outside fixture cache\n");
            try cwd.symLink(f.c.io, try f.path("retained.txt"), try f.path(r.workspace ++ "/link"), .{});
            try t.plan();
        },
        .@"external-hardlink" => {
            try cwd.hardLink(try f.path(r.cache), cwd, try f.path("retained-link"), f.c.io, .{});
            try t.plan();
        },
        .@"held-release-owner", .@"held-release-ancestor" => {
            const root = if (kind == .@"held-release-owner") r.run else std.fs.path.dirname(r.run).?;
            try f.json(try f.fmt("{s}/storage-release.json", .{root}), .{ .schema = "zllvm-storage-release-v1", .state = "held", .run_root = root, .reason = "Independent held release", .producer = try t.reference(r.rec), .retained = .{}, .artifacts = .{} });
        },
        .@"retained-member" => {
            const old = r.other ++ "/old.log";
            try f.write(old, "independent extant detail\n");
            try f.json(r.other ++ "/storage-release.json", .{ .schema = "zllvm-storage-release-v1", .state = "disposable", .run_root = r.other, .reason = "Independent retained member", .producer = try t.reference(r.rec), .retained = .{.{ .path = r.cache, .sha256 = try f.digest(r.cache), .role = "input" }}, .artifacts = .{.{ .path = old, .sha256 = try f.digest(old), .kind = "log" }} });
        },
        .fifo => {
            _ = try f.expect(&.{ "mkfifo", r.workspace ++ "/fifo" }, "fifo.log", 0);
            try t.plan();
        },
        .@"readonly-directory" => {
            _ = try f.expect(&.{ "chmod", "500", r.workspace ++ "/local-cache/o" }, "mode.log", 0);
            try t.plan();
        },
        .@"equal-null-digests", .@"equal-malformed-digests" => {
            const arg = [_]S{ "--argjson", "digest", if (kind == .@"equal-null-digests") "null" else "\"not-a-canonical-sha256\"" };
            try t.update(r.run ++ "/build.json", &arg, "update(.,.compiler_sha256,$digest)");
            try t.update(r.run ++ "/admission.json", &arg, "update(.,.backend_sha256,$digest)");
            try t.plan();
        },
        else => unreachable,
    }
}
fn denial(t: *Trial, kind: Scenario) !i64 {
    const f = t.f;
    var sleeper: ?std.process.Child = null;
    defer if (sleeper) |*child| child.kill(f.c.io);
    if (kind == .@"live-pid" or kind == .@"live-family") {
        sleeper = try std.process.spawn(f.c.io, .{ .argv = &.{ "/usr/bin/setsid", "/bin/sleep", "300" }, .environ_map = &f.env, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
        const pid = sleeper.?.id.?;
        if (kind == .@"live-pid") {
            try t.update(r.rec, &.{ "--argjson", "pid", try f.fmt("{d}", .{pid}) }, "update(.,.pid,$pid)");
            t.pids = try f.c.a.dupe(i32, &.{ pid, 99999992 });
        } else {
            for (0..1000) |_| {
                if (linux.getsid(pid) == @as(usize, @intCast(pid))) break;
                try std.Io.sleep(f.c.io, .fromMilliseconds(5), .awake);
            } else return error.MissingFixtureSession;
            t.groups = try f.c.a.dupe(i32, &.{pid});
            t.sessions = t.groups;
        }
        try t.plan();
    } else try mutation(t, kind);
    const code = try t.deny(kind == .@"weaker-policy");
    switch (kind) {
        .@"held-release-owner", .@"held-release-ancestor", .@"retained-member" => {
            if (code != 0) return error.ExpectedSkippedAction;
            const reason = if (kind == .@"retained-member") "retained evidence of another candidate" else try f.fmt("protected by hold: {s}", .{if (kind == .@"held-release-owner") r.run else std.fs.path.dirname(r.run).?});
            try f.query("refusal-report.json", &.{ "--arg", "reason", reason }, ".actions[0].reason==$reason");
        },
        .@"weaker-policy", .@"equal-null-digests", .@"equal-malformed-digests" => {
            if (code == 0) return error.ExpectedRefusal;
            try f.logContains("action.log", switch (kind) {
                .@"weaker-policy" => "InterruptedWorkspaceRequiresOwnerPolicy",
                .@"equal-null-digests" => "ExpectedString",
                else => "ChildCompilerAdmissionMismatch",
            });
        },
        else => {},
    }
    return code;
}
fn interrupt(t: *Trial) !void {
    const f = t.f;
    for (1..4097) |i| try f.write(try f.fmt(r.workspace ++ "/local-cache/o/item-{d}", .{i}), try f.fmt("owned interruption fixture {d}\n", .{i}));
    try t.plan();
    try t.preserve();
    const log = try cwd.createFile(f.c.io, try f.path("interrupted.log"), .{});
    defer log.close(f.c.io);
    var child = try std.process.spawn(f.c.io, .{ .argv = try std.mem.concat(f.c.a, S, &.{ &.{f.collector}, &r.apply }), .environ_map = &f.env, .cwd = .{ .path = f.root }, .pgid = 0, .stdin = .ignore, .stdout = .{ .file = log }, .stderr = .{ .file = log } });
    defer if (child.id) |owned| {
        _ = linux.kill(-owned, .KILL);
        child.kill(f.c.io);
    };
    const pid = child.id.?;
    const journal = try f.path(r.pending);
    for (0..3000) |_| {
        if (s.u.exists(f.c.io, journal)) break;
        try std.Io.sleep(f.c.io, .fromMilliseconds(10), .awake);
    } else return error.NoPendingJournal;
    if (linux.kill(pid, .STOP) != 0) return error.FixtureStopFailed;
    try t.copy(r.pending, "interrupted-pending.json");
    if (linux.kill(-pid, .KILL) != 0) return error.FixtureInterruptFailed;
    const term = try child.wait(f.c.io);
    if (term != .signal or term.signal != .KILL) return error.UnexpectedInterruptedExit;
    try f.c.write(try f.c.join(&.{ t.evidence, "interrupted-actual-status.txt" }), try f.fmt("{d}\n", .{128 + @as(u32, @backingInt(term.signal))}));
    try t.unchanged();
    try f.expectPath(r.pending, .file);
    for (0..20) |_| {
        _ = try f.clean(&r.apply, "retry.log", null);
        if (std.mem.indexOf(u8, try f.read("retry.log"), "An interrupted cleanup needs review") != null) break;
        try std.Io.sleep(f.c.io, .fromMilliseconds(100), .awake);
    } else return error.RetryWasNotGuarded;
    try t.copy("retry.log", "interrupted-retry.log");
    try t.unchanged();
}
fn exercise(t: *Trial, kind: Scenario, denied: *std.Io.Writer) !void {
    const f = t.f;
    switch (kind) {
        .ordinary => {
            try t.preserve();
            _ = try f.clean(&.{ "release-workspace", "--layout", r.layout, "--reason", "Cannot close an unfinished producer" }, "action.log", null);
            try f.expectPath(r.cache, .file);
            try t.unchanged();
        },
        .positive => {
            try t.preserve();
            _ = try f.clean(&r.args, "dry.log", 0);
            try f.query((try f.receipt("dry.log")).?, &.{}, ".ready==1 and .removed==0 and .actions[0].original_monitor_outcome==\"unknown\"");
            try f.expectPath(r.cache, .file);
            _ = try f.clean(&r.apply, "apply.log", 0);
            try f.expectPath(r.workspace, .absent);
            try f.expectPath(r.run ++ "/checks.workspace-release.json", .absent);
            try t.unchanged();
            try t.copy("apply.log", "positive.log");
        },
        .pending => {
            try f.json(r.pending, .{ .schema = 1, .status = "pending", .fixture = true });
            try t.preserve();
            _ = try f.clean(&r.apply, "action.log", null);
            try f.logContains("action.log", "An interrupted cleanup needs review");
            try f.expectPath(r.cache, .file);
            try t.unchanged();
        },
        .@"rollback-command", .@"rollback-descriptor" => {
            try t.preserve();
            try t.tree("before-rollback.json");
            try t.f.env.put("RECOVERY_ROLLBACK_READER", if (kind == .@"rollback-command") "command" else "descriptor");
            _ = try t.f.expect(try std.mem.concat(f.c.a, S, &.{ &.{t.test_cli}, &r.apply }), "action.log", null);
            try f.logContains("action.log", if (kind == .@"rollback-command") "InterruptedWorkspaceQuarantineCommand" else "InterruptedWorkspaceQuarantineReader");
            try f.expectPath(r.pending, .absent);
            _ = try f.expect(&.{ t.test_cli, "__compare-rollback", try f.path("before-rollback.json"), try f.path(r.workspace) }, "compare.log", 0);
            try t.tree("after-rollback.json");
            try t.unchanged();
        },
        .@"interrupted-application" => try interrupt(t),
        else => try denied.print("{s} {d}\n", .{ @tagName(kind), try denial(t, kind) }),
    }
}
fn run(c: *s.u.Context, argv: []const S) !void {
    if (argv.len != 4) return error.ExpectedCollectorSnapshotAndFixtureCollector;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ExpectedManagedTemp;
    const evidence = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ExpectedManagedEvidence;
    const base = try c.join(&.{ tmp, "recovery-cases" });
    try cwd.createDir(c.io, base, .default_dir);
    var denied = std.Io.Writer.Allocating.init(c.a);
    const real = try cwd.realPathFileAlloc(c.io, argv[1], c.a);
    const snapshot = try cwd.realPathFileAlloc(c.io, argv[2], c.a);
    const fixture_cli = try cwd.realPathFileAlloc(c.io, argv[3], c.a);
    for (std.enums.values(Scenario)) |kind| {
        var t = Trial{ .f = try s.Fixture.init(c, try c.join(&.{ base, @tagName(kind) }), real), .snapshot = snapshot, .test_cli = fixture_cli, .evidence = evidence };
        try t.f.env.put("ZLLVM_REQUIRE_MANAGED_STORAGE", "0");
        try t.make(try t.f.digest(real));
        try exercise(&t, kind, &denied.writer);
        try t.save(@tagName(kind));
        if (kind == .@"readonly-directory") _ = try t.f.expect(&.{ "chmod", "700", r.workspace ++ "/local-cache/o" }, "restore-mode.log", 0);
        try cwd.deleteTree(c.io, t.f.root);
    }
    try cwd.deleteDir(c.io, base);
    if (std.mem.count(u8, denied.written(), "\n") != 26) return error.MissingDenial;
    try c.write(try c.join(&.{ evidence, "denied.txt" }), denied.written());
    try c.writeJson(try c.join(&.{ evidence, "report.json" }), .{ .status = "passed", .positive_dry_and_apply = true, .original_monitor_layout_and_job_unchanged = true, .ordinary_unfinished_release_refused = true, .negative_cases = 26, .canonical_policy_required = true, .equal_null_and_malformed_compiler_digests_refused = true, .quarantine_reader_rollback_cases = 2, .all_original_membership_content_inodes_modes_preserved_before_unlink = true, .root_ctime_change_due_only_to_rename_and_restore = true, .unrelated_candidates_untouched = true, .pending_journal_refused = true, .actual_interrupted_fixture_apply_retained_journal = true, .subsequent_deletion_refused = true, .real_project_mutation = false });
}
pub fn main(init: std.process.Init) !void {
    var c = try s.u.Context.init(init);
    run(&c, try init.minimal.args.toSlice(c.a)) catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
}
