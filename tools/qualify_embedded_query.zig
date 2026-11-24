//! Compare the embedded policy boundary with the independent jqz executable.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const engine = @import("validation/embedded_query.zig");
const progress = @import("poll_validation_progress.zig");
const u = rec.u;
const j = u.json;

fn compare(r: *rec.Records, tmp: []const u8, name: []const u8, source: []const u8, bytes: []const u8, predicate: bool, expected: u8) !void {
    const c = r.c;
    const input = try c.fmt("{s}/{s}.jsonl", .{ tmp, name });
    const rule = try c.fmt("{s}/{s}.jqz", .{ r.work, name });
    try c.write(input, bytes);
    try c.write(rule, source);
    const stem = try c.join(&.{ r.work, name });
    const oracle = try r.runner.run(&.{ "jqz", if (predicate) "-e" else "--ndjson", "-f", rule, input }, stem, &c.env, .{});
    if (!oracle.completed or oracle.code != expected) return c.fail("CLI {s}, expected {d}, actual {d}", .{ name, expected, oracle.code });
    if (engine.run(r, rule, source, &.{}, .{ .bytes = bytes, .filename = input, .ndjson = !predicate }, predicate)) |_| {
        if (expected != 0) return error.UnexpectedSuccess;
    } else |err| if (expected == 0 or err != error.ValidationFailed) return err;
    const native = try c.fmt("{s}/query-{d}", .{ r.work, r.sequence });
    const record = try c.load(try c.fmt("{s}.json", .{native}));
    if (try j.integer(try j.field(record, "status")) != expected) return error.StatusMismatch;
    for ([_][]const u8{ "stdout", "stderr" }) |suffix| {
        // Structured assertions and all ordinary outputs have a byte-exact oracle.
        if (expected == 2 and std.mem.eql(u8, suffix, "stderr")) continue;
        const want = try c.read(try c.fmt("{s}.{s}", .{ stem, suffix }));
        const got = try c.read(try c.fmt("{s}.{s}", .{ native, suffix }));
        if (!std.mem.eql(u8, want, got)) return c.fail("{s} differs for {s}", .{ suffix, name });
    }
}

fn atomicCursor(r: *rec.Records, tmp: []const u8) !void {
    const c = r.c;
    const state = try c.join(&.{ tmp, "atomic-cursor" });
    try c.mkdir(state);
    const stream = try c.join(&.{ tmp, "atomic.jsonl" });
    const rule = try c.join(&.{ r.work, "atomic.jqz" });
    try c.write(rule, "where(assert(.ok,{reason:\"bad_row\"})) | {key:.id,occurrence:1,record:.}");
    const first = "{\"ok\":true,\"id\":\"first\"}\n";
    try c.write(stream, first);
    _ = try progress.poll(r, stream, rule, state, progress.chunk_bytes);
    const path = try c.join(&.{ state, "progress.json" });
    const before = try c.read(path);
    const file = try std.Io.Dir.cwd().openFile(c.io, stream, .{ .mode = .read_write });
    defer file.close(c.io);
    try file.writePositionalAll(c.io, "{\"ok\":true,\"id\":\"second\"}\n{\"ok\":false}\n", first.len);
    if (progress.poll(r, stream, rule, state, progress.chunk_bytes)) |_| return error.PartialBatchAccepted else |err| if (err != error.ValidationFailed) return err;
    if (!std.mem.eql(u8, before, try c.read(path))) return error.CursorMoved;
}

fn oversizedCursor(r: *rec.Records, tmp: []const u8, oversized: []const u8) !void {
    const c = r.c;
    const state = try c.join(&.{ tmp, "long-cursor" });
    try c.mkdir(state);
    const path = try c.join(&.{ state, "progress.json" });
    const stream = try c.join(&.{ tmp, "long.jsonl" });
    const rule = try c.join(&.{ r.work, "long-cursor.jqz" });
    try c.write(rule, "where(false)");
    try c.write(stream, oversized);
    // Keep the exact allowed partial length. One extra byte fails with or
    // without the terminating newline, leaving this cursor intact.
    _ = try progress.poll(r, stream, rule, state, engine.line_limit);
    const saved = try c.read(path);
    if (progress.poll(r, stream, rule, state, 1)) |_| return error.LongTailAccepted else |err| if (err != error.ProgressLineTooLong) return err;
    if (!std.mem.eql(u8, saved, try c.read(path))) return error.CursorMoved;
    if (progress.poll(r, stream, rule, state, 2)) |_| return error.LongLineAccepted else |err| if (err != error.ValidationFailed) return err;
    if (!std.mem.eql(u8, saved, try c.read(path))) return error.CursorMoved;
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, tmp, try c.join(&.{ out, "parity" }));
    const line = try c.a.alloc(u8, engine.line_limit + 2);
    @memset(line, ' ');
    line[0] = '1';
    line[engine.line_limit] = '\n';
    try compare(&r, tmp, "exact-line", ".", line[0 .. engine.line_limit + 1], false, 0);
    line[engine.line_limit] = ' ';
    line[engine.line_limit + 1] = '\n';
    try compare(&r, tmp, "long-line", ".", line, false, 2);
    try compare(&r, tmp, "short-circuit", "take(1)", try std.mem.concat(c.a, u8, &.{ "17\n", line, "broken\n" }), false, 0);
    try compare(&r, tmp, "filename", "input_filename()", " \r\n\t\n{}\r\n{}\n", false, 0);
    try compare(&r, tmp, "zero-output", "where(false)", "{}\n", false, 0);
    try compare(&r, tmp, "no-predicate", "where(false)", "{}", true, 4);
    try compare(&r, tmp, "false-predicate", "false", "{}", true, 1);
    try compare(&r, tmp, "later-assertion", "where(assert(.ok,{reason:\"denied\"}))", "{\"ok\":true}\n{\"ok\":false}\n", false, 1);
    try compare(&r, tmp, "malformed", ".", "{oops}\n", false, 2);
    try atomicCursor(&r, tmp);
    try oversizedCursor(&r, tmp, line);
    try c.write(try c.join(&.{ out, "parity.txt" }), "Nine native/CLI dispositions agreed, including outputs and structured assertion. An assertion after an earlier matching row preserved the complete prior cursor.\n");
}
