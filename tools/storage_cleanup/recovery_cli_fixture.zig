const std = @import("std");
const s = @import("cli_fixture.zig");
const S = s.S;
const F = s.Fixture;
pub const run = "local-state/validations/orphan-fixture/batch-01/owners/owner";
pub const workspace = "local-state/tmp/validations/orphan-fixture/batch-01/owners/owner/.workspaces/checks";
pub const cache = workspace ++ "/local-cache/o/cache";
pub const pending = "local-state/storage-cleanup/pending.json";
pub const job = "local-state/storage-cleanup/jobs/17-99999992.json";
pub const rec = run ++ "/checks.json";
pub const layout = run ++ "/checks.storage-layout.json";
pub const plan_file = run ++ "/recovery.json";
pub const other = "local-state/validations/orphan-fixture/batch-01/unrelated";
const other_work = "local-state/tmp/validations/orphan-fixture/batch-01/unrelated/.workspaces/checks";
pub const args = [_]S{ "recover-interrupted-workspace", "--review", plan_file, "--minimal" };
pub const apply = args ++ [_]S{"--apply"};
const cwd = std.Io.Dir.cwd();
const Ref = struct { path: S, sha256: S };
pub const Trial = struct {
    f: F,
    snapshot: S,
    test_cli: S,
    evidence: S,
    pids: []const i32 = &.{ 99999991, 99999992 },
    groups: []const i32 = &.{99999993},
    sessions: []const i32 = &.{99999994},
    identities: []S = &.{},
    pub fn reference(t: Trial, path: S) !Ref {
        return .{ .path = path, .sha256 = try t.f.digest(path) };
    }
    pub fn tree(t: Trial, to: S) !void {
        const observed = try t.f.expect(&.{ t.snapshot, try t.f.path(workspace) }, "snapshot.log", 0);
        try t.f.write(to, observed.stdout);
    }
    pub fn plan(t: Trial) !void {
        try t.tree(run ++ "/tree.json");
        try t.f.json(plan_file, .{ .schema = "zllvm-interrupted-workspace-recovery-v1", .case = "lost-monitor-completed-compiler-build", .review = try t.reference(run ++ "/review.md"), .records = .{.{
            .layout = try t.reference(layout),
            .original_receipt = try t.reference(rec),
            .original_job = try t.reference(job),
            .original_monitor_outcome = "unknown",
            .outer_observation = try t.reference(run ++ "/outer.json"),
            .child_build = try t.reference(run ++ "/build.json"),
            .admission = try t.reference(run ++ "/admission.json"),
            .diagnosis = try t.reference(run ++ "/diagnosis.md"),
            .tree = try t.reference(run ++ "/tree.json"),
            .processes = .{ .observation = try t.reference(run ++ "/processes.txt"), .pids = t.pids, .groups = t.groups, .sessions = t.sessions },
            .consumers_closed = true,
            .disposal_authorized = true,
            .reason = "Synthetic isolated recovery fixture; original monitor outcome stays unknown",
        }} });
    }
    pub fn make(t: Trial, compiler: S) !void {
        const f = t.f;
        try f.write("fixture-only.marker", "interrupted-recovery-fixture\n");
        try f.write(cache, "private compiled cache fixture\n");
        try f.write(workspace ++ "/global-cache/o/cache", "private global cache fixture\n");
        try f.json(layout, .{ .schema = "zllvm-storage-workspace-v1", .evidence_root = run, .temporary_root = workspace, .key = "checks", .state = "active", .lifetime = "validation", .result = null, .diagnostics = .{} });
        try f.json(rec, .{ .status = "running", .actual_returncode = null, .returncode = null, .pid = 99999991, .started_ns = 17, .cwd = f.root, .storage = .{ .layout = try f.path(layout), .evidence_root = try f.path(run), .temporary_root = try f.path(workspace), .lifetime = "validation" } });
        try f.json(job, .{ .schema = "zllvm-storage-job-v1", .state = "running", .run_root = run, .working_directory = ".", .external_working_directory = null, .producer = .{ .path = rec, .sha256 = "" }, .started_ns = 17 });
        try f.json(run ++ "/outer.json", .{ .observed_outer_session_returncode = 143, .original_managed_final_exit_available = false });
        try f.json(run ++ "/build.json", .{ .schema = "zllvm-compiler-build-v1", .compiler_sha256 = compiler, .environment = .{ .ZIG_LOCAL_CACHE_DIR = try f.path(workspace ++ "/local-cache"), .ZIG_GLOBAL_CACHE_DIR = try f.path(workspace ++ "/global-cache") }, .command = .{ .actual_returncode = 0, .returncode = 0, .outcome = "completed", .cwd = f.root } });
        try f.json(run ++ "/admission.json", .{ .status = "passed", .exact_completed_child_build_adopted = true, .actual_sdk_build_returncode = 0, .original_monitor_terminal_exit_available = false, .backend_sha256 = compiler });
        try f.write(run ++ "/diagnosis.md", "Isolated fixture diagnosis; original monitor exit is unknown.\n");
        try f.write(run ++ "/processes.txt", "Synthetic test process topology; no project producer claim.\n");
        try f.write(run ++ "/review.md", "Fixture-only explicit storage disposal review, no producer completion.\n");
        try t.plan();
        try f.write(other_work ++ "/retained", "unrelated disposable workspace must survive explicit recovery\n");
        try f.json(other ++ "/checks.json", .{ .status = "passed" });
        try f.json(other ++ "/checks.storage-layout.json", .{ .schema = "zllvm-storage-workspace-v1", .evidence_root = other, .temporary_root = other_work, .key = "checks", .state = "disposable", .lifetime = "validation", .result = try t.reference(other ++ "/checks.json"), .diagnostics = .{} });
    }
    pub fn update(t: Trial, path: S, params: []const S, query: S) !void {
        const cmd = try std.mem.concat(t.f.c.a, S, &.{ &.{t.f.env.get("JQZ") orelse "jqz"}, params, &.{ query, path } });
        const out = try t.f.expect(cmd, "edit.log", 0);
        try t.f.write(path, out.stdout);
    }
    pub fn preserve(t: *Trial) !void {
        const paths = [_]S{ rec, layout, job };
        t.identities = try t.f.preserve(&paths);
        var w = std.Io.Writer.Allocating.init(t.f.c.a);
        for (paths, t.identities) |p, h| try w.writer.print("{s}  {s}\n", .{ h, try t.f.path(p) });
        try t.f.write("original-identities.txt", w.written());
    }
    pub fn unchanged(t: Trial) !void {
        try t.f.verify(&.{ rec, layout, job }, t.identities);
        try t.f.expectText(other_work ++ "/retained", "unrelated disposable workspace must survive explicit recovery\n");
    }
    pub fn copy(t: Trial, from: S, to: S) !void {
        const dest = try t.f.c.join(&.{ t.evidence, to });
        try t.f.c.mkdir(std.fs.path.dirname(dest).?);
        try t.f.c.copy(try t.f.path(from), dest);
    }
    pub fn save(t: Trial, name: S) !void {
        for ([_]S{ "action.log", "dry.log", "apply.log", "interrupted.log", "retry.log", "original-identities.txt", "refusal-report.json", "refusal-tree.json", "before-rollback.json", "after-rollback.json" }) |p| {
            if (s.u.exists(t.f.c.io, try t.f.path(p))) try t.copy(p, try t.f.fmt("cases/{s}/{s}", .{ name, p }));
        }
        try t.copy(job, try t.f.fmt("cases/{s}/source-job.json.record", .{name}));
        for ([_]S{ rec, layout, plan_file }) |p| try t.copy(p, try t.f.fmt("cases/{s}/{s}.record", .{ name, std.fs.path.basename(p) }));
    }
    pub fn deny(t: *Trial, weaker: bool) !i64 {
        try t.preserve();
        try t.tree("refusal-tree.json");
        const cmd = try std.mem.concat(t.f.c.a, S, &.{ &.{t.f.collector}, &apply, if (weaker) &.{ "--policy", "docs/weaker-policy.json" } else &.{} });
        const out = try t.f.observe(cmd, "action.log");
        if (out.code == 0) {
            const p = (try t.f.receipt("action.log")) orelse return error.MissingRefusalReport;
            try t.f.query(p, &.{ "--arg", "path", workspace }, ".ready==0 and .removed==0 and length(.actions)==1 and .actions[0].path==$path and .actions[0].status==\"skipped\"");
            try t.f.write("refusal-report.json", try t.f.read(p));
        }
        try t.f.expectPath(cache, .file);
        try t.f.expectPath(pending, .absent);
        try t.unchanged();
        _ = try t.f.expect(&.{ t.snapshot, "--verify", try t.f.path("refusal-tree.json") }, "verify.log", 0);
        return out.code;
    }
};
