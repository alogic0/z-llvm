//! Exercise the public launcher with its real private image and disposable owners.
const std = @import("std");
const u = @import("validation/common.zig");
const archival = @import("validation/qualify_archival_receipts.zig");
const S = []const u8;
const cwd = std.Io.Dir.cwd();

fn mountNamespace(c: *u.Context) !S {
    var buf: [128]u8 = undefined;
    const len = try cwd.readLink(c.io, "/proc/self/ns/mnt", &buf);
    return c.a.dupe(u8, buf[0..len]);
}

fn privateMounts(c: *u.Context, project: S) !void {
    try archival.requireMounts(c, "/archive-fixture", project);
    const info = try c.read("/proc/self/mountinfo");
    for ([_][2]S{
        .{ "/", "ro" },                             .{ "/src", "ro" },            .{ "/results", "rw" }, .{ "/owner.lock", "ro" },
        .{ "/qualifier", "ro" },                    .{ "/fixture-driver", "ro" }, .{ "/opt/zig", "ro" }, .{ "/usr/local/bin/jqz", "ro" },
        .{ "/usr/local/bin/zig-file-audit", "ro" },
    }) |mount| {
        var lines = std.mem.tokenizeScalar(u8, info, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.tokenizeScalar(u8, line, ' ');
            for (0..4) |_| _ = fields.next() orelse return error.BadMountInfo;
            if (!std.mem.eql(u8, fields.next() orelse return error.BadMountInfo, mount[0])) continue;
            var options = std.mem.splitScalar(u8, fields.next() orelse return error.BadMountInfo, ',');
            if (!std.mem.eql(u8, options.first(), mount[1])) return error.BadMountPermissions;
            break;
        } else return error.MissingPrivateMount;
    }
    try c.write("/results/mount-namespace", try mountNamespace(c));
}

const Case = struct {
    name: S,
    signal: ?std.posix.SIG = null,
    inside: bool = false,
    status: u8,

    fn run(case: Case, c: *u.Context, root: S, scratch: S, exe: S) !void {
        const out = try c.join(&.{ root, case.name });
        const tmp = try c.join(&.{ scratch, case.name });
        try c.mkdir(try c.join(&.{ out, "isolation" }));
        try c.mkdir(tmp);
        const owner = try c.join(&.{ tmp, "owner" });
        const lock = try cwd.createFile(c.io, owner, .{ .exclusive = true });
        defer lock.close(c.io);
        try lock.lock(c.io, .exclusive);
        var env = try c.env.clone(c.a);
        try env.put("ZLLVM_RUN_ROOT", out);
        try env.put("ZLLVM_TEMP_ROOT", tmp);
        const log = try c.createLog(try c.join(&.{ out, "driver.log" }), true);
        defer log.close(c.io);
        var child = try u.process.Child.spawn(c.a, c.io, .{
            .argv = &.{ try c.join(&.{ c.root, "tools/run-archival-fixture" }), exe, c.root, case.name, owner },
            .environ_map = &env,
            .stdout = .{ .file = log },
            .stderr = .{ .file = log },
        });
        defer child.deinit();
        if (case.signal) |sig| {
            const ready = try c.join(&.{ out, "qualifier.ready" });
            for (0..2400) |_| {
                if (u.exists(c.io, ready)) break;
                if (try child.pollFor(50) != null) return error.ExitedBeforeSignal;
            } else return error.PrivateQualifierDidNotStart;
            if (case.inside) {
                const cid = u.trim(try c.read(try c.join(&.{ out, "isolation/archive.cid" })));
                _ = try c.capture(&.{ "docker", "kill", "--signal", @tagName(sig), cid });
            } else try child.signal(sig);
        }
        const term = try child.wait(120_000);
        if (term != .exited or term.exited != case.status) return error.UnexpectedDriverExit;
        if (std.mem.eql(u8, try c.read(try c.join(&.{ out, "mount-namespace" })), try mountNamespace(c))) return error.SharedMountNamespace;
        for ([_]S{ "interruption", "archive" }) |phase| {
            const cid = u.trim(try c.read(try c.fmt("{s}/isolation/{s}.cid", .{ out, phase })));
            if (cid.len != 64) return error.BadContainerId;
            for (cid) |ch| if (!std.ascii.isHex(ch)) return error.BadContainerId;
            const found = try c.capture(&.{ "docker", "ps", "-aq", "--no-trunc", "--filter", try c.fmt("id={s}", .{cid}) });
            if (u.trim(found).len != 0) return error.ContainerLeftBehind;
        }
        try u.files.expectBytes(c.a, c.io, .{ .path = try c.join(&.{ out, "isolation/interruption.result" }), .bytes = "owner SIGKILL 137, container exit 143, container absent\n" });
        if (case.inside or case.signal == null) try u.files.expectBytes(c.a, c.io, .{
            .path = try c.join(&.{ out, "isolation/archive.result" }),
            .bytes = try c.fmt("container exit {d}, container absent\n", .{case.status}),
        });
        try c.writeJson(try c.join(&.{ out, "verified.json" }), .{ .case = case.name, .exit = term.exited, .containers_absent = true });
    }
};
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (std.mem.eql(u8, args[0], "/qualifier")) {
        if (args.len != 4 or !std.mem.eql(u8, args[3], "--private-view")) return error.InvalidQualifierArguments;
        try privateMounts(&c, args[1]);
        if (std.mem.eql(u8, args[2], "exit-37")) std.process.exit(37);
        try u.files.writeAtomic(c.io, .{ .path = "/results/qualifier.ready", .replace = false }, &.{"ready\n"});
        try std.Io.sleep(c.io, .fromSeconds(60), .awake);
        return error.MissedSignal;
    }
    const root = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const scratch = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    const exe = try cwd.realPathFileAlloc(c.io, "/proc/self/exe", c.a);
    for ([_]Case{
        .{ .name = "exit-37", .status = 37 },
        .{ .name = "host-HUP", .signal = .HUP, .status = 143 },
        .{ .name = "host-INT", .signal = .INT, .status = 130 },
        .{ .name = "host-TERM", .signal = .TERM, .status = 143 },
        .{ .name = "container-HUP", .signal = .HUP, .inside = true, .status = 143 },
        .{ .name = "container-INT", .signal = .INT, .inside = true, .status = 143 },
        .{ .name = "container-TERM", .signal = .TERM, .inside = true, .status = 143 },
    }) |case| {
        std.debug.print("checking {s}\n", .{case.name});
        try case.run(&c, root, scratch, exe);
    }
}
