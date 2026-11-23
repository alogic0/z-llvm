//! Exercise archival-only policies against copies. Source packets are read only.
const std = @import("std");
const rec = @import("future_records.zig");
const u = rec.u;
const j = u.json;
const publish = @import("../publish_validation_receipt.zig");

fn copy(real: *rec.Records, fixture: *rec.Records, source: []const u8, target: []const u8) !void {
    const dest = try fixture.path(target);
    try fixture.c.mkdir(std.fs.path.dirname(dest).?);
    try fixture.c.write(dest, try real.read(source));
}

fn expectRejection(r: *rec.Records, mode: publish.Mode, packet: []const u8, policy: []const u8, candidate: []const u8, bindings: []const []const u8) !void {
    if (publish.run(r, mode, packet, policy, candidate, bindings)) |_| return error.ArchiveControlAccepted else |err| if (err != error.ValidationFailed) return err;
    const stderr = try r.c.read(try r.c.fmt("{s}/query-{d}.stderr", .{ r.work, r.sequence }));
    const detail = try j.field((try j.parse(r.c.a, stderr)).value, "detail");
    const digest = try u.digestBytes(r.c.a, try rec.readAbsolute(r.c, candidate));
    if (!j.is(try j.field(detail, "reason"), "archival_receipt") or
        !j.is(try j.field(detail, "mode"), @tagName(mode)) or
        !j.is(try j.field(detail, "sha256"), digest)) return error.WrongArchiveRejection;
}

pub fn check(real: *rec.Records, fixture: *rec.Records, rel: []const u8, policy: []const u8, bindings: []const []const u8, closure_owner: ?[]const u8) !void {
    const c = fixture.c;
    const packet = std.fs.path.basename(rel);
    const raw = try real.read(try c.fmt("{s}/receipt.json", .{rel}));
    const manifest = (try j.parse(c.a, raw)).value;
    for (try j.arr(manifest, "files")) |member| {
        const path = try j.str(member, "path");
        try copy(real, fixture, try c.fmt("{s}/{s}", .{ rel, path }), try c.fmt("{s}/{s}", .{ packet, path }));
    }
    if (closure_owner) |owner| {
        for ([_][]const u8{ "terminal.exit", "collection.path" }) |name| {
            const path = try c.fmt("{s}/{s}", .{ owner, name });
            try copy(real, fixture, path, path);
        }
        const report = try real.marker(try c.fmt("{s}/collection.path", .{owner}));
        try copy(real, fixture, report, report);
        const storage = try real.load(try c.fmt("{s}/storage.json", .{rel}));
        const log = try j.str(try j.field(storage, "final_log"), "path");
        if (!std.fs.path.isAbsolute(log)) try copy(real, fixture, log, log);
    }

    const candidate = try c.join(&.{ fixture.work, try c.fmt("{s}-original.json", .{packet}) });
    try c.write(candidate, raw);
    _ = try publish.run(fixture, .verify, packet, policy, candidate, bindings);
    try expectRejection(fixture, .publish, packet, policy, candidate, bindings);
    try expectRejection(fixture, .recheck, packet, policy, candidate, bindings);
    for ([_][]const u8{ "receipt_mode", "receipt_sha256" }) |key| {
        var spoof: std.ArrayList([]const u8) = .empty;
        try spoof.appendSlice(c.a, bindings);
        try spoof.appendSlice(c.a, &.{ "--arg", key, "forged" });
        if (publish.run(fixture, .verify, packet, policy, candidate, spoof.items)) |_| return error.TrustedBindingOverridden else |err| if (err != error.DuplicateBinding) return err;
    }
    const spacing = try c.join(&.{ fixture.work, try c.fmt("{s}-reserialized.json", .{packet}) });
    try c.write(spacing, try c.fmt(" {s}", .{raw}));
    try expectRejection(fixture, .verify, packet, policy, spacing, bindings);

    var changed = try u.toValue(c.a, manifest);
    if (closure_owner != null) {
        const marker = try fixture.path(try c.fmt("{s}/launcher.exit", .{packet}));
        try c.write(marker, "1\n");
        try c.write(try c.join(&.{ fixture.work, "quoted-launcher.exit" }), try rec.readAbsolute(c, marker));
        for (try j.arr(changed, "files")) |*member| {
            if (j.is(try j.field(member.*, "path"), "launcher.exit")) {
                member.* = try rec.fileIdentity(c, marker, "launcher.exit");
                break;
            }
        } else return error.MissingOriginalLauncher;
        const fail_marker = try c.join(&.{ fixture.work, "quoted-failed-launcher.json" });
        try c.writeJson(fail_marker, changed);
        try expectRejection(fixture, .verify, packet, policy, fail_marker, bindings);
    } else {
        var files = try j.field(changed, "files");
        for (files.array.items, 0..) |member, i| {
            if (j.is(try j.field(member, "path"), "launcher.exit")) {
                _ = files.array.orderedRemove(i);
                break;
            }
        } else return error.MissingOriginalLauncher;
        try u.put(c.a, &changed, "files", files);
        const omitted = try c.join(&.{ fixture.work, "select-missing-launcher.json" });
        try c.writeJson(omitted, changed);
        try expectRejection(fixture, .verify, packet, policy, omitted, bindings);
        var count = try u.toValue(c.a, manifest);
        try u.put(c.a, &count, "commands", u.n(1 + try j.integer(try j.field(count, "commands"))));
        const wrong_count = try c.join(&.{ fixture.work, "select-wrong-command-count.json" });
        try c.writeJson(wrong_count, count);
        try expectRejection(fixture, .verify, packet, policy, wrong_count, bindings);
    }
    for ([_][]const u8{ "receipt.json", "receipt.sha256" }) |name| {
        if (fixture.identity(try c.fmt("{s}/{s}", .{ packet, name }))) |_| return error.ArchivePublished else |err| if (err != error.FileNotFound) return err;
    }
    // Preserve the inspected trace copies in evidence before releasing scratch.
    for (try j.arr(manifest, "files")) |member| {
        const path = try j.str(member, "path");
        if (!std.mem.eql(u8, std.fs.path.basename(path), "profile.events.jsonl")) continue;
        const source = try fixture.path(try c.fmt("{s}/{s}", .{ packet, path }));
        const kept = try c.join(&.{ fixture.work, packet, path });
        try c.mkdir(std.fs.path.dirname(kept).?);
        try c.write(kept, try rec.readAbsolute(c, source));
        if (!j.eql(try rec.fileIdentity(c, kept, path), member)) return error.WrongRetainedTrace;
        try std.Io.Dir.cwd().deleteFile(c.io, source);
    }
}
