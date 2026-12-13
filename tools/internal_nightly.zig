//! Plan and validate disjoint runs of the independent integer generator.
//! The requested ranges come from the scheduler, never from a result file.
const std = @import("std");
const report = @import("internal_generated/report.zig");
const Program = @import("internal_generated/program.zig").Program;
const S = []const u8;
const Allocator = std.mem.Allocator;
const eq = std.mem.eql;
const nightly_count = 2048;
const max_count = 256;

fn range(day: u32, count: u32, index: u32) !report.Range {
    if (count < 8 or count > max_count or nightly_count % count != 0 or index >= nightly_count / count)
        return error.InvalidRange;
    return .{ .seed = 0x5eed1234 +% (day *% nightly_count) +% (index * count), .count = count };
}

const Stats = struct {
    digests: std.StringHashMapUnmanaged(u32) = .empty,
    families: std.EnumArray(@import("internal_generated/program.zig").Family, u32) = .initFill(0),
    total: u32 = 0,

    fn add(self: *Stats, a: Allocator, row: report.Result) !void {
        const digest = row.ir_sha256 orelse return error.MissingDigest;
        if (digest.len != 64 or std.mem.indexOfNone(u8, digest, "0123456789abcdef") != null) return error.InvalidDigest;
        const entry = try self.digests.getOrPut(a, digest);
        if (!entry.found_existing) entry.value_ptr.* = row.seed;
        self.families.getPtr(Program.generate(row.seed).family).* += 1;
        self.total += 1;
    }
};

const Reader = struct {
    a: Allocator,
    lines: std.mem.SplitIterator(u8, .scalar),

    fn next(r: *Reader) !report.Event {
        const line = r.lines.next() orelse return error.Interrupted;
        if (line.len == 0) return error.Interrupted;
        return std.json.parseFromSliceLeaky(report.Event, r.a, line, .{});
    }
};

/// One start/end pair per assigned seed, in generator order, followed by
/// successful completion of the fixtures, reduction and replay controls.
fn verify(a: Allocator, text: S, want: report.Range, stats: *Stats) !void {
    if (want.count == 0 or want.count > max_count) return error.InvalidCount;
    var r = Reader{ .a = a, .lines = std.mem.splitScalar(u8, text, '\n') };
    const first = try r.next();
    if (first != .run_start or !std.meta.eql(first.run_start, want)) return error.WrongRange;
    var started: u32 = 0;
    var finished: u32 = 0;
    errdefer if (!@import("builtin").is_test) std.debug.print("range seed={} finished={} unfinished={} never_started={}\n", .{
        want.seed, finished, started - finished, want.count - started,
    });
    for (0..want.count) |i| {
        const seed = want.seed +% @as(u32, @intCast(i));
        const family = @tagName(Program.generate(seed).family);
        const begin = try r.next();
        if (begin != .seed_start or begin.seed_start.seed != seed or !eq(u8, begin.seed_start.family, family)) return error.WrongSeedStart;
        started += 1;
        const end = try r.next();
        if (end != .seed_end or end.seed_end.seed != seed or !eq(u8, end.seed_end.family, family)) return error.WrongSeedEnd;
        const row = end.seed_end;
        finished += 1;
        if (row.status != .passed) {
            if (!@import("builtin").is_test) std.debug.print("failure seed={} stage={s} diagnostic={s}\n", .{ seed, row.stage, row.diagnostic orelse "missing" });
            return error.FailedSeed;
        }
        if (row.diagnostic != null or !eq(u8, row.stage, "optimized_execution")) return error.IncompleteExecution;
        try stats.add(a, row);
    }
    const last = try r.next();
    if (last != .run_end or last.run_end.seed != want.seed or last.run_end.count != want.count or last.run_end.status != .passed) return error.IncompleteRun;
    if ((r.lines.next() orelse return error.Interrupted).len != 0 or r.lines.next() != null) return error.ExtraRows;
}

fn checkFile(init: std.process.Init, file: S, want: report.Range, stats: *Stats) !void {
    errdefer std.debug.print("invalid report {s}, replay zig build test-generated-internal -- --seed {d} --count {d}\n", .{ file, want.seed, want.count });
    const a = init.arena.allocator();
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, file, a, .limited(1024 * 1024));
    try verify(a, text, want, stats);
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 4) return error.ExpectedCommandSeedAndCount;
    const value = try std.fmt.parseInt(u32, args[2], 0);
    const count = try std.fmt.parseInt(u32, args[3], 10);
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    var stats = Stats{};
    if (eq(u8, args[1], "one") and args.len == 5) {
        try checkFile(init, args[4], .{ .seed = value, .count = count }, &stats);
    } else {
        _ = try range(value, count, 0);
        const runs = nightly_count / count;
        if (eq(u8, args[1], "matrix") and args.len == 4) {
            const Row = struct { index: u32, seed: u32, count: u32 };
            const rows = try a.alloc(Row, runs);
            for (rows, 0..) |*row, i| {
                const index: u32 = @intCast(i);
                const job = try range(value, count, index);
                row.* = .{ .index = index, .seed = job.seed, .count = job.count };
            }
            try std.json.Stringify.value(.{ .include = rows }, .{}, out);
            try out.writeByte('\n');
            return out.flush();
        }
        if (!eq(u8, args[1], "check")) return error.InvalidCommand;
        const paths = args[4..];
        if (paths.len != runs) return error.IncompleteNight;
        var seen: [nightly_count / 8]bool = @splat(false);
        for (paths) |path| {
            const name = std.fs.path.basename(path);
            const suffix = ".ndjson";
            if (!std.mem.endsWith(u8, name, suffix)) return error.UnexpectedReport;
            const index = try std.fmt.parseInt(u32, name[0 .. name.len - suffix.len], 10);
            const want = try range(value, count, index);
            if (seen[index]) return error.DuplicateRun;
            seen[index] = true;
            try checkFile(init, path, want, &stats);
        }
        if (stats.total != nightly_count) return error.IncompleteNight;
    }
    try out.print("generated-coverage seeds={} distinct_ir={} repeated_programs={} failures=0", .{ stats.total, stats.digests.count(), stats.total - stats.digests.count() });
    var families = stats.families.iterator();
    while (families.next()) |item| if (item.value.* != 0) {
        try out.print(" {s}={d}", .{ @tagName(item.key), item.value.* });
    };
    try out.writeByte('\n');
    try out.flush();
}

test "rotating ranges partition the same night at either job size and wrap modulo 2^32" {
    const day = (std.math.maxInt(u32) - 0x5eed1234) / nightly_count;
    const start = try range(day, 256, 0);
    try std.testing.expect(start.seed +% nightly_count < start.seed);
    for ([_]u32{ 8, 128, 256 }) |size| {
        var expected = start.seed;
        for (0..nightly_count / size) |i| {
            const job = try range(day, size, @intCast(i));
            try std.testing.expectEqual(expected, job.seed);
            expected +%= size;
        }
        try std.testing.expectEqual((try range(day + 1, size, 0)).seed, expected);
    }
    try std.testing.expectError(error.InvalidRange, range(0, 0, 0));
    try std.testing.expectError(error.InvalidRange, range(0, 255, 0));
    try std.testing.expectError(error.InvalidRange, range(0, 512, 0));
    try std.testing.expectError(error.InvalidRange, range(0, 256, 8));
}

test "a completed range needs each generated seed including zero, irrespective of retained cases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = report.Range{ .seed = 4294967295, .count = 2 };
    const header = "{\"run_start\":{\"seed\":4294967295,\"count\":2}}\n";
    const tail = "{\"run_end\":{\"seed\":4294967295,\"count\":2,\"status\":\"passed\"}}\n";
    const digest = "0000000000000000000000000000000000000000000000000000000000000000";
    var rows: [2]S = undefined;
    for ([_]u32{ 4294967295, 0 }, &rows) |seed, *row| {
        const family = @tagName(Program.generate(seed).family);
        const begin = report.Event{ .seed_start = .{ .seed = seed, .family = family } };
        const end = report.Event{ .seed_end = .{ .seed = seed, .family = family, .status = .passed, .stage = "optimized_execution", .ir_sha256 = digest, .diagnostic = null } };
        row.* = try std.mem.concat(a, u8, &.{ try std.json.Stringify.valueAlloc(a, begin, .{}), "\n", try std.json.Stringify.valueAlloc(a, end, .{}), "\n" });
    }
    var stats = Stats{};
    const good = try std.mem.concat(a, u8, &.{ header, rows[0], rows[1], tail });
    try verify(a, good, want, &stats);
    try std.testing.expectEqual(2, stats.total);
    try std.testing.expectEqual(1, stats.digests.count());
    try std.testing.expectError(error.Interrupted, verify(a, header, want, &stats));
    try std.testing.expectError(error.Interrupted, verify(a, good[0 .. good.len - tail.len], want, &stats));
    try std.testing.expectError(error.WrongSeedStart, verify(a, try std.mem.concat(a, u8, &.{ header, rows[0], rows[0], tail }), want, &stats));
    const historical = "{\"seed_start\":{\"seed\":0,\"family\":\"alias\"}}\n{\"seed_start\":{\"seed\":0,\"family\":\"sext\"}}\n";
    try std.testing.expectError(error.WrongSeedStart, verify(a, try std.mem.concat(a, u8, &.{ header, rows[0], historical, tail }), want, &stats));
    try std.testing.expectError(error.WrongSeedStart, verify(a, try std.mem.concat(a, u8, &.{ header, rows[0], tail }), want, &stats));
    try std.testing.expectError(error.FailedSeed, verify(a, try std.mem.replaceOwned(u8, a, good, "passed", "failed"), want, &stats));
    try std.testing.expectError(error.IncompleteExecution, verify(a, try std.mem.replaceOwned(u8, a, good, "optimized_execution", "execution"), want, &stats));
    try std.testing.expectError(error.ExtraRows, verify(a, try std.mem.concat(a, u8, &.{ good, tail }), want, &stats));
}
