const std = @import("std");
const S = []const u8;
pub const Worker = enum { unavailable, busy, idle };
pub const State = enum { unknown, unavailable, busy, idle_candidate, stopped_pending, stopped_notified };
pub const Notice = enum { stopped, reminder };
pub const Clock = struct {
    state: State = .unknown,
    idle_since: i64 = 0,
    next_reminder: i64 = 0,
    confirm: i64,
    reminder: i64,
    pub fn observe(self: *Clock, worker: Worker, now: i64) ?Notice {
        if (worker == .unavailable or worker == .busy) {
            self.state = if (worker == .unavailable) .unavailable else .busy;
            self.next_reminder = 0;
            return null;
        }
        switch (self.state) {
            .unknown, .unavailable, .busy => {
                self.state = .idle_candidate;
                self.idle_since = now;
                return null;
            },
            .idle_candidate => {
                if (now - self.idle_since < self.confirm) return null;
                self.state = .stopped_pending;
            },
            .stopped_pending => {},
            .stopped_notified => return if (now >= self.next_reminder) .reminder else null,
        }
        return .stopped;
    }
    pub fn deferred(self: *Clock, notice: Notice, now: i64, poll: i64) void {
        if (notice == .reminder) self.next_reminder = now +| poll;
    }
    pub fn sent(self: *Clock, now: i64) void {
        self.state = .stopped_notified;
        self.next_reminder = now +| self.reminder;
    }
};
pub fn busyPane(bytes: S) bool {
    const rows = if (std.mem.endsWith(u8, bytes, "\n")) bytes[0 .. bytes.len - 1] else bytes;
    var lines = std.mem.splitBackwardsScalar(u8, rows, '\n');
    for (0..20) |_| {
        const line = lines.next() orelse return false;
        for ([_]S{ "Working (", "esc to interrupt", "Running command", "Waiting for", "Script running with cell ID" }) |mark|
            if (std.mem.indexOf(u8, line, mark) != null) return true;
    }
    return false;
}
pub fn agent(command: S) bool {
    for ([_]S{ "", "bash", "dash", "fish", "sh", "zsh" }) |name| if (std.mem.eql(u8, command, name)) return false;
    return true;
}
pub fn activeJob(a: std.mem.Allocator, table: S, root: i32) !bool {
    const Row = struct { pid: i32, ppid: i32, active: bool };
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(a);
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const pid = try std.fmt.parseInt(i32, fields.next() orelse return error.InvalidProcessRow, 10);
        const ppid = try std.fmt.parseInt(i32, fields.next() orelse return error.InvalidProcessRow, 10);
        const status = fields.next() orelse return error.InvalidProcessRow;
        const name = fields.rest();
        const helper = for ([_]S{ "node", "codex", "codex-code-mode" }) |ignore| {
            if (std.mem.eql(u8, name, ignore)) break true;
        } else false;
        try rows.append(a, .{ .pid = pid, .ppid = ppid, .active = status[0] != 'Z' and !helper });
    }
    var descendants = std.AutoHashMap(i32, void).init(a);
    defer descendants.deinit();
    try descendants.put(root, {});
    while (true) {
        const previous = descendants.count();
        for (rows.items) |row| {
            if (!descendants.contains(row.ppid) or descendants.contains(row.pid)) continue;
            if (row.active) return true;
            try descendants.put(row.pid, {});
        }
        if (descendants.count() == previous) return false;
    }
}
test "defer notification until sustained idle, retry failed delivery, remind, and reset" {
    var state = Clock{ .confirm = 45, .reminder = 900 };
    try std.testing.expectEqual(null, state.observe(.idle, 10));
    try std.testing.expectEqual(null, state.observe(.idle, 54));
    try std.testing.expectEqual(Notice.stopped, state.observe(.idle, 55).?);
    state.deferred(.stopped, 55, 15);
    try std.testing.expectEqual(Notice.stopped, state.observe(.idle, 56).?);
    try std.testing.expectEqual(Notice.stopped, state.observe(.idle, 70).?);
    state.sent(70);
    try std.testing.expectEqual(null, state.observe(.idle, 969));
    try std.testing.expectEqual(Notice.reminder, state.observe(.idle, 970).?);
    state.deferred(.reminder, 970, 15);
    try std.testing.expectEqual(null, state.observe(.idle, 984));
    try std.testing.expectEqual(Notice.reminder, state.observe(.idle, 985).?);
    state.sent(985);
    try std.testing.expectEqual(null, state.observe(.idle, 1000));
    try std.testing.expectEqual(Notice.reminder, state.observe(.idle, 1885).?);
    try std.testing.expectEqual(null, state.observe(.busy, 1886));
    try std.testing.expectEqual(null, state.observe(.idle, 1900));
    try std.testing.expectEqual(null, state.observe(.unavailable, 1910));
    try std.testing.expectEqual(null, state.observe(.idle, 1935));
    try std.testing.expectEqual(Notice.stopped, state.observe(.idle, 1980).?);
}
test "last twenty pane rows and actual descendants" {
    try std.testing.expect(!agent("bash") and agent("codex"));
    var pane = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer pane.deinit();
    try pane.writer.writeAll("Working (1)\n");
    try pane.writer.splatBytesAll("idle\n", 19);
    try std.testing.expect(busyPane(pane.written()));
    try pane.writer.writeAll("idle\n");
    try std.testing.expect(!busyPane(pane.written()));
    try pane.writer.writeAll("Waiting for child\n");
    try pane.writer.splatByteAll('\n', 20);
    try std.testing.expect(!busyPane(pane.written()));
    const idle = "24 22 Z cc\n12 1 Ss sh\n22 12 S node\n23 22 S codex-code-mode\n42 1 R zig\n";
    try std.testing.expect(!try activeJob(std.testing.allocator, idle, 12));
    try std.testing.expect(try activeJob(std.testing.allocator, "25 23 R zig\n" ++ idle, 12));
}
