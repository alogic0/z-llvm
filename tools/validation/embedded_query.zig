//! Evaluate a captured named policy. Each evaluation retains its actual output,
//! diagnostic and library status in the caller's private evidence directory.
const std = @import("std");
const rec = @import("future_records.zig");
pub const query = @import("../vendor/query/src/root.zig");
pub const line_limit = 1024 * 1024;

pub const Input = struct {
    bytes: []const u8,
    filename: []const u8,
    ndjson: bool = false,
};

fn feed(stream: *query.Stream, input: Input, diagnostic: *query.Diagnostic, errors: *std.Io.Writer) !void {
    if (!stream.needsInput()) return;
    var lines = std.mem.splitScalar(u8, input.bytes, '\n');
    var number: usize = 0;
    while (stream.needsInput()) {
        const record = if (input.ndjson) lines.next() orelse break else input.bytes;
        number += 1;
        if (input.ndjson) {
            if (record.len > line_limit) {
                try errors.print("{s}:{d}: NDJSON record exceeds 1 MiB\n", .{ input.filename, number });
                return error.RecordTooLong;
            }
            if (std.mem.trim(u8, record, " \t\r").len == 0) continue;
        }
        _ = stream.feedNamed(record, input.filename) catch |err| {
            if (err != error.AssertionFailed) {
                try errors.print("{s}:{d}: {s}\n", .{ input.filename, number + diagnostic.input_line - 1, @errorName(err) });
                if (diagnostic.input_offset != null) try diagnostic.writeInput(record, errors);
            }
            return err;
        };
        if (!input.ndjson) break;
    }
}

fn evaluate(a: std.mem.Allocator, program: *const query.Program, input: Input, predicate: bool, output: *std.Io.Writer, errors: *std.Io.Writer, diagnostic: *query.Diagnostic) !u8 {
    var stream = try program.start(a, output, diagnostic, .{});
    defer stream.deinit();
    try feed(&stream, input, diagnostic, errors);
    try stream.finish();
    return if (predicate) stream.predicateStatus() else 0;
}

pub fn run(r: *rec.Records, name: []const u8, rule: []const u8, bindings: []const query.Binding, input: Input, predicate: bool) ![]const u8 {
    return runPolicy(r, name, rule, bindings, null, input, predicate);
}

pub fn runProgram(r: *rec.Records, name: []const u8, program: *const query.Program, input: Input, predicate: bool) ![]const u8 {
    return runPolicy(r, name, program.source, &.{}, program, input, predicate);
}

fn runPolicy(r: *rec.Records, name: []const u8, rule: []const u8, bindings: []const query.Binding, compiled: ?*const query.Program, input: Input, predicate: bool) ![]const u8 {
    const c = r.c;
    r.sequence += 1;
    const stem = try c.fmt("{s}/query-{d}", .{ r.work, r.sequence });
    const snapshot = try c.fmt("{s}-policy.jqz", .{stem});
    try rec.u.files.writeAtomic(c.io, .{ .path = snapshot, .replace = false }, &.{rule});
    const stdout = try c.fmt("{s}.stdout", .{stem});
    const stderr = try c.fmt("{s}.stderr", .{stem});
    const out = try c.createLog(stdout, true);
    defer out.close(c.io);
    const err_file = try c.createLog(stderr, true);
    defer err_file.close(c.io);
    var out_buf: [8192]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    var output = out.writer(c.io, &out_buf);
    var errors = err_file.writer(c.io, &err_buf);
    var diagnostic: query.Diagnostic = .{};
    // The drain loop reuses one immutable program. Each chunk gets a new stream.
    var owned: ?query.Program = null;
    defer if (owned) |*p| p.deinit();
    const result: anyerror!u8 = result: {
        const p = compiled orelse compile: {
            owned = query.Program.compileWithBindings(c.gpa, rule, bindings, &diagnostic) catch |err| break :result err;
            break :compile &owned.?;
        };
        break :result evaluate(c.gpa, p, input, predicate, &output.interface, &errors.interface, &diagnostic);
    };
    const code = result catch |err| code: {
        if (err == error.AssertionFailed) {
            try diagnostic.assertion.?.write(&errors.interface);
            break :code @as(u8, 1);
        }
        if (err == error.InvalidQuery or err == error.EvaluationFailed) {
            try diagnostic.writeNamed(rule, name, &errors.interface);
        } else {
            try errors.interface.print("{s}: {s} {s}\n", .{ name, @errorName(err), diagnostic.message });
        }
        if (diagnostic.budget != null) try diagnostic.writeBudget(&errors.interface);
        break :code @as(u8, 2);
    };
    try output.interface.flush();
    try errors.interface.flush();
    try c.writeJson(try c.fmt("{s}.json", .{stem}), .{
        .engine = "query",
        .version = query.version,
        .policy = name,
        .snapshot = snapshot,
        .policy_sha256 = try rec.u.digestBytes(c.a, rule),
        .input = input.filename,
        .input_bytes = input.bytes.len,
        .input_sha256 = try rec.u.digestBytes(c.a, input.bytes),
        .ndjson = input.ndjson,
        .predicate = predicate,
        .status = code,
    });
    if (code != 0) return c.fail("policy failed ({d}): {s}, see {s}", .{ code, name, stderr });
    return c.read(stdout);
}
