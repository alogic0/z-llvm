//! Whole-compiler workspace release fixtures. Every scenario has its own storage owner.
const std = @import("std");
const s = @import("cli_fixture.zig");
const S = s.S;
const Fixture = s.Fixture;
const u = s.u;
const cwd = std.Io.Dir.cwd();
const run = "local-state/validations/test/batch/compiler/run";
const owner = "local-state/tmp/validations/test/batch/compiler/run/.workspaces";
const report_path = run ++ "/report.json";
const commands_path = run ++ "/commands.json";
const build_path = run ++ "/build-command.json";
const Scenario = enum { complete, bare, incomplete, zero, warmup, @"mismatched-actual", @"mismatched-reported", interrupted, @"runner-error", schema, population, @"wrong-log", @"changed-saved-argv", @"different-command-record", unbound, held, pinned, reader, @"changed-commands", @"changed-report", @"sibling-key", @"sibling-claims-genuine", @"other-workspace", @"other-prefix", @"other-cache", @"duplicate-prefix", @"duplicate-cache", @"prefix-alias", @"equal-cache", @"option-terminator" };
pub const scenarios = std.enums.values(Scenario);

fn buildArgv(f: *Fixture, scenario: Scenario, seed: S, work: S) ![]const S {
    const other = scenario == .@"other-workspace";
    const genuine = scenario == .@"sibling-claims-genuine";
    const prefix = try f.path(try f.fmt("{s}/install", .{if (genuine) owner ++ "/validation" else if (other or scenario == .@"other-prefix") owner ++ "/other" else work}));
    const cache = try f.path(try f.fmt("{s}/local-cache", .{if (genuine) owner ++ "/validation" else if (other or scenario == .@"other-cache") owner ++ "/other" else work}));
    const before: []const S = if (scenario == .@"option-terminator") &.{"--"} else &.{};
    const extra: []const S = switch (scenario) {
        .@"duplicate-prefix" => &.{ "--prefix", try f.path(owner ++ "/other/install") },
        .@"duplicate-cache" => &.{ "--cache-dir", try f.path(owner ++ "/other/local-cache") },
        .@"prefix-alias" => &.{ "-p", try f.path(owner ++ "/other/install") },
        .@"equal-cache" => &.{try f.fmt("--cache-dir={s}", .{try f.path(owner ++ "/other/local-cache")})},
        .warmup => &.{"--help"},
        else => &.{},
    };
    return std.mem.concat(f.c.a, S, &.{ &.{ seed, "build" }, before, &.{ "--cache-dir", cache, "--prefix", prefix }, extra });
}

fn checkComplete(f: *Fixture, work: S, layout: S, release: S) !void {
    const payload = try f.fmt("{s}/payload", .{work});
    try f.expectPath(payload, .file);
    try f.expectPath(release, .file);
    const names = [_]S{ layout, report_path, commands_path, build_path, release };
    const hashes = try f.preserve(&names);
    const original = try f.read(commands_path);
    try f.write(commands_path, try f.fmt("{s}\n", .{original}));
    const changed = try f.observe(&.{ f.collector, "--minimal", "--apply" }, "changed.log");
    try f.write("changed.exit", try f.fmt("{d}\n", .{changed.code}));
    if (changed.code == 0) try f.query((try f.receipt("changed.log")) orelse return error.MissingChangedReceipt, &.{}, ".removed==0");
    try f.expectPath(payload, .file);
    try f.write(commands_path, original);
    _ = try f.clean(&.{"--minimal"}, "review.log", 0);
    try f.expectPath(payload, .file);
    try f.query((try f.receipt("review.log")) orelse return error.MissingReviewReceipt, &.{ "--arg", "work", work }, ".mode==\"review\" and .ready==1 and .removed==0 and .current_integrity_verified and .actions[0].path==$work");
    _ = try f.clean(&.{ "--minimal", "--apply" }, "apply.log", 0);
    try f.query((try f.receipt("apply.log")) orelse return error.MissingApplyReceipt, &.{ "--arg", "work", work }, ".mode==\"apply\" and .removed==1 and .current_integrity_verified and .actions[0].path==$work");
    try f.expectPath(work, .absent);
    try f.verify(&names, hashes);
}

fn save(f: *Fixture, dest: S, source: S, name: S) !void {
    const path = if (std.fs.path.isAbsolute(source)) source else try f.path(source);
    try f.c.copy(path, try f.c.join(&.{ dest, name }));
}

pub fn exercise(parent: *Fixture, scenario: Scenario, evidence: ?S) !void {
    const c = parent.c;
    const name = @tagName(scenario);
    var f = try Fixture.init(c, try parent.path(try parent.fmt("whole-{s}", .{name})), parent.collector);
    try c.mkdir(try f.path("tools"));
    // Only existence is inspected in this fixture. The collector never runs a producer.
    try f.write("tools/clean-storage", "whole-compiler fixture\n");
    try f.env.put("ZLLVM_STORAGE_ROOT", f.root);
    const sibling = scenario == .@"sibling-key" or scenario == .@"sibling-claims-genuine";
    const key: S = if (sibling) "sibling" else "validation";
    const work = try f.fmt(owner ++ "/{s}", .{key});
    const payload = try f.fmt("{s}/payload", .{work});
    try f.write(payload, "owned scratch\n");
    const layout = try f.fmt(run ++ "/{s}.storage-layout.json", .{key});
    const release = try f.fmt(run ++ "/{s}.workspace-release.json", .{key});
    const seed = try f.path("seed");
    const build = try buildArgv(&f, scenario, seed, work);
    try f.json(build_path, build);
    const timed = try std.mem.concat(c.a, S, &.{ &.{ "/usr/bin/time", "-f", "wall_seconds=%e\nmax_rss_kb=%M\nexit_status=%x", "-o", try f.path(run ++ "/build.time"), "--" }, build });
    const commands = .{.{ .argv = timed, .stdout = try f.path(if (scenario == .@"wrong-log") run ++ "/warmup.stdout" else run ++ "/build.stdout"), .stderr = try f.path(run ++ "/build.stderr"), .outcome = if (scenario == .interrupted) @as(S, "timed_out") else "completed", .actual_returncode = if (scenario == .@"mismatched-actual") @as(u8, 2) else 1, .returncode = if (scenario == .@"mismatched-reported") @as(u8, 2) else 1 }};
    try f.json(commands_path, commands);
    const schema: S = if (scenario == .schema) "another-producer" else "whole-compiler-diagnostic-v1";
    const pop: S = if (scenario == .population) "single-module" else "whole-zig-compiler";
    if (scenario == .bare) {
        try f.json(report_path, .{ .schema = schema, .population = pop, .status = "blocked" });
    } else {
        var report = try u.toValue(c.a, .{ .schema = schema, .population = pop, .status = "blocked", .build_completed = scenario != .incomplete, .build_returncode = if (scenario == .zero) @as(u8, 0) else 1, .zig_emitter = .{ .path = seed }, .commands = commands });
        if (scenario == .@"runner-error") try u.put(c.a, &report, "runner_error", u.s("early failure"));
        try f.json(report_path, report);
    }
    if (scenario == .@"changed-saved-argv") try f.json(build_path, try std.mem.concat(c.a, S, &.{ build, &.{"--another-argument"} }));
    if (scenario == .@"different-command-record") try f.write(commands_path, "[]\n");
    const Binding = struct { path: S, sha256: S };
    const diagnostics = [_]Binding{.{ .path = commands_path, .sha256 = try f.digest(commands_path) }};
    var packet = .{ .schema = "zllvm-storage-workspace-v1", .evidence_root = run, .temporary_root = work, .key = key, .state = "retained", .lifetime = "pipeline", .result = Binding{ .path = report_path, .sha256 = try f.digest(report_path) }, .diagnostics = @as([]const Binding, if (scenario == .unbound) &.{} else &diagnostics) };
    try f.json(layout, packet);
    if (scenario == .@"sibling-claims-genuine") {
        try f.write(owner ++ "/validation/payload", "genuine producer scratch\n");
        packet.key = "validation";
        packet.temporary_root = owner ++ "/validation";
        try f.json(run ++ "/validation.storage-layout.json", packet);
    }
    if (scenario == .@"changed-report" or scenario == .@"changed-commands") {
        const p = if (scenario == .@"changed-report") report_path else commands_path;
        try f.write(p, try f.fmt("{s}\n", .{try f.read(p)}));
    }
    if (scenario == .held) try f.holds(&.{run});
    if (scenario == .pinned) {
        try f.write(run ++ "/maintained.sha256", try f.fmt("{s}  {s}\n", .{ try f.digest(payload), payload }));
        try f.json("docs/storage_cleanup_policy.json", .{ .schema = 1, .minimum_idle_hours = 0, .current_manifests = .{run ++ "/maintained.sha256"} });
    }
    const lease = if (scenario == .reader) try cwd.createFile(c.io, try f.path("local-state/storage-cleanup/cleanup.lock"), .{ .lock = .shared }) else null;
    defer if (lease) |l| l.close(c.io);
    if (scenario == .complete) {
        _ = try f.clean(&.{ "--minimal", "--apply" }, "before.log", 0);
        try f.expectPath(payload, .file);
        try f.expectPath(release, .absent);
    }
    const result = try f.clean(&.{ "release-workspace", "--layout", layout, "--reason", "Terminal selector refusal diagnosed; object and trace consumers closed" }, "release.log", if (scenario == .complete) 0 else null);
    try f.write("release.exit", try f.fmt("{d}\n", .{result.code}));
    if (scenario == .complete) {
        try checkComplete(&f, work, layout, release);
    } else {
        try f.expectPath(payload, .file);
        try f.expectPath(release, .absent);
        if (scenario == .@"sibling-claims-genuine") {
            try f.expectPath(owner ++ "/validation/payload", .file);
            try f.expectPath(run ++ "/validation.workspace-release.json", .absent);
        }
    }
    if (evidence) |e| {
        const dest = try c.join(&.{ e, name });
        try cwd.createDir(c.io, dest, .default_dir);
        for ([_]S{ layout, report_path, commands_path, build_path, "release.log", "release.exit" }, [_]S{ "layout.fixture.json", "producer.fixture.json", "commands.json", "build-command.json", "release.log", "release.exit" }) |source, target| try save(&f, dest, source, target);
        if (scenario == .@"sibling-claims-genuine") try save(&f, dest, run ++ "/validation.storage-layout.json", "genuine-owner.fixture.json");
        if (scenario == .complete) {
            try save(&f, dest, release, "release.fixture.json");
            try save(&f, dest, "changed.exit", "changed.exit");
            for ([_]S{ "before", "changed", "review", "apply" }) |action| {
                const log = try f.fmt("{s}.log", .{action});
                try save(&f, dest, log, log);
                if (try f.receipt(log)) |path| try save(&f, dest, path, try f.fmt("{s}.receipt.json", .{action}));
            }
        }
    }
    try c.print("whole-compiler workspace {s} passed\n", .{name});
}
