//! MODE PROJECT PACKET POLICY CANDIDATE NEW_WORK [--bind NAME MEMBER | --arg NAME TEXT]...
//! POLICY checks experiment fields/membership and returns an array of additional
//! project-relative file identities (e.g. independently accepted delivery records).
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const j = u.json;
const files = u.files;
const storage_closure = @import("validation/storage_closure.zig");
const eq = std.mem.eql;
pub const Mode = enum { verify, publish, recheck };
fn memberId(r: *rec.Records, seen: *std.StringHashMapUnmanaged(void), row: u.Value, packet: []const u8, extra: bool) !void {
    const rel = try j.str(row, "path");
    if (!rec.policy.relative(rel)) return error.NonCanonicalMember;
    const path = if (extra) rel else try r.c.fmt("{s}/{s}", .{ packet, rel });
    if (!rec.policy.within(packet, path) or eq(u8, path, packet)) return error.OutsidePacket;
    const name = path[packet.len + 1 ..];
    if (eq(u8, name, "receipt.json") or eq(u8, name, "receipt.sha256")) return error.SelfReference;
    if ((try seen.getOrPut(r.c.a, name)).found_existing) return error.DuplicateMember;
    const observed = try r.identity(path);
    if (!j.eql(try j.field(observed, "bytes"), try j.field(row, "bytes"))) return error.MemberSizeMismatch;
    if (!eq(u8, try j.str(observed, "sha256"), try j.str(row, "sha256"))) return error.MemberDigestMismatch;
}
fn finished(r: *rec.Records, packet: []const u8, stage: []const u8, seen: std.StringHashMapUnmanaged(void)) !void {
    if (!rec.policy.relative(stage)) return error.InvalidStage;
    const checks = try r.c.fmt("{s}/checks.json", .{stage});
    const exit = try r.c.fmt("{s}/launcher.exit", .{stage});
    if (!seen.contains(checks) or !seen.contains(exit)) return error.UnboundStageStatus;
    const record = try r.load(try r.c.fmt("{s}/{s}", .{ packet, checks }));
    const code = try r.marker(try r.c.fmt("{s}/{s}", .{ packet, exit }));
    if (!eq(u8, code, "0") or !j.is(try j.field(record, "status"), "finished") or try j.integer(try j.field(record, "returncode")) != 0 or
        try j.integer(try j.field(record, "actual_returncode")) != 0) return error.UnsuccessfulStage;
}
fn validate(r: *rec.Records, mode: Mode, packet: []const u8, policy: []const u8, input: []const u8, bindings: []const []const u8) ![]const u8 {
    const bytes = try rec.readAbsolute(r.c, input);
    const v = (try j.parse(r.c.a, bytes)).value;
    if (v != .object or v.object.contains("files") == v.object.contains("members")) return error.ExpectedOneInventory;
    const rows = try j.arr(v, if (v.object.contains("files")) "files" else "members");
    if (rows.len == 0) return error.EmptyInventory;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (rows) |row| try memberId(r, &seen, row, packet, false);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(r.c.a, &.{ "jqz", "-e", "--arg", "packet", packet, "--arg", "receipt_mode", @tagName(mode), "--arg", "receipt_sha256", try u.digestBytes(r.c.a, bytes) });
    var names: std.StringHashMapUnmanaged(void) = .empty;
    try names.put(r.c.a, "packet", {});
    try names.put(r.c.a, "receipt", {});
    try names.put(r.c.a, "receipt_mode", {});
    try names.put(r.c.a, "receipt_sha256", {});
    if (bindings.len % 3 != 0) return error.InvalidBindings;
    try names.put(r.c.a, "finished", {});
    var stages = u.array(r.c.a);
    try names.put(r.c.a, "closed", {});
    var closed = u.array(r.c.a);
    var i: usize = 0;
    while (i < bindings.len) : (i += 3) {
        const flag = bindings[i];
        const varname = bindings[i + 1];
        if ((try names.getOrPut(r.c.a, varname)).found_existing) return error.DuplicateBinding;
        const value = bindings[i + 2];
        if (eq(u8, flag, "--bind")) {
            if (!seen.contains(value)) return error.UnboundPolicyInput;
            const bound_name = try r.c.fmt("{s}_path", .{varname});
            if ((try names.getOrPut(r.c.a, bound_name)).found_existing) return error.DuplicateBinding;
            try argv.appendSlice(r.c.a, &.{ "--arg", bound_name, value, "--slurpfile", varname, try r.path(try r.c.fmt("{s}/{s}", .{ packet, value })) });
        } else if (eq(u8, flag, "--stage")) {
            try finished(r, packet, value, seen);
            try u.add(&stages, u.s(value));
            try argv.appendSlice(r.c.a, &.{ "--arg", varname, value });
        } else if (eq(u8, flag, "--closure")) {
            // The record is packet-relative. Owner markers use the project root.
            if (!seen.contains(varname)) return error.UnboundPolicyInput;
            try u.add(&closed, u.s(varname));
            _ = try storage_closure.verify(r.c.a, r.c.io, r.project, try r.path(try r.c.fmt("{s}/{s}", .{ packet, varname })), try r.path(value));
        } else if (eq(u8, flag, "--arg")) try argv.appendSlice(r.c.a, &.{ flag, varname, value }) else return error.InvalidBindings;
    }
    const snapshot = try r.querySnapshot("receipt.json", bytes);
    try argv.appendSlice(r.c.a, &.{ "--argjson", "finished", try r.encode(stages), "--argjson", "closed", try r.encode(closed), "--slurpfile", "receipt", snapshot, "-f", policy, snapshot });
    const extras = (try j.parse(r.c.a, try r.query(argv.items))).value;
    for (try j.array(extras)) |row| try memberId(r, &seen, row, packet, true);
    if (!eq(u8, bytes, try rec.readAbsolute(r.c, input))) return error.CandidateChanged;
    return bytes;
}
fn sameFile(c: *u.Context, path: []const u8, bytes: []const u8) !void {
    if (!eq(u8, bytes, try rec.readAbsolute(c, path))) return error.ConflictingPublication;
}
fn publishOnce(c: *u.Context, path: []const u8, bytes: []const u8) !void {
    files.writeAtomic(c.io, .{ .path = path, .replace = false }, &.{bytes}) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
    try sameFile(c, path, bytes);
}
pub fn run(r: *rec.Records, mode: Mode, packet: []const u8, policy: []const u8, candidate: []const u8, bindings: []const []const u8) ![]const u8 {
    if (!std.fs.path.isAbsolute(policy) or !std.mem.endsWith(u8, policy, ".jqz") or !std.fs.path.isAbsolute(candidate)) return error.ExpectedAbsoluteInputs;
    const packet_path = try r.path(packet);
    const dir = try rec.audit.openRoot(r.c.io, packet_path);
    defer dir.close(r.c.io);
    const lock: std.Io.File = .{ .handle = dir.handle, .flags = .{ .nonblocking = false } };
    try lock.lock(r.c.io, if (mode == .publish) .exclusive else .shared);
    defer lock.unlock(r.c.io);
    const dest = try r.c.join(&.{ packet_path, "receipt.json" });
    const side = try r.c.join(&.{ packet_path, "receipt.sha256" });
    const bytes = try validate(r, mode, packet, policy, candidate, bindings);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const line = try r.c.fmt("{s}\n", .{std.fmt.bytesToHex(digest, .lower)});
    if (mode == .verify) return line;
    if (mode == .publish) {
        sameFile(r.c, side, line) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        if (!eq(u8, bytes, try validate(r, mode, packet, policy, candidate, bindings))) return error.CandidateChanged;
        try publishOnce(r.c, dest, bytes);
    }
    try sameFile(r.c, dest, bytes);
    if (!eq(u8, bytes, try validate(r, mode, packet, policy, dest, bindings))) return error.ConflictingPublication;
    if (mode == .publish) try publishOnce(r.c, side, line) else try sameFile(r.c, side, line);
    return line;
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len < 7) return error.ExpectedModeProjectPacketPolicyCandidateNewWork;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.InvalidMode;
    var r = try rec.Records.init(&c, args[2], args[6]);
    const digest = run(&r, mode, args[3], args[4], args[5], args[7..]) catch |err| {
        if (c.diagnostic) |d| std.log.err("{s}", .{d});
        return err;
    };
    try std.Io.File.stdout().writeStreamingAll(c.io, digest);
}
