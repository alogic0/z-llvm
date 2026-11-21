//! The storage-owner decision ac69ae9b binds exactly two diagnosis copies.
//! The genuine producer records remain the only source of workspace authority.
const std = @import("std");
const core = @import("engine.zig");
const layout = @import("../validation/storage_paths.zig");

const batch = "local-state/validations/zig-object-emission-20261121/batch-01/";
const packet = batch ++ "storage-closure-publisher-03";
const Member = struct { path: []const u8, bytes: usize, sha256: []const u8 };
const receipt: Member = .{
    .path = packet ++ "/receipt.json",
    .bytes = 58321,
    .sha256 = "c5bfd7e00acfb99c1e9cb0690a287dd483e96d952b2af064db7fc2beacb562f8",
};
const Copy = struct { member: Member, producer: []const u8 };
const copies = [_]Copy{
    .{
        .member = .{ .path = "evidence/diagnosed-01/checks.storage-layout.json", .bytes = 821, .sha256 = "c27e22ff38462d67c6141846a6d364cfc816967751501d28e90d85f86df59ec7" },
        .producer = batch ++ "storage-closure-publisher-01/checks.storage-layout.json",
    },
    .{
        .member = .{ .path = "evidence/diagnosed-02/checks.storage-layout.json", .bytes = 821, .sha256 = "b36ad6f7c4078e8e27d527254fa6c1e2fd8656c423ff69fd23843292e55fca04" },
        .producer = batch ++ "storage-closure-publisher-02/checks.storage-layout.json",
    },
};

pub fn present(e: *core.Engine) !bool {
    const m = e.metadata(packet) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (m.kind != .directory) return error.InvalidArchivedLayoutPacket;
    return true;
}

pub fn isCopy(name: []const u8) bool {
    inline for (copies) |copy| {
        if (std.mem.eql(u8, name, packet ++ "/" ++ copy.member.path)) return true;
    }
    return false;
}

// Bind the guarded read used for parsing to the same identity that the
// collector refreshes before mutation and after quarantine.
fn readControl(e: *core.Engine, path: []const u8, expected: Member) ![]u8 {
    const bytes = try e.read(e.c.gpa, path, expected.bytes);
    errdefer e.c.gpa.free(bytes);
    if (bytes.len != expected.bytes) return error.ArchivedLayoutSizeMismatch;
    try e.check(.{ .path = path, .sha256 = expected.sha256 });
    try e.addControl(path);
    return bytes;
}

fn requireMember(files: []const Member, expected: Member) !void {
    var found = false;
    for (files) |row| {
        if (!std.mem.eql(u8, row.path, expected.path)) continue;
        if (found or row.bytes != expected.bytes or !std.mem.eql(u8, row.sha256, expected.sha256)) return error.InvalidArchivedLayoutMember;
        found = true;
    }
    if (!found) return error.InvalidArchivedLayoutMember;
}

pub fn verifyPacket(e: *core.Engine) !bool {
    if (!try present(e)) return false;
    const bytes = try readControl(e, receipt.path, receipt);
    defer e.c.gpa.free(bytes);
    const parsed = try std.json.parseFromSlice(struct { files: []const Member }, e.c.gpa, bytes, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    if (parsed.value.files.len != 293) return error.InvalidArchivedLayoutInventory;
    inline for (copies) |copy| {
        try requireMember(parsed.value.files, copy.member);
        const archived = try readControl(e, packet ++ "/" ++ copy.member.path, copy.member);
        defer e.c.gpa.free(archived);
        const original = try readControl(e, copy.producer, copy.member);
        defer e.c.gpa.free(original);
        const record = try std.json.parseFromSlice(layout.Record, e.c.gpa, original, .{});
        defer record.deinit();
        try layout.validate(e.c.a, copy.producer, record.value);
        try e.retained_declarations.append(e.c.a, copy.producer);
    }
    try e.retained_declarations.append(e.c.a, packet);
    return true;
}

test "storage cleanup: archive membership requires exactly one row with the recorded size and digest" {
    const expected = copies[0].member;
    try requireMember(&.{ copies[1].member, expected }, expected);
    try std.testing.expectError(error.InvalidArchivedLayoutMember, requireMember(&.{copies[1].member}, expected));
    try std.testing.expectError(error.InvalidArchivedLayoutMember, requireMember(&.{ expected, expected }, expected));
    var changed = expected;
    changed.bytes += 1;
    try std.testing.expectError(error.InvalidArchivedLayoutMember, requireMember(&.{changed}, expected));
    changed = expected;
    changed.sha256 = copies[1].member.sha256;
    try std.testing.expectError(error.InvalidArchivedLayoutMember, requireMember(&.{changed}, expected));
}
