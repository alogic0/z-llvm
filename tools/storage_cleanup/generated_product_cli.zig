const std = @import("std");
const s = @import("cli_fixture.zig");
const S = s.S;
const F = s.Fixture;
const cwd = std.Io.Dir.cwd();
const prefix = "local-state/validations/test/batch/";
const names = [_]S{ "first", "second", "third" };

fn requests(f: *F, action: S, option: S, file: S, reason: S, label: S) !S {
    const r = try f.clean(&.{ action, option, file, "--reason", reason }, try f.fmt("{s}-prepare.log", .{label}), 0);
    var lines = std.mem.tokenizeScalar(u8, r.stdout, '\n');
    var last: S = "";
    while (lines.next()) |l| last = l;
    if (!std.mem.endsWith(u8, last, "/generated-review.json")) return error.MissingGeneratedReview;
    return f.fmt("{s}/requests.json", .{std.fs.path.dirname(last).?});
}
fn apply(f: *F, request: S, extra: []const S, log: S) !void {
    _ = try f.clean(try std.mem.concat(f.c.a, S, &.{ &.{ "--apply", "--requests", request }, extra }), log, 0);
}
fn checkRemoved(f: *F, log: S, count: S) !void {
    const report = (try f.receipt(log)) orelse return error.MissingCollectionReceipt;
    try f.query(report, &.{ "--argjson", "n", count }, ".removed==$n");
}

pub fn run(f: *F) !void {
    const c = f.c;
    for ([_]bool{ false, true }) |aliases| {
        const run_dir = if (aliases) prefix ++ "integrated-aliases" else prefix ++ "integrated-generated";
        const group = if (aliases) names[0..] else names[0..2];
        var paths: std.ArrayList(S) = .empty;
        for (group, 0..) |name, i| {
            const dir = try f.fmt("{s}/{s}", .{ run_dir, name });
            const path = try f.fmt("{s}/capture-zllvm", .{dir});
            try c.mkdir(try f.path(dir));
            if (aliases and i != 0) {
                try cwd.hardLink(try f.path(paths.items[0]), cwd, try f.path(path), c.io, .{});
            } else try f.write(path, if (aliases) "\x7fELFshared temporary validation runner\n" else "\x7fELFtemporary copied validation runner\n");
            if (!aliases) try f.write(try f.fmt("{s}/input.ll", .{dir}), "original input remains\n");
            try f.write(try f.fmt("{s}/commands.json", .{dir}), "[]\n");
            try f.json(try f.fmt("{s}/report.json", .{dir}), .{ .schema = "real-program-v1", .status = "passed", .tool_provenance = .{ .binary_sha256 = try f.digest(path) }, .rows = .{.{ .mode = "ReleaseFast", .status = "matched" }} });
            try paths.append(c.a, path);
        }
        const list = if (aliases) "aliases.txt" else "paths.txt";
        try f.write(list, try f.fmt("{s}\n", .{try std.mem.join(c.a, "\n", paths.items)}));
        const flag = [_]S{"--complete-capture-aliases"};
        if (aliases) {
            try f.write("incomplete.txt", try f.fmt("{s}\n{s}\n", .{ paths.items[0], paths.items[1] }));
            const incomplete = try requests(f, "prepare-generated", "--paths", "incomplete.txt", "Incomplete alias fixture", "incomplete");
            try apply(f, incomplete, &flag, "incomplete.log");
            for (paths.items) |path| try f.expectPath(path, .file);
        }
        const request = try requests(f, "prepare-generated", "--paths", list, "Completed fixture outputs", if (aliases) "aliases" else "generated");
        if (!aliases) {
            const reports = try f.expect(&.{ f.env.get("ZIGREP") orelse "zigrep", "--no-config", "--files", "--hidden", "--no-ignore", "local-state/retirements", "-g", "generated-review.json" }, "find-review.log", 0);
            var list_it = std.mem.tokenizeScalar(u8, reports.stdout, '\n');
            const review = list_it.next() orelse return error.MissingGeneratedReview;
            if (list_it.next() != null) return error.ExtraGeneratedReview;
            try f.query(review, &.{}, ".prepared==2 and length(.rejected)==0");
        } else {
            try f.write("current.sha256", try f.fmt("{s}  {s}\n", .{ try f.digest(paths.items[2]), paths.items[2] }));
            try f.json("docs/storage_cleanup_policy.json", .{ .schema = 1, .minimum_idle_hours = 0, .current_manifests = .{"current.sha256"} });
            try apply(f, request, &flag, "alias-held.log");
            for (paths.items) |path| try f.expectPath(path, .file);
            try f.write("docs/storage_cleanup_policy.json", "{\"schema\":1,\"minimum_idle_hours\":0}\n");
        }
        const metadata = try f.metadata(paths.items[0]);
        try apply(f, request, if (aliases) &flag else &.{}, "generated-apply.log");
        for (paths.items) |path| try f.expectPath(path, .absent);
        if (aliases) {
            try f.query((try f.receipt("generated-apply.log")).?, &.{ "--argjson", "bytes", try f.fmt("{d}", .{metadata.allocated_bytes}) }, ".removed==3 and .reclaimed_allocated_file_bytes==$bytes");
        } else {
            try checkRemoved(f, "generated-apply.log", "2");
            for (group) |name| for ([_]S{ "input.ll", "report.json", "commands.json" }) |kept| try f.expectPath(try f.fmt("{s}/{s}/{s}", .{ run_dir, name, kept }), .file);
            try f.expectPath("local-state/storage-cleanup/pending.json", .absent);
            try apply(f, request, &.{}, "repeat.log");
            try checkRemoved(f, "repeat.log", "0");
        }
    }

    const run_dir = prefix ++ "completed-products";
    var reports: std.ArrayList(S) = .empty;
    for (names[0..2], 0..) |name, i| {
        const dir = try f.fmt("{s}/{s}", .{ run_dir, name });
        const input = try f.fmt("{s}/input.ll", .{dir});
        try f.write(input, "retained test input\n");
        const local = try f.fmt("{s}/local", .{dir});
        if (i == 0) try f.write(local, "\x7fELFshared completed test executable\n") else try cwd.hardLink(try f.path(run_dir ++ "/first/local"), cwd, try f.path(local), c.io, .{});
        const out = try f.fmt("{s}/compile.stdout", .{dir});
        const err = try f.fmt("{s}/compile.stderr", .{dir});
        try f.write(err, "retained compiler diagnostic\n");
        try f.write(out, "");
        const report = try f.fmt("{s}/report.json", .{dir});
        try f.json(report, .{ .schema = "input-program-v1", .status = "passed" });
        try f.json(try f.fmt("{s}/commands.json", .{dir}), .{.{ .argv = .{ "cc", try f.path(input), "-o", try f.path(local) }, .outcome = "completed", .actual_returncode = 0, .returncode = 0, .stdout = try f.path(out), .stderr = try f.path(err) }});
        try reports.append(c.a, report);
    }
    try f.write("reports.txt", try f.fmt("{s}\n", .{try std.mem.join(c.a, "\n", reports.items)}));
    const products = try requests(f, "prepare-outputs", "--reports", "reports.txt", "Completed test products", "products");
    try apply(f, products, &.{}, "products-single.log");
    try f.expectPath(run_dir ++ "/first/local", .file);
    try apply(f, products, &.{"--complete-artifact-aliases"}, "products-apply.log");
    for (names[0..2]) |name| {
        try f.expectPath(try f.fmt("{s}/{s}/local", .{ run_dir, name }), .absent);
        for ([_]S{ "input.ll", "report.json", "commands.json", "compile.stderr" }) |kept| try f.expectPath(try f.fmt("{s}/{s}/{s}", .{ run_dir, name, kept }), .file);
    }
    try apply(f, products, &.{"--complete-artifact-aliases"}, "products-repeat.log");
    try checkRemoved(f, "products-repeat.log", "0");
}
