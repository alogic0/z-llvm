//! Consume one bounded batch of an append-only NDJSON stream. The durable
//! notifications object is an outbox keyed by checkpoint, not a send callback.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const j = u.json;
const eq = std.mem.eql;
const engine = @import("validation/embedded_query.zig");
pub const chunk_bytes = 256 * 1024;
const line_limit = engine.line_limit;
fn integer(v: u.Value, key: []const u8) !usize {
    return std.math.cast(usize, try j.integer(try j.field(v, key))) orelse error.BadProgressState;
}
fn loadState(r: *rec.Records, path: []const u8, source: u.Value) !u.Value {
    const bytes = rec.readAbsolute(r.c, path) catch |err| switch (err) {
        error.FileNotFound => return u.toValue(r.c.a, .{ .schema = "validation-progress-v1", .source = source, .offset = 0, .partial_hex = "", .counts = u.object(r.c.a), .notifications = u.object(r.c.a) }),
        else => return err,
    };
    const state = (try j.parse(r.c.a, bytes)).value;
    if (!j.is(try j.field(state, "schema"), "validation-progress-v1") or !j.eql(try j.field(state, "source"), source)) return error.DifferentProgressSource;
    return state;
}
pub fn poll(r: *rec.Records, stream: []const u8, policy: []const u8, state_dir: []const u8, limit: usize) !u.Value {
    if (!std.fs.path.isAbsolute(policy)) return error.ExpectedRegularStreamAndPolicy;
    return pollNamed(r, stream, policy, try rec.readBounded(r.c.a, r.c.io, policy, 64 * 1024), null, state_dir, limit);
}

/// The digest and jqz input have a single source, even if the original rule
/// is replaced while this poll waits for its cursor or reads a new batch.
pub fn pollCaptured(r: *rec.Records, stream: []const u8, rule: []const u8, state_dir: []const u8, limit: usize) !u.Value {
    return pollNamed(r, stream, "captured-policy.jqz", rule, null, state_dir, limit);
}

pub fn pollProgram(r: *rec.Records, stream: []const u8, policy: []const u8, program: *const engine.query.Program, state_dir: []const u8, limit: usize) !u.Value {
    return pollNamed(r, stream, policy, program.source, program, state_dir, limit);
}

fn pollNamed(r: *rec.Records, stream: []const u8, policy: []const u8, rule: []const u8, program: ?*const engine.query.Program, state_dir: []const u8, limit: usize) !u.Value {
    const lock_dir = try rec.audit.openRoot(r.c.io, state_dir);
    defer lock_dir.close(r.c.io);
    const lock: std.Io.File = .{ .handle = lock_dir.handle, .flags = .{ .nonblocking = false } };
    try lock.lock(r.c.io, .exclusive);
    defer lock.unlock(r.c.io);
    const parent = try rec.audit.openRoot(r.c.io, std.fs.path.dirname(stream) orelse return error.InvalidStream);
    defer parent.close(r.c.io);
    const name = std.fs.path.basename(stream);
    const meta = try rec.audit.child(r.c.a, parent, name);
    if (meta.kind != .file) return error.ExpectedRegularStreamAndPolicy;
    const file = try parent.openFile(r.c.io, name, .{ .follow_symlinks = false });
    defer file.close(r.c.io);
    const opened = try rec.audit.descriptor(file.handle);
    if (opened.inode != meta.inode or opened.device != meta.device) return error.StreamRotated;
    const source = try u.toValue(r.c.a, .{ .path = stream, .device = meta.device, .inode = meta.inode, .policy_sha256 = try u.digestBytes(r.c.a, rule) });
    const state_path = try r.c.join(&.{ state_dir, "progress.json" });
    var state = try loadState(r, state_path, source);
    const offset = try integer(state, "offset");
    if (offset > meta.size) return error.StreamTruncated;
    const old = try j.textField(state, "partial_hex");
    if (old.len % 2 != 0 or old.len / 2 > line_limit or old.len / 2 > offset) return error.BadProgressState;
    const n: usize = @intCast(@min(limit, meta.size - offset));
    if (n == 0) return state;
    const data = try r.c.a.alloc(u8, old.len / 2 + n);
    _ = try std.fmt.hexToBytes(data[0 .. old.len / 2], old);
    if (try file.readPositionalAll(r.c.io, data[old.len / 2 ..], offset) != n) return error.StreamTruncated;
    const end = if (std.mem.lastIndexOfScalar(u8, data, '\n')) |last| last + 1 else 0;
    const suffix = data[end..];
    if (suffix.len > line_limit) return error.ProgressLineTooLong;
    var counts = try j.field(state, "counts");
    var alerts = try j.field(state, "notifications");
    if (counts != .object or alerts != .object) return error.BadProgressState;
    if (end != 0) {
        const batch = try r.c.fmt("{s}/rows-{d}.jsonl", .{ r.work, offset });
        // Keep the historical input_filename() value. A batch can emit zero rows.
        const input = engine.Input{ .filename = batch, .bytes = data[0..end], .ndjson = true };
        const output = if (program) |p| try engine.runProgram(r, policy, p, input, false) else try engine.run(r, policy, rule, &.{}, input, false);
        var rows = std.mem.tokenizeScalar(u8, output, '\n');
        while (rows.next()) |line| {
            const event = (try j.parse(r.c.a, line)).value;
            const key = try j.str(event, "key");
            const target = try integer(event, "occurrence");
            if (target == 0) return error.InvalidOccurrence;
            if (alerts.object.contains(key)) continue;
            const count = if (counts.object.get(key)) |v| try j.integer(v) else 0;
            try u.put(r.c.a, &counts, key, u.n(count + 1));
            if (count + 1 == target) try u.put(r.c.a, &alerts, key, try j.field(event, "record"));
        }
    }
    const final = try rec.audit.child(r.c.a, parent, name);
    if (final.inode != meta.inode or final.device != meta.device or final.size < meta.size) return error.StreamRotated;
    var hex = try r.c.a.alloc(u8, suffix.len * 2);
    for (suffix, 0..) |byte, i| hex[2 * i ..][0..2].* = std.fmt.bytesToHex([1]u8{byte}, .lower);
    try u.put(r.c.a, &state, "offset", u.n(offset + n));
    try u.put(r.c.a, &state, "partial_hex", u.s(hex));
    try u.put(r.c.a, &state, "counts", counts);
    try u.put(r.c.a, &state, "notifications", alerts);
    // The cursor and all first observations become visible in the same rename.
    try r.c.writeJson(state_path, state);
    return state;
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 5) return error.ExpectedStreamPolicyExistingStateDirectoryNewQueryDirectory;
    var r = try rec.Records.init(&c, c.root, args[4]);
    const state = try poll(&r, args[1], args[2], args[3], chunk_bytes);
    try c.print("offset {d}, {d} durable checkpoint(s)\n", .{ try integer(state, "offset"), (try j.field(state, "notifications")).object.count() });
}
