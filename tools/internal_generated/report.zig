//! Ordered NDJSON events shared by the seed runner and nightly collector.
//! A missing end event is an interrupted run, never a success.
const std = @import("std");
const S = []const u8;

pub const Range = struct { seed: u32, count: u32 };
pub const Seed = struct { seed: u32, family: S };
pub const Status = enum { passed, failed };
pub const Result = struct {
    seed: u32,
    family: S,
    status: Status,
    stage: S,
    ir_sha256: ?S,
    diagnostic: ?S,
};
pub const Summary = struct { seed: u32, count: u32, status: Status };
pub const Event = union(enum) {
    run_start: Range,
    seed_start: Seed,
    seed_end: Result,
    run_end: Summary,
};

pub const Journal = struct {
    io: std.Io,
    file: std.Io.File,

    pub fn create(io: std.Io, path: S) !Journal {
        return .{ .io = io, .file = try std.Io.Dir.cwd().createFile(io, path, .{ .exclusive = true }) };
    }

    pub fn close(self: Journal) void {
        self.file.close(self.io);
    }

    pub fn record(self: Journal, event: Event) !void {
        var buffer: [512]u8 = undefined;
        var writer = self.file.writerStreaming(self.io, &buffer);
        try std.json.Stringify.value(event, .{}, &writer.interface);
        try writer.interface.writeByte('\n');
        try writer.interface.flush();
    }
};
