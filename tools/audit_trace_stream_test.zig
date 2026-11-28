//! Exercise the supplied trace auditor against byte-exact streams and filesystem refusals.
const std = @import("std");
const u = @import("validation/common.zig");
const audit = @import("vendor/file_audit/src/root.zig").metadata;
const S = []const u8;

fn firstRecord(comptime event: S) S {
    return "{\"schema\":\"compilation-events-v1\",\"sequence\":0,\"elapsed_ns\":0,\"event\":\"" ++ event ++ "\",\"function\":null,\"phase\":\"other\",\"details\":{}}\n";
}
const begin = firstRecord("profile_begin");
const end =
    \\{"schema":"compilation-events-v1","sequence":1,"elapsed_ns":1,"event":"profile_end","function":null,"phase":"other","details":{"succeeded":true,"counters":{"selected_functions":0,"failed_functions":0}}}
    \\
;
const failed = begin ++
    \\{"schema":"compilation-events-v1","sequence":1,"elapsed_ns":1,"event":"function_begin","function":"broken","phase":"other","details":{}}
    \\{"schema":"compilation-events-v1","sequence":2,"elapsed_ns":2,"event":"function_end","function":"broken","phase":"other","details":{"name":"broken","counters":{"selected_functions":0,"failed_functions":1}}}
    \\{"schema":"compilation-events-v1","sequence":3,"elapsed_ns":3,"event":"profile_end","function":null,"phase":"other","details":{"succeeded":false,"counters":{"selected_functions":0,"failed_functions":1}}}
    \\
;
const Case = struct { name: S, bytes: S, predicate: S };
const cases = [_]Case{
    .{ .name = "complete", .bytes = begin ++ end, .predicate = ".status == \"verified_stream\" and .whole_stream_semantically_valid and .complete and .succeeded and .records == 2" },
    .{ .name = "failed", .bytes = failed, .predicate = ".status == \"verified_stream\" and .whole_stream_semantically_valid and .complete and .succeeded == false and .records == 4 and .failed == 1 and .failed_functions[0].name == \"broken\"" },
    .{ .name = "incomplete", .bytes = begin, .predicate = ".status == \"incomplete_stream\" and .prefix_semantically_valid and .complete == false and .error_record.code == \"MissingProfileEnd\" and .records == 1" },
    .{ .name = "unterminated", .bytes = begin ++ "{", .predicate = ".status == \"invalid_stream\" and .newline_complete == false and .error_record.code == \"UnterminatedRecord\" and .records == 1" },
    .{ .name = "corrupt", .bytes = firstRecord("unknown_event") ++ end, .predicate = ".status == \"invalid_stream\" and .error_record.code == \"UnsupportedEventKind\" and .records == 2" },
    .{ .name = "after-end", .bytes = begin ++ end ++ begin, .predicate = ".status == \"invalid_stream\" and .error_record.code == \"EventAfterProfileEnd\" and .records == 3" },
};

fn run(c: *u.Context, argv: []const S, stdout: u.process.Stream, stderr: u.process.Stream) !u8 {
    var child = try u.process.Child.spawn(c.gpa, c.io, .{
        .argv = argv,
        .environ_map = &c.env,
        .search_path = true,
        .stdout = stdout,
        .stderr = stderr,
        .cancellation = u.cancellation(),
    });
    defer child.deinit();
    const term = try child.waitUntil(.{ .nanoseconds = std.math.maxInt(i96) }, u.cancellation());
    if (term != .exited) {
        std.debug.print("{s}: {f}\n", .{ argv[0], term });
        return error.ChildDidNotExitNormally;
    }
    return term.exited;
}

fn refuse(c: *u.Context, dir: std.Io.Dir, name: S, argv: []const S, expected_error: S) !void {
    const out = try dir.createFile(c.io, try c.fmt("{s}.stdout", .{name}), .{ .exclusive = true });
    defer out.close(c.io);
    const err_name = try c.fmt("{s}.stderr", .{name});
    const err = try dir.createFile(c.io, err_name, .{ .exclusive = true });
    defer err.close(c.io);
    const code = try run(c, argv, .{ .file = out }, .{ .file = err });
    const stderr = try dir.readFileAlloc(c.io, err_name, c.a, .limited(1024 * 1024));
    if (code == 0 or std.mem.indexOf(u8, stderr, expected_error) == null) {
        std.debug.print("{s}: expected {s}, got exit {d}\n{s}", .{ name, expected_error, code, stderr });
        return error.ExpectedAuditorRefusal;
    }
}

fn nonempty(value: ?S) ?S {
    const s = value orelse return null;
    return if (s.len > 0) s else null;
}

pub fn main(init: std.process.Init) !u8 {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len < 2 or args[1].len == 0) return error.ExpectedAuditorExecutable;
    const auditor = args[1];
    const temp = nonempty(c.env.get("ZLLVM_TEMP_ROOT")) orelse return error.ManagedTemporaryRootRequired;
    const jqz = nonempty(c.env.get("JQZ")) orelse "/home/oleg/bin/jqz";
    try c.mkdir(temp);
    const root = try std.Io.Dir.cwd().realPathFileAlloc(c.io, temp, c.a);
    var parent = try audit.openRoot(c.io, root);
    defer parent.close(c.io);
    parent.createDir(c.io, "trace-fixtures", .fromMode(0o700)) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
    var dir = try parent.openDir(c.io, "trace-fixtures", .{ .follow_symlinks = false });
    defer dir.close(c.io);
    const path = try c.join(&.{ root, "trace-fixtures" });
    u.installSignals();
    for (cases) |case| {
        const name = try c.fmt("{s}.jsonl", .{case.name});
        const input = try c.join(&.{ path, name });
        const output = try c.fmt("{s}/{s}.json", .{ path, case.name });
        const file = try dir.createFile(c.io, name, .{ .exclusive = true });
        {
            defer file.close(c.io);
            try file.writeStreamingAll(c.io, case.bytes);
        }
        const hash = try audit.hashFile(c.gpa, c.io, dir, name, try audit.child(c.gpa, dir, name));
        const audited = try run(&c, &.{ auditor, "--input", input, "--output", output }, .inherit, .inherit);
        if (audited != 0) return audited;
        const check = try c.fmt("assert(.sha256 == $sha and .logical_bytes_read == $bytes and .whole_stream_read and .stream_metadata_unchanged and .retirement_ready == false and ({s}),{{file:input_filename(),expected_sha256:$sha,expected_bytes:$bytes,observed:.}})", .{case.predicate});
        const checked = try run(&c, &.{ jqz, "-e", "--arg", "sha", &std.fmt.bytesToHex(hash, .lower), "--argjson", "bytes", try c.fmt("{d}", .{case.bytes.len}), check, output }, .ignore, .inherit);
        if (checked != 0) return checked;
    }

    const complete = try c.join(&.{ path, "complete.json" });
    const symlink_output = try c.join(&.{ path, "symlink.json" });
    {
        try dir.symLink(c.io, "complete.jsonl", "symlink.jsonl", .{});
        errdefer dir.deleteFile(c.io, "symlink.jsonl") catch |err| std.debug.print("symlink fixture cleanup failed: {s}\n", .{@errorName(err)});
        try refuse(&c, dir, "symlink", &.{ auditor, "--input", try c.join(&.{ path, "symlink.jsonl" }), "--output", symlink_output }, "NotRegularFile");
        if (audit.child(c.gpa, dir, "symlink.json")) |_| return error.UnexpectedSymlinkOutput else |err| if (err != error.FileNotFound) return err;
        try dir.deleteFile(c.io, "symlink.jsonl");
    }
    const original = try c.read(complete);
    try refuse(&c, dir, "overwrite", &.{ auditor, "--input", try c.join(&.{ path, "failed.jsonl" }), "--output", complete }, "OutputAlreadyExists");
    if (!std.mem.eql(u8, original, try c.read(complete))) return error.ExistingOutputChanged;
    try c.print("Passed: complete success/failure, incomplete, unterminated, corrupt, after-end, symlink refusal and output overwrite refusal.\n", .{});
    return 0;
}
