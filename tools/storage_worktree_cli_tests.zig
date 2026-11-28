const std = @import("std");
const s = @import("storage_cleanup/cli_fixture.zig");
const F = s.Fixture;
const S = s.S;
const u = s.u;
const cwd = std.Io.Dir.cwd();
const base = "local-state/validations/worktree/batch/";
const temp = "local-state/tmp/validations/worktree/batch/";
const work = "/.workspaces/check";
const literal_args = [_]S{ "spaces * ; $(must-not-run)", "", "--", "--retain-products", "two\nlines" };
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn checkArgs(actual: []const S, expected: []const S) !void {
    if (actual.len != expected.len) return error.WrongArgCount;
    for (actual, expected) |got, want| if (!eq(got, want)) return error.WrongArgValue;
}

fn helper(c: *u.Context, args: []const S, name: S) !void {
    if (eq(name, "clean-storage")) {
        const pre = args.len == 3 and eq(args[1], "--minimal") and eq(args[2], "--apply");
        if (pre) {
            for ([_]S{ "ZLLVM_REQUIRE_MANAGED_STORAGE", "ZLLVM_EVIDENCE_ROOT", "ZLLVM_TEMPORARY_ROOT", "ZLLVM_RUN_ROOT", "ZLLVM_TEMP_ROOT" }) |key| if (c.env.contains(key)) return error.MaintenanceHasProducerEnvironment;
            if (eq(c.env.get("CLEANUP_TEST_PRE_FAIL") orelse "0", "1")) std.process.exit(23);
            return std.process.replace(c.io, .{ .argv = &.{ c.env.get("CLEANUP_TEST_BINARY").?, "--minimal", "--apply" }, .environ_map = &c.env });
        }
        if (args.len != 3 or !eq(args[1], "__finish-job")) return error.BadTerminalHook;
        _ = c.capture(&.{ c.env.get("CLEANUP_TEST_BINARY").?, "--minimal", "--apply" }) catch {};
        std.process.exit(try std.fmt.parseInt(u8, args[2], 10));
    }
    if (eq(name, "zig")) {
        if (eq(args[1], "build-exe")) {
            for (args[2..]) |arg| if (std.mem.startsWith(u8, arg, "-femit-bin=")) {
                try cwd.copyFile(c.env.get("CLEANUP_TEST_RUNNER").?, cwd, arg["-femit-bin=".len..], c.io, .{});
                return;
            };
            return error.MissingBootstrapOutput;
        }
        const module = try c.join(&.{ c.env.get("CLEANUP_STORAGE_ROOT").?, "tools/run_native_canary.zig" });
        if (args.len < 6) return error.UnknownZigInvocation;
        try checkArgs(args[1..6], &.{ "run", "-O", "ReleaseFast", module, "--" });
        try checkArgs(args[6..], &literal_args);
        return std.process.replace(c.io, .{ .argv = &.{try c.join(&.{ c.env.get("CLEANUP_SOURCE_ROOT").?, "tools/produce" })}, .environ_map = &c.env });
    }
    const evidence = c.env.get("ZLLVM_RUN_ROOT").?;
    if (eq(name, "check-boundary")) {
        if (eq(args[1], "absent")) {
            if (u.exists(c.io, c.env.get("CLEANUP_PRIOR_TEMP").?)) return error.OldWorkspaceStillPresent;
        } else if (eq(args[1], "input")) {
            try c.copy(args[2], try c.join(&.{ evidence, "consumed.txt" }));
        } else return error.InvalidBoundaryTest;
        return c.print("boundary command completed\n", .{});
    }
    const actual = try cwd.realPathFileAlloc(c.io, ".", c.a);
    if (!eq(actual, c.env.get("CLEANUP_SOURCE_ROOT").?)) return error.WrongProducerCwd;
    const scratch = c.env.get("ZLLVM_TEMP_ROOT").?;
    if (eq(name, "custom command")) {
        if (!eq(c.env.get("ZLLVM_REQUIRE_MANAGED_STORAGE").?, "1")) return error.ExpectedManaged;
        try checkArgs(args[1..], &literal_args);
        try c.write(try c.join(&.{ evidence, "argument.txt" }), args[1]);
        try c.write(try c.join(&.{ scratch, "output.o" }), "temporary object\n");
        return c.print("custom diagnostic\n", .{});
    }
    if (!eq(c.env.get("ZLLVM_STORAGE_ROOT").?, c.env.get("CLEANUP_STORAGE_ROOT").?)) return error.WrongOwner;
    const cache = c.env.get("ZIG_LOCAL_CACHE_DIR").?;
    try c.mkdir(cache);
    try c.mkdir(c.env.get("ZIG_GLOBAL_CACHE_DIR").?);
    try c.write(try c.join(&.{ scratch, "product" }), "temporary product\n");
    try c.write(try c.join(&.{ cache, "object" }), "private cache\n");
    try c.print("external-source diagnostic\n", .{});
    std.process.exit(try std.fmt.parseInt(u8, c.env.get("CLEANUP_TEST_EXIT") orelse "0", 10));
}

const Trial = struct {
    f: *F,
    src: S,
    runner: S,
    launcher: S,
    producer: S,
    boundary: S,
    fn invoke(t: Trial, name: S, code: u8) !void {
        try t.f.env.put("CLEANUP_TEST_EXIT", try t.f.fmt("{d}", .{code}));
        _ = try t.f.expect(&.{ t.runner, "--output-root", try t.f.fmt("{s}/" ++ base ++ "{s}", .{ t.f.root, name }), "check", "--", t.producer }, try t.f.fmt("{s}.log", .{name}), code);
    }
    fn launch(t: Trial, args: []const S, log: S, code: i64) !void {
        _ = try t.f.expect(try std.mem.concat(t.f.c.a, S, &.{ &.{ t.launcher, "--project-root", t.src, "--storage-root", t.f.root }, args }), log, code);
    }
    fn deferred(t: Trial, name: S) !void {
        const lease = try cwd.createFile(t.f.c.io, try t.f.path("local-state/storage-cleanup/cleanup.lock"), .{ .lock = .shared });
        defer lease.close(t.f.c.io);
        try t.invoke(name, 0);
        try t.f.expectPath(try t.f.fmt(temp ++ "{s}" ++ work ++ "/product", .{name}), .file);
    }
};

fn run(c: *u.Context, argv: []const S) !void {
    if (argv.len != 3) return error.ExpectedCollectorAndRunner;
    const root = try c.fmt("{s}/zllvm-worktree-{d}", .{ c.env.get("TMPDIR") orelse "/tmp", std.os.linux.getpid() });
    const collector = try cwd.realPathFileAlloc(c.io, argv[1], c.a);
    const runner = try cwd.realPathFileAlloc(c.io, argv[2], c.a);
    var f = try F.init(c, try c.join(&.{ root, "owner" }), collector);
    const src = try c.join(&.{ root, "source-worktree" });
    const launcher = try f.path("tools/run-validation");
    const producer = try c.join(&.{ src, "tools/produce" });
    for ([_]S{ "run_checked.zig", "run_native_canary.zig" }) |name| try f.write(try f.fmt("tools/{s}", .{name}), "// launcher fixture\n");
    try cwd.copyFile(try c.join(&.{"tools/run-validation"}), cwd, launcher, c.io, .{});
    try f.copySelf("tools/clean-storage");
    try f.copySelf("tools/produce");
    _ = try f.expect(&.{ "git", "init", "-q" }, "init.log", 0);
    _ = try f.expect(&.{ "git", "add", ".zigversion", "src", "tools", "docs" }, "add.log", 0);
    _ = try f.expect(&.{ "git", "-c", "user.name=StorageTest", "-c", "user.email=storage-test@example.invalid", "commit", "-qm", "fixture" }, "commit.log", 0);
    _ = try f.expect(&.{ "git", "worktree", "add", "-q", "--detach", src }, "worktree.log", 0);
    for ([_]S{ "ZLLVM_PROJECT_ROOT", "CLEANUP_SOURCE_ROOT" }) |key| try f.env.put(key, src);
    for ([_]S{ "ZLLVM_STORAGE_ROOT", "CLEANUP_STORAGE_ROOT" }) |key| try f.env.put(key, f.root);
    try f.env.put("ZLLVM_REQUIRE_MANAGED_STORAGE", "1");
    const boundary = try c.join(&.{ src, "tools/check-boundary" });
    const t = Trial{ .f = &f, .src = src, .runner = runner, .launcher = launcher, .producer = producer, .boundary = boundary };
    for ([_]S{ "passed", "failed" }, [_]u8{ 0, 7 }) |name, code| {
        try t.invoke(name, code);
        const path = try f.fmt(base ++ "{s}/check.json", .{name});
        try f.query(path, &.{ "--arg", "cwd", src }, ".cwd==$cwd");
        try f.expectPath(try f.fmt(base ++ "{s}/check.storage-layout.json", .{name}), .file);
        try f.expectPath(try f.fmt(temp ++ "{s}" ++ work ++ "{s}", .{ name, if (code == 0) "" else "/product" }), if (code != 0) .file else .absent);
        if (u.exists(c.io, try c.join(&.{ src, "local-state" }))) return error.SourceStorage;
    }
    _ = f.env.swapRemove("CLEANUP_TEST_EXIT");
    const nested = try f.path(base ++ "nested");
    _ = try f.expect(&.{ runner, "--output-root", nested, "outer", "--", runner, "--output-root", try f.path(base ++ "nested/child"), "inner", "--", producer }, "nested.log", 0);
    try f.expectPath(base ++ "nested/child/inner.storage-layout.json", .file);
    try f.expectPath(temp ++ "nested/.workspaces/outer", .absent);
    try f.expectPath(temp ++ "nested/child/.workspaces/inner", .absent);
    for ([_]S{ src, f.root }) |owner| {
        const bad = try c.join(&.{ owner, "local-state/isolated/run" });
        _ = try f.expect(&.{ runner, "--output-root", bad, "rejected", "--", "touch", try f.path("should-not-run") }, "bad-run.log", null);
        if (u.exists(c.io, bad)) return error.CreatedUnmanaged;
        try f.expectPath("should-not-run", .absent);
    }
    try cwd.symLink(c.io, src, try f.path(base ++ "alias"), .{ .is_directory = true });
    _ = try f.expect(&.{ runner, "--output-root", try f.path(base ++ "alias/escape"), "rejected", "--", "true" }, "alias.log", null);
    if (u.exists(c.io, try c.join(&.{ src, "escape" }))) return error.CreatedEscapedOutput;
    const keep = try c.join(&.{ src, "keep.o" });
    try c.write(keep, "keep source artifact\n");
    try f.env.put("ZLLVM_PROJECT_ROOT", f.root);
    _ = f.env.swapRemove("ZLLVM_REQUIRE_MANAGED_STORAGE");
    _ = try f.clean(&.{ "--minimal", "--apply" }, "repeat.log", 0);
    try f.expectPath("local-state/storage-cleanup/pending.json", .absent);
    if (!u.exists(c.io, keep)) return error.RemovedSourceArtifact;
    try f.env.put("ZLLVM_REQUIRE_MANAGED_STORAGE", "1");
    try f.env.put("ZLLVM_PROJECT_ROOT", src);
    try f.copySelf("zig");
    try f.env.put("ZIG", try f.path("zig"));
    try f.env.put("CLEANUP_TEST_RUNNER", runner);
    try t.launch(&([_]S{ "--output-root", base ++ "launcher", "check", "run_native_canary" } ++ literal_args), "launcher.log", 0);
    try f.expectPath(base ++ "launcher/check.storage-layout.json", .file);
    try f.expectPath(temp ++ "launcher" ++ work, .absent);
    const custom = try c.join(&.{ src, "tools/custom command" });
    for ([_]S{ custom, boundary }) |path| try cwd.copyFile(try f.path("zig"), cwd, path, c.io, .{});
    for ([_]S{ "command", "command-pipeline" }, 0..) |name, i| {
        const dir = try f.fmt(base ++ "{s}", .{name});
        const options: []const S = if (i == 1) &.{"--retain-products"} else &.{};
        try t.launch(try std.mem.concat(c.a, S, &.{ options, &.{ "--output-root", dir, "check", "--command", custom }, &literal_args }), try f.fmt("{s}.log", .{name}), 0);
        try f.expectText(try f.fmt("{s}/argument.txt", .{dir}), literal_args[0]);
        try f.expectPath(try f.fmt("{s}/check.json", .{dir}), .file);
        try f.expectPath(try f.fmt(temp ++ "{s}" ++ work ++ "{s}", .{ name, if (i == 0) "" else "/output.o" }), if (i == 1) .file else .absent);
    }
    try t.deferred("deferred-stage");
    try f.env.put("CLEANUP_PRIOR_TEMP", try f.path(temp ++ "deferred-stage" ++ work));
    try t.launch(&.{ "--output-root", base ++ "retry-before-next", "check", "--command", boundary, "absent" }, "retry-before-next.log", 0);
    try f.expectPath(temp ++ "deferred-stage" ++ work, .absent);
    try f.expectPath(temp ++ "failed" ++ work ++ "/product", .file);
    try f.expectPath(temp ++ "command-pipeline" ++ work ++ "/output.o", .file);
    _ = f.env.swapRemove("CLEANUP_PRIOR_TEMP");
    for ([_]S{ "busy", "failed" }, 0..) |name, i| {
        const lease = if (i == 0) try cwd.createFile(c.io, try f.path("local-state/storage-cleanup/cleanup.lock"), .{ .lock = .shared }) else null;
        defer if (lease) |lock| lock.close(c.io);
        try f.env.put("CLEANUP_TEST_PRE_FAIL", if (i == 1) "1" else "0");
        try f.env.put("CLEANUP_TEST_EXIT", "7");
        const log = try f.fmt("pre-{s}.log", .{name});
        try t.launch(&.{ "--output-root", try f.fmt(base ++ "pre-{s}", .{name}), "check", "--command", producer }, log, 7);
        try f.logContains(log, "Storage cleanup before validation deferred");
        try f.expectPath(try f.fmt(temp ++ "pre-{s}" ++ work ++ "/product", .{name}), .file);
    }
    _ = f.env.swapRemove("CLEANUP_TEST_PRE_FAIL");
    try f.env.put("ZLLVM_PROJECT_ROOT", src);
    try t.deferred("queued-stage");
    const queued = temp ++ "queued-stage" ++ work ++ "/product";
    try t.launch(&.{ "--output-root", base ++ "consume-queued", "check", "--command", boundary, "input", try f.path(queued) }, "consume-queued.log", 0);
    try f.expectText(base ++ "consume-queued/consumed.txt", "temporary product\n");
    try f.expectPath(queued, .absent);
    _ = try f.expect(&.{ launcher, "--output-root", base ++ "empty", "check", "--command" }, "empty-command.log", 2);
    try f.expectPath(base ++ "empty", .absent);
    try t.launch(&.{ "--output-root", base ++ "bad-name", "../escape", "--command", "false" }, "bad-label.log", 2);
    try f.logContains("bad-label.log", "managed output must be under ");
    try t.launch(&.{ "--output-root", base ++ "bad-name", "check", "../run_native_canary" }, "bad-tool.log", 2);
    try f.logContains("bad-tool.log", "unknown validation tool");
    try f.expectPath(base ++ "bad-name", .absent);
    if (u.exists(c.io, try c.join(&.{ src, "local-state" }))) return error.SourceStorage;
    try cwd.deleteTree(c.io, root);
    try c.print("Worktree CLI, literal argv and invalid-invocation checks passed.\n", .{});
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    const name = std.fs.path.basename(args[0]);
    for ([_]S{ "clean-storage", "produce", "zig", "custom command", "check-boundary" }) |helper_name| if (eq(name, helper_name)) return helper(&c, args, name);
    run(&c, args) catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
}
