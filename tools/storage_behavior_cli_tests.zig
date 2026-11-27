const std = @import("std");
const s = @import("storage_cleanup/cli_fixture.zig");
const F = s.Fixture;
const S = s.S;
const u = s.u;
const cwd = std.Io.Dir.cwd();
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn contains(a: S, b: S) bool {
    return std.mem.indexOf(u8, a, b) != null;
}

fn deliver(c: *u.Context, argv: []const S, path: S) !void {
    // The capture proxy binds its delivered artifact to the stdout descriptor.
    const file = try cwd.createFile(c.io, path, .{});
    defer file.close(c.io);
    const term = try s.runCommand(c, argv, &c.env, .inherit, file, .stderr());
    if (term != .exited) return error.FixtureChildFailed;
    if (term.exited != 0) std.process.exit(term.exited);
}
fn frontend(c: *u.Context, argv: []const S) !void {
    if (argv.len < 2 or !eq(argv[1], "test")) return error.InvalidFrontendArgs;
    var local: S = "";
    var global: S = "";
    var exe: S = "";
    for (argv[1..], 1..) |word, i| {
        if (eq(word, "--cache-dir")) local = argv[i + 1];
        if (eq(word, "--global-cache-dir")) global = argv[i + 1];
        if (std.mem.startsWith(u8, word, "-femit-bin=")) exe = word["-femit-bin=".len..];
    }
    const work = std.fs.path.dirname(exe) orelse return error.MissingExecutable;
    const tmp = c.env.get("TMPDIR") orelse return error.MissingTemp;
    if (!eq(local, try c.join(&.{ work, "local-cache" })) or !eq(global, try c.join(&.{ work, "global-cache" })) or !eq(tmp, try c.join(&.{ work, "temp" }))) return error.BadWorkspace;
    for ([_]S{ local, global }) |dir| {
        try c.mkdir(try c.join(&.{ dir, "o" }));
        try c.write(try c.join(&.{ dir, "o/cache" }), "private compiler cache\n");
    }
    // The copied executable emits the two fixture test outcomes when invoked as behavior.
    try cwd.copyFile(try cwd.realPathFileAlloc(c.io, "/proc/self/exe", c.a), cwd, exe, c.io, .{});
    if (c.env.get("ZLLVM_WHOLE_CAPTURE_ROOT")) |captures| {
        if (c.env.get("ZLLVM_EVIDENCE_ROOT")) |e| {
            if (!eq(captures, try c.join(&.{ e, "captures" })) or !eq(c.env.get("ZLLVM_TEMPORARY_ROOT").?, work) or !eq(c.env.get("ZLLVM_REQUIRE_MANAGED_STORAGE").?, "1")) return error.BadCaptureRoots;
        }
        if (!eq(c.env.get("ZLLVM_WHOLE_PROFILE_EVENTS").?, "1")) return error.MissingProfile;
        if (contains(work, "/local-failed/")) {
            try c.mkdir(try c.join(&.{ captures, "123" }));
            try c.mkdir(try c.join(&.{ work, "captures/123" }));
            try c.write(try c.join(&.{ captures, "123/input.ll" }), "unique captured input\n");
            try c.write(try c.join(&.{ captures, "123/profile.events.jsonl" }), "raw compiler events\n");
            try c.write(try c.join(&.{ captures, "123/invocation.json" }), "{\"object_complete\":false}\n");
            try c.write(try c.join(&.{ work, "captures/123/local.o" }), "partial object\n");
            std.process.exit(7);
        }
        const probe = try c.join(&.{ tmp, "probe.ll" });
        try c.write(probe, "target triple = \"x86_64-unknown-linux-gnu\"\ndefine i64 @probe(i64 %x) {\nentry:\n  %y = add i64 %x, 1\n  ret i64 %y\n}\n");
        const backend = c.env.get("ZLLVM_EXE").?;
        const obj = try c.join(&.{ work, "delivered.o" });
        if (eq(c.env.get("ZLLVM_PIPELINE") orelse "", "preopt")) {
            if (!eq(c.env.get("ZLLVM_ZIG_MODE").?, "ReleaseSafe")) return error.BadCompilerMode;
            const optimized = try c.join(&.{ work, "optimized.ll" });
            const here = try cwd.realPathFileAlloc(c.io, ".", c.a);
            const rel = try std.fs.path.relativeAlloc(c.a, here, &c.env, here, probe);
            try deliver(c, &.{ backend, "--passes=zig-release-safe-accepted", "--input-limit=67108864", rel }, optimized);
            try deliver(c, &.{ backend, "--emit=obj", "--target=x86_64-unknown-linux-gnu", "--input-limit=67108864", try std.fs.path.relativeAlloc(c.a, here, &c.env, here, optimized) }, obj);
        } else try deliver(c, &.{ backend, "--emit=obj", "--target=x86_64-unknown-linux-gnu", probe }, obj);
        try c.write(c.env.get("ZLLVM_MARKER_PATH").?, "local proxy delivered an object\n");
    }
    if (contains(work, "/failed/")) std.process.exit(7);
}
const Trial = struct {
    f: *F,
    runner: S,
    auditor: S,
    backend: S,
    evidence: S,
    temporary: S,
    fn args(t: Trial, dir: S, local: bool) ![]const S {
        const f = t.f;
        return f.c.a.dupe(S, &.{ t.runner, "--output-root", try f.path(dir), "--compiler", try f.path("frontend"), "--zig-source", try f.path("upstream"), "--libc-file", try f.path("libc.txt"), "--mode", "ReleaseSafe", "--route", if (local) "local" else "llvm" });
    }
    fn release(t: Trial, name: S, reason: S) !void {
        const f = t.f;
        const layout = try f.fmt("{s}/{s}/validation.storage-layout.json", .{ t.evidence, name });
        _ = try f.clean(&.{ "release-workspace", "--layout", layout, "--reason", reason }, try f.fmt("{s}-release.log", .{name}), 0);
        _ = try f.clean(&.{ "--minimal", "--apply" }, try f.fmt("{s}-release-apply.log", .{name}), 0);
        try f.expectPath(try f.fmt("{s}/{s}/.workspaces/validation", .{ t.temporary, name }), .absent);
    }
    fn audit(t: Trial, dir: S, capture: S, suffix: S, code: i64, log: S) !void {
        const f = t.f;
        _ = try f.expect(&.{ t.auditor, "--capture-root", try f.path(dir), "--capture-directory", capture, "--census", try f.path("census.jsonl"), "--output-root", try f.path(try f.fmt("{s}/{s}", .{ dir, suffix })) }, log, code);
    }
    fn captures(t: Trial, name: S, dir: S, report: S, managed: bool) !void {
        const f = t.f;
        const c = f.c;
        try f.query(report, &.{}, "length(.captures)==1 and .captures[0].object_complete==true");
        const json = try c.load(try f.path(report));
        const entry = (try u.get(json, "captures")).array.items[0];
        const capture = try u.str(entry, "directory");
        const obj = try u.str(try u.get(entry, "object"), "path");
        if (!u.exists(c.io, obj)) return error.MissingObject;
        try t.audit(dir, capture, "audit", 0, try f.fmt("audit-{s}.log", .{name}));
        try f.query(try f.fmt("{s}/audit/report.json", .{dir}), &.{}, ".status==\"passed\" and .definitions==1");
        if (eq(name, "preopt-passed")) {
            const optimized = try u.str(try u.get((try u.get(json, "optimizations")).array.items[0], "output"), "path");
            const saved = try f.fmt("{s}.saved", .{optimized});
            try cwd.rename(optimized, cwd, saved, c.io);
            try c.write(optimized, "changed optimizer output\n");
            try t.audit(dir, capture, "audit-chain-changed", 1, "audit-chain-changed.log");
            try f.logContains("audit-chain-changed.log", "OptimizerArtifactChanged");
            try cwd.rename(saved, cwd, optimized, c.io);
        }
        const evidence_obj = try c.join(&.{ capture, "local.o" });
        if (managed) {
            if (u.exists(c.io, evidence_obj)) return error.UnexpectedEvidenceObject;
            try c.copy(obj, evidence_obj);
            const saved = try f.fmt("{s}.saved", .{obj});
            try cwd.rename(obj, cwd, saved, c.io);
            try t.audit(dir, capture, "audit-missing", 1, "audit-missing.log");
            try f.logContains("audit-missing.log", "FileNotFound");
            try cwd.rename(saved, cwd, obj, c.io);
            try cwd.deleteFile(c.io, evidence_obj);
        } else if (!eq(obj, evidence_obj)) return error.WrongLegacyObject;
    }
};
fn run(c: *u.Context, argv: []const S) !void {
    if (argv.len != 5) return error.ExpectedCollectorBehaviorAuditorBackend;
    var tools: [4]S = undefined;
    for (argv[1..], &tools) |arg, *out| out.* = try cwd.realPathFileAlloc(c.io, arg, c.a);
    const root = try c.fmt("{s}/zllvm-behavior-storage-{d}", .{ c.env.get("TMPDIR") orelse "/tmp", std.os.linux.getpid() });
    var f = try F.init(c, root, tools[0]);
    try f.env.put("ZLLVM_STORAGE_ROOT", root);
    try f.env.put("PATH", try f.fmt("{s}:{s}", .{ try f.path("bin"), f.env.get("PATH").? }));
    try f.write("tools/clean-storage", "# fixture storage owner\n");
    try f.write("upstream/test/behavior.zig", "// fixture upstream input\n");
    try c.mkdir(try f.path("upstream/lib"));
    try f.write("libc.txt", "fixture libc\n");
    try f.write("backend", "fixture backend identity\n");
    for ([_]S{ "bin/git", "frontend", "optimizer-failure" }) |path| try f.copySelf(path);
    try f.write("census.jsonl", "{\"event\":\"function\",\"function\":\"probe\",\"selected\":true}\n{\"event\":\"complete\",\"examined\":1,\"selected\":1,\"failed\":0}\n");
    const batch = std.fs.path.basename(root);
    const t = Trial{ .f = &f, .runner = tools[1], .auditor = tools[2], .backend = tools[3], .evidence = try f.fmt("local-state/validations/behavior/{s}", .{batch}), .temporary = try f.fmt("local-state/tmp/validations/behavior/{s}", .{batch}) };
    const cases = [_]S{ "passed", "pipeline", "failed", "local-failed", "legacy", "local-passed", "legacy-local", "preopt-reference", "preopt-passed", "preopt-failed" };
    var identities: [cases.len][]S = undefined;
    const reference = try f.fmt("{s}/preopt-reference/report.json", .{t.evidence});
    for (cases, 0..) |name, i| {
        const managed = !std.mem.startsWith(u8, name, "legacy");
        const dir = if (managed) try f.fmt("{s}/{s}", .{ t.evidence, name }) else name;
        const work = if (managed) try f.fmt("{s}/{s}/.workspaces/validation", .{ t.temporary, name }) else name;
        const local = contains(name, "local") or eq(name, "preopt-passed") or eq(name, "preopt-failed");
        const preopt = std.mem.startsWith(u8, name, "preopt");
        const code: u8 = if (contains(name, "failed")) 1 else 0;
        const options: []const S = if (eq(name, "pipeline")) &.{ "--retain-products", "--reference-report", try f.path(try f.fmt("{s}/passed/report.json", .{t.evidence})) } else if (eq(name, "local-failed")) &.{ "--zllvm", try f.path("backend"), "--profile-events" } else if (eq(name, "preopt-reference")) &.{ "--test-filter", "probe" } else if (preopt) &.{ "--zllvm", if (code == 1) try f.path("optimizer-failure") else t.backend, "--local-pipeline", "preopt", "--profile-events", "--test-filter", "probe", "--retain-products", "--reference-report", try f.path(reference), "--reference-sha256", try f.digest(reference) } else if (eq(name, "local-passed")) &.{ "--zllvm", t.backend, "--profile-events", "--retain-products" } else if (local) &.{ "--zllvm", t.backend, "--profile-events" } else &.{};
        try f.env.put("ZLLVM_REQUIRE_MANAGED_STORAGE", if (managed) "1" else "0");
        _ = try f.expect(try std.mem.concat(c.a, S, &.{ try t.args(dir, local), options }), try f.fmt("{s}.log", .{name}), code);
        const report = try f.fmt("{s}/report.json", .{dir});
        const commands = try f.fmt("{s}/commands.json", .{dir});
        try f.expectPath(try f.fmt("{s}/behavior", .{work}), .file);
        try f.expectPath(report, .file);
        try f.expectPath(commands, .file);
        if (managed) {
            try f.expectPath(try f.fmt("{s}/local-cache", .{dir}), .absent);
            try f.expectPath(try f.fmt("{s}/behavior", .{dir}), .absent);
            try f.expectPath(try f.fmt("{s}/validation.storage-layout.json", .{dir}), .file);
        }
        try f.query(report, &.{}, if (code == 0) ".status==\"passed\" and .tests==2 and .outcomes[1].outcome==\"SKIP\"" else ".status==\"failed\" and .error==\"BehaviorCompileFailed\"");
        if (eq(name, "preopt-passed")) {
            try f.query(report, &.{}, "length(.optimizations)==1 and .optimizations[0].optimization_complete and .optimizations[0].object_complete==false and .captures[0].object_delivered and .stage_chains_complete and .reference_outcomes_match");
            try f.expectPath(try f.fmt("{s}/space.json", .{dir}), .file);
        }
        if (eq(name, "preopt-failed")) try f.query(report, &.{}, "length(.optimizations)==1 and length(.captures)==0 and .optimizations[0].optimization_complete==false and .optimizations[0].output_delivered==false and .optimizations[0].returncode==7");
        _ = f.env.swapRemove("ZLLVM_REQUIRE_MANAGED_STORAGE");
        if (local and code == 0) try t.captures(name, dir, report, managed);
        identities[i] = try f.preserve(&.{ report, commands });
        _ = try f.clean(&.{ "--minimal", "--apply" }, try f.fmt("collect-{s}.log", .{name}), 0);
        if (eq(name, "passed") or eq(name, "preopt-reference")) try f.expectPath(work, .absent) else try f.expectPath(try f.fmt("{s}/behavior", .{work}), .file);
        try f.verify(&.{ report, commands }, identities[i]);
    }
    for ([_]S{ "reference", "reserve" }, 0..) |guard, i| {
        const name = try f.fmt("preopt-guard-{s}", .{guard});
        const dir = try f.fmt("{s}/{s}", .{ t.evidence, name });
        const extra: []const S = if (i == 1) &.{ "--reserve-bytes", "2000000000000" } else &.{};
        const hash: S = if (i == 0) "0000000000000000000000000000000000000000000000000000000000000000" else try f.digest(reference);
        const args = try std.mem.concat(c.a, S, &.{ try t.args(dir, true), &.{ "--zllvm", t.backend, "--local-pipeline", "preopt", "--test-filter", "probe", "--reference-report", try f.path(reference), "--reference-sha256", hash }, extra });
        try f.env.put("ZLLVM_REQUIRE_MANAGED_STORAGE", "1");
        _ = try f.expect(args, try f.fmt("guard-{s}.log", .{guard}), 1);
        _ = f.env.swapRemove("ZLLVM_REQUIRE_MANAGED_STORAGE");
        const report = try f.fmt("{s}/report.json", .{dir});
        try f.query(report, &.{ "--arg", "expected", if (i == 0) "ReferenceIdentityChanged" else "InsufficientAdmissionSpace" }, ".error==$expected");
        if (i == 1) try f.query(report, &.{}, ".status==\"failed\" and .resource_stop and .failure_stage==\"disk-admission\"");
        try f.expectPath(try f.fmt("{s}/compile.stderr", .{dir}), .absent);
        try t.release(name, "Intentional pre-compilation guard verified");
    }
    for ([_]S{ "llvm", "Debug" }, 0..) |name, i| {
        const dir = try f.fmt("reject-{s}", .{name});
        const extra: []const S = if (i == 0) &.{ "--mode", "ReleaseSafe", "--route", "llvm" } else &.{ "--mode", "Debug", "--route", "local", "--zllvm", t.backend };
        _ = try f.expect(try std.mem.concat(c.a, S, &.{ &.{ t.runner, "--output-root", try f.path(dir), "--local-pipeline", "preopt" }, extra }), try f.fmt("{s}.log", .{dir}), null);
        try f.expectPath(dir, .absent);
    }
    for ([_]S{ "input.ll", "profile.events.jsonl" }) |p| try f.expectPath(try f.fmt("{s}/local-failed/captures/123/{s}", .{ t.evidence, p }), .file);
    const partial = try f.fmt("{s}/local-failed/.workspaces/validation/captures/123/local.o", .{t.temporary});
    try f.expectPath(partial, .file);
    for ([_]usize{ 1, 5, 8, 9, 2 }) |i| {
        try t.release(cases[i], "Fixture results, audit and intentional failure diagnostics reviewed");
        try f.verify(&.{ try f.fmt("{s}/{s}/report.json", .{ t.evidence, cases[i] }), try f.fmt("{s}/{s}/commands.json", .{ t.evidence, cases[i] }) }, identities[i]);
    }
    try f.expectPath(partial, .file);
    _ = try f.expect(&.{ t.runner, "--output-root", try f.path("unmanaged-retention"), "--mode", "ReleaseSafe", "--route", "llvm", "--retain-products" }, "reject.log", null);
    try f.expectPath("unmanaged-retention", .absent);
    try cwd.deleteTree(c.io, root);
    try c.print("Eleven behavior storage CLI checks and preopt chain, mutation and admission controls passed.\n", .{});
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const argv = try init.minimal.args.toSlice(c.a);
    const name = std.fs.path.basename(argv[0]);
    if (eq(name, "frontend")) return frontend(&c, argv);
    if (eq(name, "behavior")) return std.Io.File.stderr().writeStreamingAll(c.io, "1/2 first...OK\n2/2 second...SKIP\n");
    if (eq(name, "git")) {
        if (argv.len < 4 or !eq(argv[1], "-C")) return error.FixtureGitArgs;
        if (eq(argv[3], "rev-parse")) return c.print("1c08b09d1c847f4f02c8216e3b62df323861a437\n", .{});
        if (!eq(argv[3], "diff")) return error.FixtureGitArgs;
        return;
    }
    if (eq(name, "optimizer-failure")) {
        if (argv.len < 2 or !std.mem.startsWith(u8, argv[1], "--passes=")) std.process.exit(93);
        try c.print("partial optimizer output\n", .{});
        std.debug.print("injected optimizer failure\n", .{});
        std.process.exit(7);
    }
    run(&c, argv) catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
}
