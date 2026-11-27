//! Poll the existing tmux watcher/worker panes; deliver only confirmed idle notices.
const std = @import("std");
const u = @import("validation/common.zig");
const state = @import("watcher/state.zig");
const S = []const u8;
const cwd = std.Io.Dir.cwd();
pub const Paths = struct { log: S = "/tmp/z_llvm_watcher_loop.log", pid: S = "/tmp/z_llvm_watcher_loop.pid" };
const buffer = "z_llvm_watcher_directive";
const initial = std.mem.trimEnd(u8, @embedFile("watcher/initial.txt"), "\n");
const stopped = std.mem.trimEnd(u8, @embedFile("watcher/stopped.txt"), "\n");
const reminder = std.mem.trimEnd(u8, @embedFile("watcher/reminder.txt"), "\n");
fn interval(env: *const std.process.Environ.Map, key: S, default: i64) !i64 {
    const raw = env.get(key) orelse return default;
    if (raw.len == 0) return default;
    if (raw[0] == '0') return error.InvalidInterval;
    for (raw) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidInterval;
    return std.fmt.parseInt(i64, raw, 10) catch error.InvalidInterval;
}
fn paneArg(argv: []const S, index: usize, default: S) S {
    return if (index < argv.len and argv[index].len > 0) argv[index] else default;
}
const Poll = struct {
    io: std.Io,
    a: std.mem.Allocator,
    env: *const std.process.Environ.Map,
    watcher: S,
    worker: S,
    log_path: S,
    fn run(p: Poll, argv: []const S) !?S {
        const out = try u.process.runReport(p.a, p.io, .{ .spawn = .{ .argv = argv, .environ_map = p.env, .search_path = true, .cancellation = u.cancellation() } });
        defer out.deinit(p.a);
        if (!out.success()) return null;
        return try p.a.dupe(u8, out.stdout);
    }
    fn command(p: Poll, pane: S) !?S {
        _ = try p.run(&.{ "tmux", "display-message", "-p", "-t", pane, "#{pane_id}" }) orelse return null;
        const cmd = try p.run(&.{ "tmux", "display-message", "-p", "-t", pane, "#{pane_current_command}" }) orelse return null;
        return u.trim(cmd);
    }
    fn paneBusy(p: Poll, pane: S) !bool {
        const content = try p.run(&.{ "tmux", "capture-pane", "-t", pane, "-p", "-S", "-30" }) orelse return false;
        return state.busyPane(content);
    }
    fn ready(p: Poll) !bool {
        const cmd = try p.command(p.watcher) orelse return false;
        return state.agent(cmd) and !try p.paneBusy(p.watcher);
    }
    fn workerState(p: Poll) !state.Worker {
        const cmd = try p.command(p.worker) orelse return .unavailable;
        if (!state.agent(cmd)) return .unavailable;
        if (try p.paneBusy(p.worker)) return .busy;
        const root = try p.run(&.{ "tmux", "display-message", "-p", "-t", p.worker, "#{pane_pid}" }) orelse return .idle;
        const pid = std.fmt.parseInt(i32, u.trim(root), 10) catch return .idle;
        const listing = try p.run(&.{ "ps", "-e", "-o", "pid=,ppid=,stat=,comm=" }) orelse return .idle;
        return if (try state.activeJob(p.a, listing, pid)) .busy else .idle;
    }
    fn loadBuffer(p: Poll, message: S) !void {
        var loader = try u.process.Child.spawn(p.a, p.io, .{ .argv = &.{ "tmux", "load-buffer", "-b", buffer, "-" }, .environ_map = p.env, .search_path = true, .stdin = .pipe, .cancellation = u.cancellation() });
        defer loader.deinit();
        try loader.stdin.?.writeStreamingAll(p.io, message);
        loader.closeStdin();
        _ = try loader.waitUntil(.{ .nanoseconds = std.math.maxInt(i96) }, u.cancellation());
    }
    fn paste(p: Poll, message: S) !void {
        // The tmux interface makes one delivery attempt once the pane is ready.
        p.loadBuffer(message) catch {};
        _ = try p.run(&.{ "tmux", "paste-buffer", "-t", p.watcher, "-b", buffer, "-p", "-d" });
        _ = try p.run(&.{ "tmux", "send-keys", "-t", p.watcher, "Enter" });
    }
    fn log(p: Poll, comptime format: S, args: anytype) !void {
        // Keep the existing local-time format, including the user's timezone.
        const date = try std.process.run(p.a, p.io, .{ .argv = &.{ "date", "+%Y-%m-%d %H:%M:%S" }, .environ_map = p.env });
        defer p.a.free(date.stdout);
        defer p.a.free(date.stderr);
        if (!date.term.success()) return error.DateFailed;
        const file = try stateFile(p.log_path, true);
        defer file.close(p.io);
        try file.writeStreamingAll(p.io, try std.fmt.allocPrint(p.a, "{s} " ++ format ++ "\n", .{u.trim(date.stdout)} ++ args));
    }
};
fn stateFile(path: S, append: bool) !std.Io.File {
    return .{ .handle = try std.posix.openat(std.posix.AT.FDCWD, path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true, .NOFOLLOW = true, .APPEND = append, .NONBLOCK = true }, 0o600), .flags = .{ .nonblocking = true } };
}
fn pause(io: std.Io, seconds: i64) !void {
    const deadline = std.Io.Clock.awake.now(io).addDuration(.fromSeconds(seconds));
    while (!u.cancellation().isRequested()) {
        const left = deadline.nanoseconds - std.Io.Clock.awake.now(io).nanoseconds;
        if (left <= 0) break;
        try std.Io.sleep(io, .fromNanoseconds(@min(left, 250 * std.time.ns_per_ms)), .awake);
    }
}
pub fn watch(init: std.process.Init, paths: Paths) !void {
    const alloc = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(alloc);
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const p = Poll{ .a = arena.allocator(), .io = init.io, .env = init.environ_map, .log_path = paths.log, .watcher = paneArg(argv, 1, "worker:2.0"), .worker = paneArg(argv, 2, "worker:0.0") };
    const reviewer = paneArg(argv, 3, "worker:1.0");
    var intervals: [4]i64 = undefined;
    for ([_]S{ "WATCHER_POLL_SECONDS", "WORKER_STOP_CONFIRM_SECONDS", "WATCHER_REMINDER_SECONDS", "WATCHER_HEARTBEAT_SECONDS" }, [_]S{ "POLL_SECONDS", "STOP_CONFIRM_SECONDS", "REMINDER_SECONDS", "HEARTBEAT_SECONDS" }, [_]i64{ 15, 45, 900, 300 }, &intervals) |key, label, default, *value| {
        value.* = interval(p.env, key, default) catch {
            std.debug.print("{s} must be a positive integer, got {s}\n", .{ label, p.env.get(key).? });
            std.process.exit(2);
        };
    }
    const pid = try stateFile(paths.pid, false);
    defer pid.close(init.io);
    if ((try pid.stat(init.io)).kind != .file) return error.InvalidPidFile;
    if (!try pid.tryLock(init.io, .exclusive)) return error.AlreadyRunning;
    var buf: [64]u8 = undefined;
    const old = std.fmt.parseInt(i32, u.trim(buf[0..try pid.readPositionalAll(init.io, &buf, 0)]), 10) catch 0;
    if (old > 0 and std.os.linux.kill(old, @fromBackingInt(@intCast(0))) == 0) return error.AlreadyRunning;
    try pid.setLength(init.io, 0);
    try pid.writePositionalAll(init.io, try std.fmt.allocPrint(alloc, "{d}\n", .{std.os.linux.getpid()}), 0);
    defer cwd.deleteFile(init.io, paths.pid) catch {};
    u.installSignals();
    defer p.log("stopped", .{}) catch {};
    try p.log("started watcher={s} worker={s} reviewer={s} stop_confirm={d}s reminder={d}s heartbeat={d}s", .{ p.watcher, p.worker, reviewer, intervals[1], intervals[2], intervals[3] });
    while (!u.cancellation().isRequested()) {
        _ = arena.reset(.retain_capacity);
        if (try p.ready()) {
            try p.paste(initial);
            break;
        }
        try pause(p.io, intervals[0]);
    }
    if (u.cancellation().isRequested()) return;
    try p.log("sent general initial directive to {s}", .{p.watcher});
    var clock = state.Clock{ .confirm = intervals[1], .reminder = intervals[2] };
    var heartbeat = std.Io.Clock.awake.now(p.io).toSeconds();
    while (!u.cancellation().isRequested()) {
        try pause(p.io, intervals[0]);
        if (u.cancellation().isRequested()) break;
        _ = arena.reset(.retain_capacity);
        const now = std.Io.Clock.awake.now(p.io).toSeconds();
        if (now - heartbeat >= intervals[3]) {
            try p.log("heartbeat worker_state={s}", .{@tagName(clock.state)});
            heartbeat = now;
        }
        const previous = clock.state;
        const notice = clock.observe(try p.workerState(), now);
        if (previous != clock.state) switch (clock.state) {
            .unavailable => try p.log("Worker agent unavailable; waiting", .{}),
            .busy => try p.log("Worker is active", .{}),
            .idle_candidate => try p.log("Worker appears idle; confirming for {d}s", .{clock.confirm}),
            .stopped_pending => try p.log("Worker stop confirmed; notification pending", .{}),
            else => {},
        };
        if (notice) |n| {
            if (!try p.ready()) {
                clock.deferred(n, now, intervals[0]);
                try p.log("Watcher unavailable or busy; notification deferred", .{});
                continue;
            }
            try p.paste(if (n == .stopped) stopped else reminder);
            clock.sent(now);
            if (n == .stopped) try p.log("notified {s} that the Worker stopped", .{p.watcher}) else try p.log("reminded {s} that the Worker remains stopped", .{p.watcher});
        }
    }
}
pub fn main(init: std.process.Init) !void {
    watch(init, .{}) catch |err| {
        if (err == error.AlreadyRunning) {
            std.debug.print("Watcher loop is already running\n", .{});
            std.process.exit(1);
        }
        return err;
    };
}
test {
    _ = @import("watcher/state.zig");
}

test "intervals accept positive decimal seconds" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(15, try interval(&env, "POLL", 15));
    try env.put("POLL", "");
    try std.testing.expectEqual(15, try interval(&env, "POLL", 15));
    try std.testing.expectEqualStrings("default", paneArg(&.{"cmd"}, 1, "default"));
    try std.testing.expectEqualStrings("default", paneArg(&.{ "cmd", "" }, 1, "default"));
    try std.testing.expectEqualStrings("pane", paneArg(&.{ "cmd", "pane" }, 1, "default"));
    for ([_]S{ "0", "01", "-1", "1.5", "9223372036854775808" }) |bad| {
        try env.put("POLL", bad);
        try std.testing.expectError(error.InvalidInterval, interval(&env, "POLL", 15));
    }
    try env.put("POLL", "12");
    try std.testing.expectEqual(12, try interval(&env, "POLL", 15));
}
