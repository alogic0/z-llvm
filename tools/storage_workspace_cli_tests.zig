//! Exercise the checked runner and collector as separate processes in private owners.
const std = @import("std");
const support = @import("storage_cleanup/cli_fixture.zig");
const whole = @import("storage_cleanup/whole_workspace_cli.zig");
const Fixture = support.Fixture;
const S = support.S;
const u = support.u;
const cwd = std.Io.Dir.cwd();
const base = "local-state/validations/test/batch/";
const temp = "local-state/tmp/validations/test/batch/";
const work = "/.workspaces/check";

fn hook(c: *u.Context, args: []const S) !void {
    if (args.len != 3 or !std.mem.eql(u8, args[1], "__finish-job") or c.env.contains("ZLLVM_RUN_ROOT") or c.env.contains("ZLLVM_TEMP_ROOT")) return error.InvalidFinishProtocol;
    _ = try c.capture(&.{ c.env.get("CLEANUP_TEST_BINARY").?, "--minimal", "--apply" });
    std.process.exit(try std.fmt.parseInt(u8, args[2], 10));
}
fn produce(c: *u.Context) !void {
    const dirs = [_]S{ "ZIG_LOCAL_CACHE_DIR", "ZIG_GLOBAL_CACHE_DIR", "ZLLVM_TEMP_ROOT", "ZLLVM_RUN_ROOT", "TMPDIR" };
    const files = [_]S{ "o/compiler", "o/object", "test-exe", "analysis.txt", "test" };
    const data = [_]S{ "temporary compiler\n", "temporary global cache\n", "temporary executable\n", "kept analysis\n", "transient file\n" };
    for (dirs, files, data) |key, name, bytes| {
        const p = try c.join(&.{ c.env.get(key).?, name });
        try c.mkdir(std.fs.path.dirname(p).?);
        try c.write(p, bytes);
    }
    if (std.mem.eql(u8, c.env.get("CLEANUP_RAW_TRACE") orelse "0", "1"))
        try c.write(try c.join(&.{ c.env.get("ZLLVM_TEMP_ROOT").?, "profile.events.jsonl" }), "unique raw trace\n");
    try c.print("retained command diagnostic\n", .{});
    std.process.exit(try std.fmt.parseInt(u8, c.env.get("CLEANUP_TEST_EXIT") orelse "0", 10));
}
fn managed(f: *Fixture, runner: S, name: S, retain: bool, exit: i64) !void {
    const run = try f.fmt(base ++ "{s}", .{name});
    const options: []const S = if (retain) &.{"--retain-products"} else &.{};
    const args = try std.mem.concat(f.c.a, S, &.{ &.{runner}, options, &.{ "--output-root", try f.path(run), "check", "--", try f.path("tools/produce") } });
    _ = try f.expect(args, try f.fmt("{s}.log", .{name}), exit);
}
fn apply(f: *Fixture, log: S) !void {
    _ = try f.clean(&.{ "--minimal", "--apply" }, log, 0);
}
fn release(f: *Fixture, scenario: S, log: S, code: ?i64) !void {
    _ = try f.clean(&.{ "release-workspace", "--layout", try f.fmt(base ++ "{s}/check.storage-layout.json", .{scenario}), "--reason", if (std.mem.eql(u8, scenario, "failure")) "Resolved fixture failure" else "All comparison consumers completed" }, log, code);
}

fn lifecycle(f: *Fixture, runner: S) !void {
    const c = f.c;
    for ([_]S{ "success", "failure", "held", "raw" }) |name| {
        const run = try f.fmt(base ++ "{s}", .{name});
        const product = try f.fmt(temp ++ "{s}" ++ work, .{name});
        try f.write(try f.fmt("{s}/input.ll", .{run}), "unique retained input\n");
        const code: u8 = if (std.mem.eql(u8, name, "failure")) 7 else 0;
        try f.holds(if (std.mem.eql(u8, name, "held")) &.{run} else &.{});
        try f.env.put("CLEANUP_TEST_EXIT", try f.fmt("{d}", .{code}));
        try f.env.put("CLEANUP_RAW_TRACE", if (std.mem.eql(u8, name, "raw")) "1" else "0");
        try managed(f, runner, name, false, code);
        try f.expectPath(try f.fmt("{s}/check.storage-layout.json", .{run}), .file);
        if ((try f.read(try f.fmt("{s}/check.log", .{run}))).len == 0) return error.EmptyLog;
        try f.expectText(try f.fmt("{s}/analysis.txt", .{run}), "kept analysis\n");
        try f.expectText(try f.fmt("{s}/input.ll", .{run}), "unique retained input\n");
        try f.expectPath(try f.fmt("{s}/local-cache", .{run}), .absent);
        try f.query(try f.fmt("{s}/check.json", .{run}), &.{ "--arg", "e", try f.path(run), "--arg", "w", try f.path(product) }, ".storage.evidence_root==$e and .storage.temporary_root==$w and .storage.lifetime==\"validation\" and length(.storage.caller_owned_overrides)==0");
        if (std.mem.eql(u8, name, "success")) try f.expectPath(product, .absent) else try f.expectPath(try f.fmt("{s}/test-exe", .{product}), .file);
    }
    _ = f.env.swapRemove("CLEANUP_TEST_EXIT");
    _ = f.env.swapRemove("CLEANUP_RAW_TRACE");
    try f.env.put("ZIG_LOCAL_CACHE_DIR", try f.path("shared-cache"));
    try managed(f, runner, "override", false, 0);
    _ = f.env.swapRemove("ZIG_LOCAL_CACHE_DIR");
    try f.expectPath("shared-cache/o/compiler", .file);
    try f.query(base ++ "override/check.json", &.{ "--arg", "path", try f.path("shared-cache") }, "length(.storage.caller_owned_overrides)==1 and .storage.caller_owned_overrides[0].variable==\"ZIG_LOCAL_CACHE_DIR\" and .storage.caller_owned_overrides[0].path==$path");
    try f.expectPath(temp ++ "override" ++ work, .absent);
    try apply(f, "repeat.log");
    try f.expectPath("local-state/storage-cleanup/pending.json", .absent);
    try f.expectPath(temp ++ "failure" ++ work ++ "/test-exe", .file);
    try f.expectPath(temp ++ "raw" ++ work ++ "/profile.events.jsonl", .file);
    try f.holds(&.{base ++ "failure"});
    try release(f, "failure", "release-held.log", null);
    try f.expectPath(base ++ "failure/check.workspace-release.json", .absent);
    try f.holds(&.{});
    const failed = [_]S{ base ++ "failure/check.json", base ++ "failure/check.log" };
    const saved = try f.preserve(&failed);
    try release(f, "failure", "release.log", 0);
    try f.expectPath(temp ++ "failure" ++ work ++ "/test-exe", .file);
    try apply(f, "release-apply.log");
    try f.expectPath(temp ++ "failure" ++ work, .absent);
    try f.verify(&failed, saved);
    try f.expectPath(temp ++ "raw" ++ work ++ "/profile.events.jsonl", .file);
    try managed(f, runner, "pipeline", true, 0);
    try f.expectPath(temp ++ "pipeline" ++ work ++ "/test-exe", .file);
    try f.query(base ++ "pipeline/check.storage-layout.json", &.{}, ".lifetime==\"pipeline\" and .state==\"retained\"");
    try f.query(base ++ "pipeline/check.json", &.{}, ".storage.lifetime==\"pipeline\"");
    const kept = [_]S{ base ++ "pipeline/check.json", base ++ "pipeline/check.log", base ++ "pipeline/analysis.txt" };
    const hashes = try f.preserve(&kept);
    try release(f, "pipeline", "pipeline-release.log", 0);
    try apply(f, "pipeline-apply.log");
    try f.expectPath(temp ++ "pipeline" ++ work, .absent);
    try f.verify(&kept, hashes);
    _ = try f.expect(&.{ runner, "--retain-products", "--output-root", try f.path("unmanaged"), "check", "--", "touch", try f.path("should-not-run") }, "unmanaged.log", 2);
    try f.expectPath("unmanaged", .absent);
    try f.expectPath("should-not-run", .absent);
    try c.print("Eleven workspace CLI checks passed.\n", .{});
}

fn exerciseWorkspace(c: *u.Context, args: []const S) !void {
    if (args.len < 3 or args.len > 4) return error.ExpectedCollectorRunnerAndOptionalEvidence;
    const collector = try cwd.realPathFileAlloc(c.io, args[1], c.a);
    const runner = try cwd.realPathFileAlloc(c.io, args[2], c.a);
    const e = if (args.len == 4) args[3] else null;
    if (e) |path| {
        if (!std.fs.path.isAbsolute(path)) return error.ExpectedAbsoluteEvidence;
        try cwd.createDir(c.io, path, .default_dir);
    }
    const root = try c.fmt("{s}/zllvm-workspace-cli-{d}", .{ c.env.get("TMPDIR") orelse "/tmp", std.os.linux.getpid() });
    var f = try Fixture.init(c, root, collector);
    try c.mkdir(try f.path("tools"));
    for ([_]S{ "tools/clean-storage", "tools/produce" }) |name| try f.copySelf(name);
    // A nested owner must never discover the enclosing project's collector.
    try f.env.put("ZLLVM_STORAGE_ROOT", root);
    try lifecycle(&f, runner);
    for (whole.scenarios) |scenario| try whole.exercise(&f, scenario, e);
    try cwd.deleteTree(c.io, root);
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    const name = std.fs.path.basename(args[0]);
    if (std.mem.eql(u8, name, "produce")) return produce(&c);
    if (std.mem.eql(u8, name, "clean-storage")) return hook(&c, args);
    exerciseWorkspace(&c, args) catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
}
