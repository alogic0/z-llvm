//! rows CURSOR | PARENT_PACKET RECEIPT_SHA256 TRACE_MEMBER ORDINARY_PROFILE_MEMBER
const std = @import("std");
const rec = @import("validation/future_records.zig");
const returns = @import("validation/select_retry_returns.zig");
const u = rec.u;
const j = u.json;

fn traceMetadata(c: *u.Context, path: []const u8) !rec.audit.Metadata {
    const dir = try rec.audit.openRoot(c.io, std.fs.path.dirname(path).?);
    defer dir.close(c.io);
    return rec.audit.child(c.a, dir, std.fs.path.basename(path));
}

fn checkedMember(r: *rec.Records, packet: []const u8, receipt: u.Value, member: []const u8) !u.Value {
    if (!rec.policy.relative(member)) return error.InvalidMember;
    const id = try rec.fileIdentity(r.c, try r.path(try r.c.fmt("{s}/{s}", .{ packet, member })), member);
    var found: usize = 0;
    for (try j.arr(receipt, "members")) |row| {
        if (!j.is(try j.field(row, "path"), member)) continue;
        if (!j.eql(id, row)) return error.MemberIdentityMismatch;
        found += 1;
    }
    if (found != 1) return error.MissingOrDuplicateSourceMember;
    return id;
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len == 3 and std.mem.eql(u8, args[1], "rows")) {
        const rows = try returns.summarize(c.a, try c.load(args[2]));
        try c.print("{s}\n", .{try std.json.Stringify.valueAlloc(c.a, rows, .{})});
        return;
    }
    if (args.len != 5) return error.ExpectedParentPacketDigestTraceMemberOrdinaryProfileMember;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, c.env.get("ZLLVM_STORAGE_ROOT") orelse c.root, try c.join(&.{ out, "commands" }));
    const packet = args[1];
    if (!rec.policy.candidate(packet) or !rec.policy.hash(args[2]) or std.mem.eql(u8, args[3], args[4])) return error.InvalidSource;
    const receipt_path = try c.fmt("{s}/receipt.json", .{packet});
    const bytes = try r.read(receipt_path);
    if (!std.mem.eql(u8, try u.digestBytes(c.a, bytes), args[2])) return error.WrongParentReceipt;
    const receipt = (try j.parse(c.a, bytes)).value;
    const stream = try r.path(try c.fmt("{s}/{s}", .{ packet, args[3] }));
    const ordinary = try r.path(try c.fmt("{s}/{s}", .{ packet, args[4] }));
    const before = try traceMetadata(&c, stream);
    const trace = try checkedMember(&r, packet, receipt, args[3]);
    const profile = try checkedMember(&r, packet, receipt, args[4]);
    const ordinary_dir = std.fs.path.dirname(ordinary).?;
    if (std.mem.eql(u8, std.fs.path.dirname(stream).?, ordinary_dir)) return error.ExpectedSeparateAggregateOnlyControl;
    if (traceMetadata(&c, try c.join(&.{ ordinary_dir, "profile.events.jsonl" }))) |_| {
        return error.ExpectedSeparateAggregateOnlyControl;
    } else |err| if (err != error.FileNotFound) return err;
    const control_bytes = try rec.readAbsolute(&c, ordinary);
    if (!j.is(try j.field(profile, "sha256"), try u.digestBytes(c.a, control_bytes))) return error.MemberIdentityMismatch;
    const snapshot = try c.join(&.{ tmp, "ordinary-profile.json" });
    try u.files.writeAtomic(c.io, .{ .path = snapshot, .replace = false }, &.{control_bytes});
    const control = (try j.parse(c.a, try r.filter("-e", "future_validation/select-retry-aggregate.jqz", &.{}, &.{snapshot}))).value;
    const rule = try r.rule("future_validation/select-retry-events.jqz");
    const cursor = try c.join(&.{ out, "progress.json" });
    const length = try j.integer(try j.field(trace, "bytes"));
    if (length <= 0) return error.EmptyTrace;
    var offset: i64 = 0;
    var state: u.Value = undefined;
    while (offset < length) {
        _ = try r.query(&.{ c.env.get("ZIG") orelse "zig", "run", "-O", "ReleaseFast", try c.join(&.{ c.root, "tools/poll_validation_progress.zig" }), "--", stream, rule, out, try c.fmt("{s}/poll-{d}", .{ tmp, offset }) });
        state = try c.load(cursor);
        const next = try j.integer(try j.field(state, "offset"));
        if (next <= offset or next > length) return error.WrongProgressOffset;
        offset = next;
    }
    const source = try j.field(state, "source");
    if (!before.eql(try traceMetadata(&c, stream)) or
        try j.integer(try j.field(source, "inode")) != before.inode or
        try j.integer(try j.field(source, "device")) != before.device) return error.ChangedTrace;
    if (!j.is(try j.field(state, "partial_hex"), "") or !j.is(try j.field(source, "path"), stream)) return error.IncompleteCursor;
    const summary = try returns.summarize(c.a, state);
    if (!summary.terminal) return error.IncompleteTrace;
    _ = try checkedMember(&r, packet, receipt, args[3]);
    _ = try checkedMember(&r, packet, receipt, args[4]);
    try c.writeJson(try c.join(&.{ out, "readback.json" }), .{
        .schema = "select-retry-readback-v1",
        .parent_packet = packet,
        .parent_sha256 = args[2],
        .trace = trace,
        .ordinary_profile = profile,
        .ordinary = control,
        .traced = summary,
    });
}
