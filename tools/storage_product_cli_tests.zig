//! Exercise product review and closed command-cache collection through the real CLI.
const std = @import("std");
const support = @import("storage_cleanup/cli_fixture.zig");
const Fixture = support.Fixture;
const S = support.S;
const u = support.u;
const cwd = std.Io.Dir.cwd();

fn contains(f: Fixture, log: S, needle: S) !void {
    if (std.mem.indexOf(u8, try f.read(log), needle) == null) return f.c.fail("missing {s} in {s}", .{ needle, log });
}

fn reviewed(f: *Fixture) !void {
    const run = "local-state/validations/reviewed/batch/run";
    try f.write(run ++ "/helper", "\x7fELFtemporary reviewed binary\n");
    try f.write(run ++ "/input.ll", "unique input remains\n");
    try f.write("review.md", "Closed generated helper; no continuing consumer identified.\n");
    try f.json("plan.json", .{ .schema = "zllvm-reviewed-products-v1", .reason = "Explicit disposal review", .review = .{ .path = "review.md", .sha256 = try f.digest("review.md") }, .products = .{.{ .path = run ++ "/helper", .sha256 = try f.digest(run ++ "/helper"), .run_root = run, .reason = "Closed generated helper", .consumers_closed = true }} });
    _ = try f.clean(&.{ "retire-reviewed-products", "--policy", "policy.json" }, "invalid.log", null);
    try contains(f.*, "invalid.log", "InvalidReviewedProducts");
    const args = [_]S{ "retire-reviewed-products", "--minimal", "--complete-artifact-aliases", "--policy", "policy.json", "--review", "plan.json" };
    _ = try f.clean(&args, "review.log", 0);
    try f.expectPath(run ++ "/helper", .file);
    const apply = try std.mem.concat(f.c.a, S, &.{ &args, &.{"--apply"} });
    _ = try f.clean(apply, "apply.log", 0);
    try f.expectPath(run ++ "/helper", .absent);
    for ([_]S{ run ++ "/input.ll", "review.md", "plan.json" }) |path| try f.expectPath(path, .file);
    try contains(f.*, "apply.log", "removed: 1;");
    _ = try f.clean(apply, "repeat.log", 0);
    try contains(f.*, "repeat.log", "removed: 0;");
}
fn commandCache(f: *Fixture) !void {
    const run = "local-state/validations/comparison/batch-01/run";
    const cache = run ++ "/Debug/reference-cache";
    try f.write(run ++ "/report.json", "{\"status\":\"passed\"}\n");
    try f.write(cache ++ "/object", "generated object bytes\n");
    try f.write(run ++ "/compile.stdout", "");
    try f.write(run ++ "/compile.stderr", "expected diagnostic\n");
    try f.json(run ++ "/commands.json", .{.{ .argv = .{ "zig", "build-obj", "--cache-dir", try f.path(cache) }, .outcome = "completed", .returncode = 1, .actual_returncode = 1, .stdout = try f.path(run ++ "/compile.stdout"), .stderr = try f.path(run ++ "/compile.stderr") }});
    try f.write("reports.txt", run ++ "/report.json\n");
    const base = [_]S{ "prepare-command-caches", "--policy", "policy.json" };
    const reports = [_]S{ "--reports", "reports.txt" };
    const reason = [_]S{ "--reason", "Closed comparison" };
    for ([_]S{ "missing-reports", "missing-reason", "apply" }, 0..) |name, i| {
        const argv = try std.mem.concat(f.c.a, S, &.{ &base, if (i != 0) &reports else &.{}, if (i != 1) &reason else &.{}, if (i == 2) &.{"--apply"} else &.{} });
        const log = try f.fmt("{s}.log", .{name});
        _ = try f.clean(argv, log, null);
        try contains(f.*, log, if (i == 2) "PreparationIsReadOnly" else "InvalidReleaseArguments");
    }
    const isolated = try f.path("isolated-owner");
    try f.c.mkdir(isolated);
    try f.env.put("ZLLVM_PROJECT_ROOT", isolated);
    _ = try f.clean(&.{ "--minimal", "--apply", "--policy", "policy.json" }, "wrong-root.log", null);
    try contains(f.*, "wrong-root.log", "ExplicitStorageRootMismatch");
    try f.env.put("ZLLVM_PROJECT_ROOT", f.root);
    try f.expectPath("local-state/retirements", .absent);
    try f.expectPath(cache ++ "/object", .file);
    const out = try f.clean(try std.mem.concat(f.c.a, S, &.{ &base, &reports, &reason }), "prepare.log", 0);
    const lines = u.trim(out.stdout);
    const pos = std.mem.lastIndexOfScalar(u8, lines, '\n');
    const review = lines[if (pos) |p| p + 1 else 0..];
    try f.expectPath(cache ++ "/object", .file);
    _ = try f.clean(&.{ "--minimal", "--apply", "--policy", "policy.json", "--requests", try f.fmt("{s}/requests.json", .{std.fs.path.dirname(review).?}) }, "apply.log", 0);
    try f.expectPath(cache, .absent);
    for ([_]S{ run ++ "/report.json", run ++ "/commands.json", run ++ "/compile.stdout", run ++ "/compile.stderr" }) |path| try f.expectPath(path, .file);
    try contains(f.*, "apply.log", "removed: 1;");
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const argv = try init.minimal.args.toSlice(c.a);
    if (argv.len == 2 and std.mem.eql(u8, argv[1], "--exit-seven")) std.process.exit(7);
    if (argv.len != 3) return error.ExpectedSuiteAndCollector;
    if (std.mem.eql(u8, argv[1], "--test-maintenance-lock")) {
        const lock = try cwd.openFile(c.io, argv[2], .{});
        defer lock.close(c.io);
        std.process.exit(if (try lock.tryLock(c.io, .exclusive)) 91 else 7);
    }
    const suite = std.meta.stringToEnum(enum { reviewed, command_cache, generated, collection }, argv[1]) orelse return error.InvalidSuite;
    const root = try c.fmt("{s}/zllvm-{s}-{d}", .{ c.env.get("TMPDIR") orelse "/tmp", argv[1], std.os.linux.getpid() });
    var f = try Fixture.init(&c, root, try cwd.realPathFileAlloc(c.io, argv[2], c.a));
    try f.write("policy.json", "{\"schema\":1,\"current_manifests\":[]}\n");
    const result = switch (suite) {
        .reviewed => reviewed(&f),
        .command_cache => commandCache(&f),
        .generated => @import("storage_cleanup/generated_product_cli.zig").run(&f),
        .collection => @import("storage_cleanup/collection_cli.zig").run(&f, try c.join(&.{"tools/clean-storage"})),
    };
    result catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
    try cwd.deleteTree(c.io, root);
    try c.print("{s} CLI checks passed.\n", .{argv[1]});
}
