const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const j = u.json;
const watch = @import("poll_validation_progress.zig");
fn run(r: *rec.Records, stream: []const u8, policy: []const u8, storage: []const u8, limit: usize) !u.Value {
    return watch.poll(r, stream, policy, storage, limit);
}

fn savedRetryRows(r: *rec.Records, stream: []const u8) !u.Value {
    var rows = u.object(r.c.a);
    for ([_][]const u8{ "first-attempt", "seventh-attempt" }, [_][]const u8{ "127", "1709" }) |key, sequence| {
        const bytes = try r.query(&.{
            "jqz",                                                                                                                                   "--ndjson", "-se", "--argjson", "sequence", sequence,
            "filter(., .event==\"retry_end\" and .sequence==$sequence) | where(assert(length(.)==1,{sequence:$sequence,matches:length(.)})) | .[0]", stream,
        });
        try u.put(r.c.a, &rows, key, (try j.parse(r.c.a, bytes)).value);
    }
    return rows;
}

fn deliveredApplicationRows(r: *rec.Records, batch: []const u8) !u.Value {
    const keys = [_][]const u8{ "app-reachability", "app-object-bytes", "app-hour", "app-three-hours" };
    const elapsed_ns = [_]i64{ 132016849628, 14350411216682, 3612361325294, 10812060470910 };
    var rows = u.object(r.c.a);
    for (keys, elapsed_ns) |key, expected_ns| {
        const dir = try r.c.fmt("{s}/developer-zig-phase-breakdown-01/handoff/notifications/{s}/01a1f063-a071-7603-b797-a927dcf66233", .{ batch, key });
        if ((try r.marker(try r.c.fmt("{s}/accepted.txt", .{dir}))).len == 0) return error.MissingCheckpointAcceptance;
        const payload = try r.read(try r.c.fmt("{s}/payload.txt", .{dir}));
        const prefix = "The first matching checkpoint was ";
        const begin = (std.mem.indexOf(u8, payload, prefix) orelse return error.MissingDeliveredRow) + prefix.len;
        const end = std.mem.indexOfPos(u8, payload, begin, ". This is the ordinary Zig application emission") orelse return error.MissingDeliveredRow;
        const row = (try j.parse(r.c.a, payload[begin..end])).value;
        if (try j.integer(try j.field(row, "elapsed_ns")) != expected_ns) return error.DifferentDeliveredCheckpoint;
        try u.put(r.c.a, &rows, key, row);
    }
    return rows;
}

fn checkSavedRows(expected: u.Value, observed: u.Value) !void {
    if (!j.eql(expected, observed)) return error.WrongSavedCheckpoints;
}

fn checkRuleReplacement(c: *u.Context, out: []const u8, tmp: []const u8) !void {
    const root = try c.join(&.{ out, "rule-replacement" });
    const old_cursor = try c.join(&.{ root, "captured" });
    const new_cursor = try c.join(&.{ root, "replacement" });
    try c.mkdir(old_cursor);
    try c.mkdir(new_cursor);
    var r = try rec.Records.init(c, tmp, try c.join(&.{ root, "queries" }));
    const stream = try r.path("replace-stream.jsonl");
    const policy = try r.path("replace-rule.jqz");
    const first = "{key:\"original\",occurrence:1,record:.}\n";
    const second = "{key:\"replacement\",occurrence:1,record:.}\n";
    const row = "{\"sequence\":10}\n";
    try c.write(stream, row);
    try c.write(policy, first);
    const captured = try rec.readAbsolute(c, policy);
    try u.files.writeAtomic(c.io, .{ .path = policy, .replace = true }, &.{second});
    const old = try watch.pollCaptured(&r, stream, captured, old_cursor, watch.chunk_bytes);
    const alerts = try j.field(old, "notifications");
    if (alerts.object.count() != 1 or !alerts.object.contains("original") or
        try j.integer(try j.field(old, "offset")) != row.len or
        !j.is(try j.field(try j.field(old, "source"), "policy_sha256"), try u.digestBytes(c.a, first))) return error.WrongCapturedRule;
    const evaluation = try c.load(try c.join(&.{ r.work, "query-1.json" }));
    const actual_rule = try j.str(evaluation, "snapshot");
    if (!j.is(try j.field(evaluation, "policy_sha256"), try u.digestBytes(c.a, first)) or try j.integer(try j.field(evaluation, "status")) != 0) return error.LiveRuleExecuted;
    if (std.mem.eql(u8, actual_rule, policy) or !std.mem.eql(u8, try rec.readAbsolute(c, actual_rule), first)) return error.LiveRuleExecuted;

    const state = try c.join(&.{ old_cursor, "progress.json" });
    const before = try rec.readAbsolute(c, state);
    if (watch.poll(&r, stream, policy, old_cursor, watch.chunk_bytes)) |_| return error.RuleRotationAccepted else |err| if (err != error.DifferentProgressSource) return err;
    if (!std.mem.eql(u8, before, try rec.readAbsolute(c, state))) return error.CursorChangedOnRejection;
    const next = try watch.poll(&r, stream, policy, new_cursor, watch.chunk_bytes);
    const next_alerts = try j.field(next, "notifications");
    if (next_alerts.object.count() != 1 or !next_alerts.object.contains("replacement") or
        !j.is(try j.field(try j.field(next, "source"), "policy_sha256"), try u.digestBytes(c.a, second))) return error.ReplacementRuleMissed;
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 3) return error.ExpectedProjectAndSavedBatch;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, args[1], try c.join(&.{ tmp, "queries" }));
    const retry = try r.rule("future_validation/retry-checkpoints.jqz");
    const application = try r.rule("future_validation/application-checkpoints.jqz");
    for ([_][]const u8{ "select-body-attempts-01/pair-01-traced/profile.events.jsonl", "developer-zig-phase-breakdown-01/full-zig-01/children/application-emit.progress.jsonl" }, [_][]const u8{ retry, application }, [_][]const u8{ "select", "application" }, 0..) |rel, policy, name, i| {
        const dir = try c.join(&.{ out, name });
        try c.mkdir(dir);
        const source = try r.path(try c.fmt("{s}/{s}", .{ args[2], rel }));
        const bytes = try rec.readAbsolute(&c, source);
        var result: u.Value = undefined;
        while (true) {
            result = try run(&r, source, policy, dir, watch.chunk_bytes);
            if (try j.integer(try j.field(result, "offset")) == bytes.len) break;
        }
        const expected = if (i == 0) try savedRetryRows(&r, source) else try deliveredApplicationRows(&r, args[2]);
        try c.writeJson(try c.join(&.{ dir, "expected.json" }), expected);
        const observed = try j.field(result, "notifications");
        try checkSavedRows(expected, observed);

        // Substitute a later real row that also satisfies the earlier checkpoint.
        var wrong = try u.toValue(c.a, observed);
        const earlier = if (i == 0) "first-attempt" else "app-reachability";
        const later = if (i == 0) "seventh-attempt" else "app-object-bytes";
        try u.put(c.a, &wrong, earlier, try j.field(observed, later));
        if (checkSavedRows(expected, wrong)) |_| return error.WrongOccurrenceAccepted else |err| if (err != error.WrongSavedCheckpoints) return err;
        const repeat = try run(&r, source, policy, dir, watch.chunk_bytes);
        if (!j.eql(result, repeat)) return error.RestartChangedOutbox;
    }
    const state = try c.join(&.{ out, "partial" });
    try c.mkdir(state);
    const stream = try c.join(&.{ tmp, "partial.jsonl" });
    const first = "{\"event\":\"retry_end\",\"sequence\":1}\n";
    const second = "{\"event\":\"retry_end\",\"sequence\":2}";
    try c.write(stream, first ++ second);
    const one = try run(&r, stream, retry, state, watch.chunk_bytes);
    if ((try j.textField(one, "partial_hex")).len != 2 * second.len or try j.integer(try j.field(try j.field(one, "counts"), "seventh-attempt")) != 1) return error.PartialLineLost;
    if (!j.eql(one, try run(&r, stream, retry, state, watch.chunk_bytes))) return error.DuplicateNotification;
    const file = try std.Io.Dir.cwd().openFile(c.io, stream, .{ .mode = .read_write });
    defer file.close(c.io);
    try file.writePositionalAll(c.io, "\n" ++ first ++ first ++ first ++ first ++ "{\"event\":\"retry_end\",\"sequence\":7}\n", first.len + second.len);
    const seven = try run(&r, stream, retry, state, watch.chunk_bytes);
    if ((try j.textField(seven, "partial_hex")).len != 0 or try j.integer(try j.field(try j.field(try j.field(seven, "notifications"), "seventh-attempt"), "sequence")) != 7) return error.SeventhCheckpointMismatch;
    if (!j.eql(seven, try run(&r, stream, retry, state, watch.chunk_bytes))) return error.DuplicateNotification;
    try checkRuleReplacement(&c, out, tmp);
    try c.write(try c.join(&.{ out, "qualification.txt" }), "Matched both retry and all four delivered application rows. Partial line, restart and wrong-occurrence controls passed. An atomic rule replacement after capture executed the original snapshot with its recorded digest. The changed rule left the old cursor untouched and a fresh cursor executed the replacement.\n");
}
