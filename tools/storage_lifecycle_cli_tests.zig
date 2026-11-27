const std = @import("std");
const fixture = @import("storage_cleanup/cli_fixture.zig");
const u = fixture.u;
const Fixture = fixture.Fixture;
const S = fixture.S;
const cwd = std.Io.Dir.cwd();

fn fakeZig(c: *u.Context, args: []const S) !void {
    if (args.len != 4 or !std.mem.eql(u8, args[1], "test") or !std.mem.eql(u8, args[2], "--cache-dir")) return error.BadTestArgs;
    try c.mkdir(try c.join(&.{ args[3], "o" }));
    try c.write(try c.join(&.{ args[3], "o/test" }), "temporary test executable\n");
    try c.print("original completed test diagnostic\n", .{});
    if (c.env.contains("CLEANUP_BREAK_FINISH")) _ = try c.capture(&.{ "chmod", "500", try c.join(&.{ c.root, "local-state/storage-cleanup/jobs" }) });
    std.process.exit(try std.fmt.parseInt(u8, c.env.get("CLEANUP_TEST_EXIT").?, 10));
}
fn run(c: *u.Context, argv: []const S) !void {
    if (argv.len != 3) return error.ExpectedCollectorAndRunner;
    const root = try c.fmt("{s}/zllvm-lifecycle-{d}", .{ c.env.get("TMPDIR") orelse "/tmp", std.os.linux.getpid() });
    var f = try Fixture.init(c, root, try cwd.realPathFileAlloc(c.io, argv[1], c.a));
    const runner = try cwd.realPathFileAlloc(c.io, argv[2], c.a);
    try f.env.put("ZLLVM_STORAGE_ROOT", f.root);
    try f.copySelf("tools/zig");
    try f.copySelf("tools/clean-storage");
    for ([_]S{ "job-0", "job-7", "failed-bookkeeping" }, 0..) |name, i| {
        const dir = try f.fmt("local-state/validations/test/batch/{s}", .{name});
        const cache = try f.fmt("{s}/zig-local-cache", .{dir});
        const code: u8 = if (i == 0) 0 else 7;
        try f.env.put("CLEANUP_TEST_EXIT", try f.fmt("{d}", .{code}));
        if (i == 2) try f.env.put("CLEANUP_BREAK_FINISH", "1");
        const log = try f.fmt("{s}.log", .{name});
        _ = try f.expect(&.{ runner, "--output-root", try f.path(dir), "test", "--", try f.path("tools/zig"), "test", "--cache-dir", try f.path(cache) }, log, code);
        if (i == 2) {
            try f.expectPath(try f.fmt("{s}/o/test", .{cache}), .file);
            try f.logContains(log, "storage completion deferred");
            _ = try f.expect(&.{ "chmod", "700", "local-state/storage-cleanup/jobs" }, "restore.log", 0);
        } else {
            try f.expectPath(cache, .absent);
            try f.expectPath(try f.fmt("{s}/test.json", .{dir}), .file);
            if ((try f.read(try f.fmt("{s}/test.log", .{dir}))).len == 0) return error.EmptyCompletedTestLog;
        }
    }
    const shared = "local-state/validations/test/batch/shared";
    const one = shared ++ "/one.ll";
    const two = shared ++ "/two.ll";
    try f.write(one, "identical immutable IR\n");
    try f.write(two, "identical immutable IR\n");
    const hash = try f.digest(one);
    try f.write("current.sha256", try f.fmt("{s}  {s}\n", .{ hash, one }));
    try f.json("docs/storage_cleanup_policy.json", .{ .schema = 1, .minimum_idle_hours = 0, .current_manifests = .{"current.sha256"} });
    try f.json("inputs.json", .{ .schema = "zllvm-shared-inputs-v1", .inputs = .{.{ .sha256 = hash, .paths = .{ one, two } }} });
    _ = try f.clean(&.{ "share-inputs", "--inputs", "inputs.json" }, "share-review.log", 0);
    if ((try f.metadata(one)).inode == (try f.metadata(two)).inode) return error.DryRunChangedInodes;
    _ = try f.clean(&.{ "share-inputs", "--inputs", "inputs.json", "--apply" }, "share-apply.log", 0);
    const a = try f.metadata(one);
    const b = try f.metadata(two);
    if (a.inode != b.inode or a.mode != 0o444) return error.SharedInputMismatch;
    _ = try f.clean(&.{ "share-inputs", "--inputs", "inputs.json", "--apply" }, "share-repeat.log", 0);
    try f.expectPath("local-state/storage-cleanup/pending.json", .absent);
    try cwd.deleteTree(c.io, root);
    try c.print("Six lifecycle/input CLI checks passed.\n", .{});
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    const name = std.fs.path.basename(args[0]);
    if (std.mem.eql(u8, name, "zig")) return fakeZig(&c, args);
    if (std.mem.eql(u8, name, "clean-storage")) {
        if (args.len != 3 or !std.mem.eql(u8, args[1], "__finish-job")) return error.BadHook;
        _ = try c.capture(&.{ c.env.get("CLEANUP_TEST_BINARY").?, "--minimal", "--apply" });
        std.process.exit(try std.fmt.parseInt(u8, args[2], 10));
    }
    run(&c, args) catch |err| {
        if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
        return err;
    };
}
