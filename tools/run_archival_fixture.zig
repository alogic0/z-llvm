//! Host and private-namespace supervisor for the archival receipt qualifier.
const std = @import("std");
const u = @import("validation/common.zig");
const Child = u.process.Child;
const S = []const u8;
const cwd = std.Io.Dir.cwd();
const eql = std.mem.eql;
const image = "sha256:83b2b6703a620bf2e001ab57f7adc414d891787b3c59859b1b62909e48dd2242";

var interrupted: std.atomic.Value(u8) = .init(0);
fn interrupt(sig: std.posix.SIG) callconv(.c) void {
    interrupted.store(if (sig == .INT) 130 else 143, .release);
}
fn checkSignal() !void {
    if (interrupted.load(.acquire) != 0) return error.Interrupted;
}
fn required(c: *u.Context, key: S) !S {
    const value = c.env.get(key) orelse return error.MissingEnvironment;
    if (value.len == 0) return error.MissingEnvironment;
    return value;
}
fn spawn(c: *u.Context, argv: []const S) !Child {
    return Child.spawn(c.a, c.io, .{ .argv = argv, .search_path = true, .environ_map = &c.env, .stdout = .inherit, .stderr = .inherit });
}
fn status(term: Child.Term) !u8 {
    return switch (term) {
        .exited => |code| code,
        .signal => |sig| 128 + @as(u8, @intCast(@backingInt(sig))),
        else => error.UnexpectedWaitStatus,
    };
}
fn wait(child: *Child) !Child.Term {
    while (true) {
        try checkSignal();
        if (try child.pollFor(50) != null) return child.finish();
    }
}
fn executable(c: *u.Context, name: S) !S {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return cwd.realPathFileAlloc(c.io, name, c.a);
    var dirs = std.mem.splitScalar(u8, try required(c, "PATH"), ':');
    while (dirs.next()) |dir| {
        const candidate = try std.fs.path.join(c.a, &.{ dir, name });
        cwd.access(c.io, candidate, .{ .execute = true }) catch |err| switch (err) {
            error.FileNotFound, error.AccessDenied, error.PermissionDenied => continue,
            else => return err,
        };
        return cwd.realPathFileAlloc(c.io, candidate, c.a);
    }
    return error.ExecutableNotFound;
}

const Fixture = struct {
    c: *u.Context,
    out: S,
    qualifier: S,
    project: S,
    batch: S,
    mode: S,
    label: S,
    invocation_label: S,
    driver: S,
    zig_dir: S,
    audit: S,
    jqz: S,
    cpus: S,

    fn file(f: Fixture, name: S) !S {
        return f.c.join(&.{ f.out, "isolation", name });
    }
    fn record(f: Fixture, name: S, data: S) !void {
        try f.c.write(try f.file(name), data);
    }
    fn view(f: Fixture, phase: S, lock: S) !Child {
        const c = f.c;
        const uid = std.os.linux.getuid();
        const gid = std.os.linux.getgid();
        const cid = try f.file(try c.fmt("{s}.cid", .{phase}));
        var argv: std.ArrayList(S) = .empty;
        // zig fmt: off
        try argv.appendSlice(c.a, &.{
            "docker", "run", "--rm", "--pull", "never", "--init", "--read-only", "--network", "none",
            "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
            "--user", try c.fmt("{d}:{d}", .{ uid, gid }), "--cpuset-cpus", f.cpus,
            "--label", f.label, "--label", f.invocation_label, "--cidfile", cid, "--workdir", "/src",
            "--tmpfs", try c.fmt("/archive-fixture:rw,exec,nosuid,nodev,size=1g,mode=0700,uid={d},gid={d}", .{ uid, gid }),
        });
        for ([_][3]S{
            .{ f.project, f.project, ",readonly,bind-recursive=disabled" }, .{ c.root, "/src", ",readonly,bind-recursive=disabled" },
            .{ f.out, "/results", "" },                                     .{ lock, "/owner.lock", ",readonly" },
            .{ f.qualifier, "/qualifier", ",readonly" },                    .{ f.driver, "/fixture-driver", ",readonly" },
            .{ f.zig_dir, "/opt/zig", ",readonly" },                        .{ f.jqz, "/usr/local/bin/jqz", ",readonly" },
            .{ f.audit, "/usr/local/bin/zig-file-audit", ",readonly" },
        }) |mount| try argv.appendSlice(c.a, &.{ "--mount", try c.fmt("type=bind,src={s},dst={s}{s}", .{ mount[0], mount[1], mount[2] }) });
        try argv.appendSlice(c.a, &.{
            "-e", "ZLLVM_RUN_ROOT=/results", "-e", "ZLLVM_TEMP_ROOT=/archive-fixture", "-e", "ZLLVM_PROJECT_ROOT=/src",
            "-e", "ZIG=/opt/zig/zig", "-e", "ZIG_FILE_AUDIT=/usr/local/bin/zig-file-audit",
            "-e", "ZIG_LOCAL_CACHE_DIR=/archive-fixture/local-cache", "-e", "ZIG_GLOBAL_CACHE_DIR=/archive-fixture/global-cache",
            "-e", "TMPDIR=/archive-fixture", "-e", "HOME=/archive-fixture",
            image, "/fixture-driver", "--inside", phase, f.project, f.batch, f.mode,
        });
        // zig fmt: on
        return spawn(c, argv.items);
    }
    fn absent(f: Fixture, phase: S) !void {
        const cid = u.trim(try f.c.read(try f.file(try f.c.fmt("{s}.cid", .{phase}))));
        if (cid.len != 64) return error.InvalidContainerId;
        for (cid) |ch| if (!std.ascii.isHex(ch)) return error.InvalidContainerId;
        if (try f.present(cid)) return error.ContainerStillPresent;
    }
    fn present(f: Fixture, cid: S) !bool {
        const filter = try f.c.fmt("id={s}", .{cid});
        return u.trim(try f.c.capture(&.{ "docker", "ps", "-aq", "--no-trunc", "--filter", filter })).len != 0;
    }
    fn cleanup(f: Fixture) !void {
        const filter = try f.c.fmt("label={s}", .{f.invocation_label});
        var ids = std.mem.tokenizeScalar(u8, try f.c.capture(&.{ "docker", "ps", "-aq", "--no-trunc", "--filter", filter }), '\n');
        while (ids.next()) |id| {
            // --rm may have already finished between the listing and removal.
            _ = f.c.capture(&.{ "docker", "rm", "-f", id }) catch |err| {
                if (try f.present(id)) return err;
                continue;
            };
            if (try f.present(id)) return error.ContainerStillPresent;
        }
    }
    fn exercise(f: Fixture, owner_lock: S) !u8 {
        const c = f.c;
        const expected = c.read(try c.join(&.{ f.out, "expected-source-revision.txt" })) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (expected) |bytes| {
            const revision = try c.capture(&.{ "git", "-C", c.root, "rev-parse", "--verify", "HEAD" });
            if (!eql(u8, std.mem.trimEnd(u8, revision, "\n"), std.mem.trimEnd(u8, bytes, "\n"))) return error.SourceRevisionMismatch;
            _ = try c.capture(&.{ "git", "-C", c.root, "diff", "--quiet", u.trim(revision), "--" });
            try f.record("source-revision.txt", revision);
        }
        try f.record("image-id", image ++ "\n");
        const path = try c.join(&.{ std.fs.path.dirname(f.driver).?, "archive-interruption.lock" });
        const lock = try cwd.createFile(c.io, path, .{ .exclusive = true, .read = true });
        defer lock.close(c.io);
        var holder = try spawn(c, &.{ "flock", "--no-fork", "-x", path, "sleep", "60" });
        defer holder.deinit();
        for (0..100) |_| {
            try checkSignal();
            if (!try lock.tryLock(c.io, .shared)) break;
            lock.unlock(c.io);
            if (try holder.pollFor(50) != null) return error.HolderExited;
        } else return error.LockTimedOut;
        var client = try f.view("interruption", path);
        defer client.deinit();
        const ready = try f.file("interruption.ready");
        for (0..200) |_| {
            try checkSignal();
            const stat = cwd.statFile(c.io, ready, .{}) catch |err| switch (err) {
                error.FileNotFound => null,
                else => return err,
            };
            if (stat != null and stat.?.size != 0) break;
            if (try client.pollFor(50) != null) return error.ProbeExited;
        } else return error.ReadinessTimedOut;
        try holder.signal(.KILL);
        const owner = try wait(&holder);
        if (owner != .signal or owner.signal != .KILL) return error.WrongOwnerStatus;
        const probe = try wait(&client);
        if (probe != .exited or probe.exited != 143) return error.WrongContainerStatus;
        try f.absent("interruption");
        try f.record("interruption.result", "owner SIGKILL 137, container exit 143, container absent\n");

        try checkSignal();
        var archive = try f.view("archive", owner_lock);
        defer archive.deinit();
        const code = try status(try wait(&archive));
        try f.absent("archive");
        try f.record("archive.result", try c.fmt("container exit {d}, container absent\n", .{code}));
        return code;
    }
};

fn host(c: *u.Context, args: []const S) !u8 {
    if (args.len != 4 and args.len != 5) return error.ExpectedQualifierProjectBatchAndOwnerLock;
    const tmp = try required(c, "ZLLVM_TEMP_ROOT");
    var lines = std.mem.tokenizeScalar(u8, try c.read("/proc/self/status"), '\n');
    const cpus = while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Cpus_allowed_list:")) break u.trim(line["Cpus_allowed_list:".len..]);
    } else return error.MissingCpuAffinity;
    const driver = try cwd.realPathFileAlloc(c.io, "/proc/self/exe", c.a);
    const f = Fixture{
        .c = c,
        .out = try required(c, "ZLLVM_RUN_ROOT"),
        .project = args[1],
        .qualifier = args[0],
        .batch = args[2],
        .mode = if (args.len == 5 and args[4].len > 0) args[4] else "--private-view",
        .label = try c.fmt("zllvm.archive.fixture={s}", .{tmp}),
        // The public wrapper gives each launch its own executable directory.
        // Overlapping stages can share a temporary root without sharing removal authority.
        .invocation_label = try c.fmt("zllvm.archive.driver={s}", .{driver}),
        .driver = driver,
        .cpus = cpus,
        .zig_dir = std.fs.path.dirname(try executable(c, try required(c, "ZIG"))) orelse return error.MissingZigDirectory,
        .audit = try executable(c, try required(c, "ZIG_FILE_AUDIT")),
        .jqz = try executable(c, "jqz"),
    };
    const result = f.exercise(args[3]);
    try f.cleanup();
    return result;
}

fn inside(c: *u.Context, args: []const S) !u8 {
    if (args.len != 4) return error.InvalidPrivateInvocation;
    const phase = args[0];
    const probe = eql(u8, phase, "interruption");
    if (!probe and !eql(u8, phase, "archive")) return error.InvalidPhase;
    var lines = std.mem.tokenizeScalar(u8, try c.read("/proc/self/mountinfo"), '\n');
    var mounts: std.Io.Writer.Allocating = .init(c.a);
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        for (0..4) |_| _ = fields.next() orelse return error.InvalidMountInfo;
        if (u.contains(&.{ args[1], "/src", "/archive-fixture", "/results" }, fields.next() orelse return error.InvalidMountInfo))
            try mounts.writer.print("{s}\n", .{line});
    }
    try c.write(try c.fmt("/results/isolation/{s}.mounts", .{phase}), mounts.written());
    const lock = try cwd.openFile(c.io, "/owner.lock", .{});
    defer lock.close(c.io);
    if (try lock.tryLock(c.io, .shared)) return 143;
    if (probe) {
        try c.write("/archive-fixture/profile.events.jsonl", "probe\n");
        try c.write("/archive-fixture/checks.storage-layout.json", "probe\n");
        try c.write("/results/isolation/interruption.ready", "ready\n");
    }
    var child = try spawn(c, if (probe) &.{ "sleep", "60" } else &.{ "/qualifier", args[1], args[2], args[3] });
    defer child.deinit();
    while (true) {
        if (interrupted.load(.acquire) != 0 or try lock.tryLock(c.io, .shared)) return 143;
        if (try child.pollFor(50) != null) return status(try child.finish());
    }
}
pub fn main(init: std.process.Init) !void {
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = interrupt }, .mask = std.posix.sigemptyset(), .flags = 0 };
    for ([_]std.posix.SIG{ .HUP, .INT, .TERM }) |sig| std.posix.sigaction(sig, &action, null);
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 2) return error.ExpectedArguments;
    const private = eql(u8, args[1], "--inside");
    var c = u.Context{ .io = init.io, .gpa = init.gpa, .a = a, .root = if (private) "/src" else args[1], .env = init.environ_map.* };
    const result = if (private) inside(&c, args[2..]) else host(&c, args[2..]);
    const signal = interrupted.load(.acquire);
    const code = result catch |err| switch (err) {
        error.Interrupted => signal,
        else => {
            if (c.diagnostic) |detail| std.debug.print("{s}\n", .{detail});
            return err;
        },
    };
    std.process.exit(if (signal == 0) code else if (private) 143 else signal);
}
