//! Exercise archival-only policies against copies. Source packets are read only.
const std = @import("std");
const rec = @import("future_records.zig");
const u = rec.u;
const j = u.json;
const publish = @import("../publish_validation_receipt.zig");

pub fn requireMounts(c: *u.Context, temporary: []const u8, project: []const u8) !void {
    const info = try c.read("/proc/self/mountinfo");
    var lines = std.mem.tokenizeScalar(u8, info, '\n');
    var private_tmpfs = false;
    var readonly_project = false;
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        for (0..3) |_| _ = fields.next() orelse return error.InvalidMountInfo;
        const root = fields.next() orelse return error.InvalidMountInfo;
        const path = fields.next() orelse return error.InvalidMountInfo;
        const options = fields.next() orelse return error.InvalidMountInfo;
        const mode = options[0 .. std.mem.indexOfScalar(u8, options, ',') orelse options.len];
        if (std.mem.eql(u8, path, temporary))
            private_tmpfs = std.mem.eql(u8, mode, "rw") and std.mem.eql(u8, root, "/") and std.mem.indexOf(u8, line, " - tmpfs ") != null;
        if (std.mem.eql(u8, path, project)) readonly_project = std.mem.eql(u8, mode, "ro");
    }
    if (!private_tmpfs or !readonly_project) return error.PrivateArchiveViewRequired;
}

fn copy(real: *rec.Records, fixture: *rec.Records, source: []const u8, target: []const u8) !void {
    const dest = try fixture.path(target);
    try fixture.c.mkdir(std.fs.path.dirname(dest).?);
    try fixture.c.write(dest, try real.read(source));
}

const PacketCli = struct {
    r: *rec.Records,
    packet: []const u8,
    policy: []const u8,
    bindings: []const []const u8,

    // The public command creates its own work directory for each invocation.
    fn run(cli: PacketCli, label: []const u8, mode: publish.Mode, candidate: []const u8, expected_error: ?anyerror) ![]const u8 {
        const c = cli.r.c;
        const work = try c.fmt("{s}/{s}-{s}", .{ cli.r.work, std.fs.path.basename(cli.packet), label });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(c.a, &.{
            c.env.get("ZIG") orelse "zig",                                    "run",      "-O",           "ReleaseFast",
            try c.join(&.{ c.root, "tools/publish_validation_receipt.zig" }), "--",       @tagName(mode), cli.r.project,
            cli.packet,                                                       cli.policy, candidate,      work,
        });
        try argv.appendSlice(c.a, cli.bindings);
        const result = try cli.r.runner.run(argv.items, work, &c.env, .{});
        const expected_code: i64 = if (expected_error == null) 0 else 1;
        if (!result.completed or result.code != expected_code) return c.fail("archive CLI expected exit {d}, got {d}: {s}", .{ expected_code, result.code, work });
        const stdout = try c.read(try c.fmt("{s}.stdout", .{work}));
        if (expected_error) |err| {
            const stderr = try c.read(try c.fmt("{s}.stderr", .{work}));
            const message = try c.fmt("error: {s}", .{@errorName(err)});
            if (stdout.len != 0 or std.mem.indexOf(u8, stderr, message) == null) return error.WrongArchiveCliFailure;
        } else {
            const digest = try u.digestBytes(c.a, try rec.readAbsolute(c, candidate));
            if (!std.mem.eql(u8, stdout, try c.fmt("{s}\n", .{digest}))) return error.WrongArchiveCliDigest;
        }
        return work;
    }
};

pub fn verifyOriginal(real: *rec.Records, packet: []const u8, policy: []const u8, candidate: []const u8, bindings: []const []const u8) ![]const u8 {
    const cli = PacketCli{ .r = real, .packet = packet, .policy = policy, .bindings = bindings };
    const work = try cli.run("verify", .verify, candidate, null);
    return real.c.read(try real.c.fmt("{s}.stdout", .{work}));
}

fn expectRejection(cli: PacketCli, label: []const u8, mode: publish.Mode, candidate: []const u8) !void {
    const work = try cli.run(label, mode, candidate, error.ValidationFailed);
    const r = cli.r;
    const stderr = try r.c.read(try r.c.join(&.{ work, "query-1.stderr" }));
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
    const cli = PacketCli{ .r = fixture, .packet = packet, .policy = policy, .bindings = bindings };
    _ = try cli.run("exact", .verify, candidate, null);
    try expectRejection(cli, "publish", .publish, candidate);
    try expectRejection(cli, "recheck", .recheck, candidate);
    for ([_][]const u8{ "receipt_mode", "receipt_sha256" }) |key| {
        var spoof: std.ArrayList([]const u8) = .empty;
        try spoof.appendSlice(c.a, bindings);
        try spoof.appendSlice(c.a, &.{ "--arg", key, "forged" });
        var spoofed_cli = cli;
        spoofed_cli.bindings = spoof.items;
        _ = try spoofed_cli.run(key, .verify, candidate, error.DuplicateBinding);
    }
    const spacing = try c.join(&.{ fixture.work, try c.fmt("{s}-reserialized.json", .{packet}) });
    try c.write(spacing, try c.fmt(" {s}", .{raw}));
    try expectRejection(cli, "changed-bytes", .verify, spacing);

    const marker = try fixture.path(try c.fmt("{s}/launcher.exit", .{packet}));
    const original_marker = try rec.readAbsolute(c, marker);
    if (!std.mem.eql(u8, original_marker, "0\n")) return error.UnexpectedOriginalLauncher;
    try c.write(marker, "1\n");
    _ = try cli.run("exact-with-failed-member", .verify, candidate, error.MemberDigestMismatch);
    var changed = try u.toValue(c.a, manifest);
    if (closure_owner != null) {
        try c.write(try c.join(&.{ fixture.work, "quoted-launcher.exit" }), try rec.readAbsolute(c, marker));
        for (try j.arr(changed, "files")) |*member| {
            if (j.is(try j.field(member.*, "path"), "launcher.exit")) {
                member.* = try rec.fileIdentity(c, marker, "launcher.exit");
                break;
            }
        } else return error.MissingOriginalLauncher;
        const fail_marker = try c.join(&.{ fixture.work, "quoted-failed-launcher.json" });
        try c.writeJson(fail_marker, changed);
        try expectRejection(cli, "failed-launcher", .verify, fail_marker);
    } else {
        try c.write(marker, original_marker);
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
        try expectRejection(cli, "omitted-launcher", .verify, omitted);
        var count = try u.toValue(c.a, manifest);
        try u.put(c.a, &count, "commands", u.n(1 + try j.integer(try j.field(count, "commands"))));
        const wrong_count = try c.join(&.{ fixture.work, "select-wrong-command-count.json" });
        try c.writeJson(wrong_count, count);
        try expectRejection(cli, "incremented-count", .verify, wrong_count);
    }
    for ([_][]const u8{ "receipt.json", "receipt.sha256" }) |name| {
        if (fixture.identity(try c.fmt("{s}/{s}", .{ packet, name }))) |_| return error.ArchivePublished else |err| if (err != error.FileNotFound) return err;
    }
    // Only identities leave the private mount. The original raw streams stay
    // with their producing packet and the kernel releases this fixture view.
    var traces = u.array(c.a);
    for (try j.arr(manifest, "files")) |member| {
        const path = try j.str(member, "path");
        if (!std.mem.eql(u8, std.fs.path.basename(path), "profile.events.jsonl")) continue;
        const copy_path = try fixture.path(try c.fmt("{s}/{s}", .{ packet, path }));
        const observed = try rec.fileIdentity(c, copy_path, path);
        if (!j.eql(observed, member)) return error.WrongTraceIdentity;
        try u.add(&traces, observed);
    }
    try c.writeJson(try c.fmt("{s}/{s}-trace-identities.json", .{ fixture.work, packet }), traces);
}
