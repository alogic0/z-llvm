//! Focused integration controls: REAL_TRACE ORDERED_REFERENCE PARENT_REPORT READBACK
const std = @import("std");
const rec = @import("validation/future_records.zig");
const watch = @import("poll_validation_progress.zig");
const returns = @import("validation/select_retry_returns.zig");
const u = rec.u;
const j = u.json;

fn ownerControl(r: *rec.Records, rule: []const u8, label: []const u8, source: u.Value, owner: u.Value, expected: i64) !void {
    var row = try u.toValue(r.c.a, source);
    try u.put(r.c.a, &row, "function", owner);
    const path = try r.c.fmt("{s}/{s}.json", .{ r.work, label });
    try r.c.write(path, try r.c.fmt("{s}\n", .{try r.encode(row)}));
    const log = try r.c.fmt("{s}/{s}", .{ r.work, label });
    const result = try r.runner.run(&.{ "jqz", "--ndjson", "-f", rule, path }, log, &r.c.env, .{});
    if (!result.completed or result.code != expected) return error.WrongOwnerDisposition;
    const output = try r.c.read(try r.c.fmt("{s}.stdout", .{log}));
    if (expected == 0) {
        const accepted = try j.field((try j.parse(r.c.a, output)).value, "record");
        for ([_][]const u8{ "event", "sequence", "details" }) |key| {
            if (!j.eql(try j.field(accepted, key), try j.field(source, key))) return error.WrongCheckpoint;
        }
    } else {
        const diagnostic = (try j.parse(r.c.a, try r.c.read(try r.c.fmt("{s}.stderr", .{log})))).value;
        if (output.len != 0 or !j.is(try j.field(diagnostic, "kind"), "assertion_failed")) return error.WrongRejection;
    }
}

fn refusalControl(r: *rec.Records, rule: []const u8, tmp: []const u8, specific: bool) !void {
    const c = r.c;
    const label = if (specific) "specific-then-cfg" else "cfg-only";
    const state_dir = try c.join(&.{ r.work, label });
    try c.mkdir(state_dir);
    var queries = try rec.Records.init(c, r.project, try c.join(&.{ state_dir, "queries" }));
    const stream = try c.fmt("{s}/{s}.ndjson", .{ tmp, label });
    const rows = [_]struct { name: []const u8, detail: []const u8 }{
        .{ .name = "iteration", .detail = "{\"iteration\":1}" },
        .{ .name = "legalizer_end", .detail = "{\"stage\":\"rewrite\",\"outcome\":\"rewritten\"}" },
        .{ .name = "retry_begin", .detail = "{\"stage\":\"rewrite\",\"iteration\":1}" },
        .{ .name = "retry_point", .detail = "{\"name\":\"instruction_refusal\",\"observation\":{\"tag\":\"specific\",\"detail\":\"call\"}}" },
        .{ .name = "retry_point", .detail = "{\"name\":\"cfg_refusal\",\"observation\":{\"tag\":\"cfg\",\"detail\":\"unsupported\"}}" },
        .{ .name = "retry_end", .detail = "{\"outcome\":\"refused\",\"elapsed_ns\":9,\"error_name\":null}" },
    };
    var buffer: std.Io.Writer.Allocating = .init(c.a);
    for (rows, 0..) |item, index| {
        if (index == 3 and !specific) continue;
        try buffer.writer.print("{{\"schema\":\"compilation-events-v1\",\"function\":\"codegen.aarch64.Select.body\",\"event\":\"{s}\",\"sequence\":{d},\"details\":{s}}}\n", .{ item.name, index, item.detail });
    }
    const bytes = buffer.written();
    // A poll sees part of the final return. No return is visible until its newline.
    try c.write(stream, bytes[0 .. bytes.len - 2]);
    const partial = try watch.poll(&queries, stream, rule, state_dir, watch.chunk_bytes);
    if ((try returns.summarize(c.a, partial)).attempts.len != 0) return error.PrematureReturn;
    const file = try std.Io.Dir.cwd().openFile(c.io, stream, .{ .mode = .read_write });
    defer file.close(c.io);
    try file.writePositionalAll(c.io, bytes[bytes.len - 2 ..], bytes.len - 2);
    const final = try watch.poll(&queries, stream, rule, state_dir, watch.chunk_bytes);
    const actual = try returns.summarize(c.a, final);
    const expected = (try j.parse(c.a, if (specific) rows[3].detail else rows[4].detail)).value;
    if (actual.attempts.len != 1 or actual.total_elapsed_ns != 9 or !j.eql(actual.attempts[0].refusal, try j.field(expected, "observation"))) return error.WrongRefusal;
    if (!j.eql(final, try watch.poll(&queries, stream, rule, state_dir, watch.chunk_bytes))) return error.ChangedOnReentry;
    try c.writeJson(try c.join(&.{ state_dir, "returns.json" }), actual);
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 5) return error.ExpectedTraceOrderedReferenceReportReadback;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, c.env.get("ZLLVM_STORAGE_ROOT") orelse c.root, try c.join(&.{ out, "controls" }));
    const rule = try r.rule("future_validation/select-retry-events.jqz");
    const rows = (try j.parse(c.a, try r.query(&.{ "jqz", "--ndjson", "-se", "filter(.,.sequence==128 or .event==\"profile_end\")", args[1] }))).value;
    const source = try j.array(rows);
    if (source.len != 2 or !j.is(try j.field(source[0], "event"), "retry_end") or !j.is(try j.field(source[1], "event"), "profile_end")) return error.WrongReferenceTrace;
    const target = u.s("codegen.aarch64.Select.body");
    try ownerControl(&r, rule, "target-return", source[0], target, 0);
    try ownerControl(&r, rule, "null-return", source[0], .null, 1);
    try ownerControl(&r, rule, "foreign-return", source[0], u.s("other.function"), 1);
    try ownerControl(&r, rule, "global-end", source[1], .null, 0);
    try ownerControl(&r, rule, "target-owned-global-end", source[1], target, 1);
    try refusalControl(&r, rule, tmp, false);
    try refusalControl(&r, rule, tmp, true);
    _ = try r.query(&.{ "jqz", "-e", "--slurpfile", "ordered", args[2], "--slurpfile", "report", args[3], "-f", try r.rule("future_validation/check-select-retry-readback.jqz"), args[4] });
    try c.write(try c.join(&.{ out, "qualification.txt" }), "Real eight-return oracle and ordinary aggregate matched. Target return and global end passed, null and foreign returns and target-owned global end failed. CFG-only and specific-then-CFG each recovered one correct return after partial-line resume and unchanged reentry.\n");
}
