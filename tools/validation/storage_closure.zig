//! Read-only validation of a stage's recorded final collection.
const std = @import("std");
const audit = @import("../vendor/file_audit/src/root.zig");
const json = @import("../vendor/test_support/src/json.zig");
const policy = @import("../storage_cleanup/policy.zig");
const Value = json.Value;
const Allocator = std.mem.Allocator;
const Io = std.Io;

fn finalTransaction(storage: Value) !Value {
    if (!json.eql(try json.field(storage, "comparison_consumers_closed"), .{ .bool = true }) or
        !json.is(try json.field(storage, "lifetime"), "validation") or
        !json.is(try json.field(storage, "state"), "disposable") or
        (try json.field(try json.field(storage, "physical"), "present")) != .bool)
        return error.StorageNotClosed;

    var result: ?Value = null;
    for (try json.arr(storage, "transactions")) |tx| {
        if (!json.is(try json.field(tx, "phase"), "after_all_consumers")) continue;
        if (result != null) return error.DuplicateFinalTransaction;
        result = tx;
    }
    return result orelse error.MissingFinalTransaction;
}

const CheckedFile = struct {
    parent: Io.Dir,
    name: []const u8,
    metadata: audit.Metadata,

    fn open(a: Allocator, io: Io, path: []const u8, identity: Value) !CheckedFile {
        const bytes = try json.integer(try json.field(identity, "bytes"));
        const digest = try json.str(identity, "sha256");
        if (bytes < 0 or !policy.hash(digest)) return error.InvalidFileIdentity;
        const parent = try audit.metadata.openRoot(io, std.fs.path.dirname(path) orelse return error.InvalidFilePath);
        errdefer parent.close(io);
        const name = std.fs.path.basename(path);
        const metadata = try audit.metadata.child(a, parent, name);
        if (metadata.kind != .file) return error.NotRegularFile;
        if (metadata.size != @as(u64, @intCast(bytes))) return error.FileSizeMismatch;
        const actual = try audit.metadata.hashFile(a, io, parent, name, metadata);
        if (!std.mem.eql(u8, &std.fmt.bytesToHex(actual, .lower), digest)) return error.FileHashMismatch;
        return .{ .parent = parent, .name = name, .metadata = metadata };
    }
};

fn marker(a: Allocator, io: Io, dir: Io.Dir, name: []const u8) ![]const u8 {
    const entry = try audit.metadata.child(a, dir, name);
    return std.mem.trimEnd(u8, try audit.metadata.readFile(a, io, dir, name, entry, Io.Dir.max_path_bytes + 1), "\n");
}

/// Returns the exact verified storage JSON. The caller owns the bytes and may
/// pass this snapshot to its receipt writer. Report paths are project-relative.
pub fn verify(allocator: Allocator, io: Io, project_root: []const u8, record_path: []const u8, owner_path: []const u8) ![]u8 {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, record_path, allocator, .unlimited);
    errdefer allocator.free(bytes);
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    const storage = (try json.parse(a, bytes)).value;
    const tx = try finalTransaction(storage);
    const exit = try json.integer(try json.field(storage, "final_collector_exit"));
    const status = try json.field(tx, "status");
    if (exit == 0) {
        if (!json.is(status, "complete")) return error.CollectorStatusMismatch;
    } else if (exit < 0 or !json.is(status, "failed") or
        !json.eql(try json.field(tx, "current_integrity_verified"), .{ .bool = false }) or
        try json.integer(try json.field(tx, "removed")) != 0 or
        try json.integer(try json.field(tx, "reclaimed_allocated_file_bytes")) != 0)
        return error.InvalidIntegrityDeferral;

    const owner = try Io.Dir.cwd().openDir(io, owner_path, .{ .follow_symlinks = false });
    defer owner.close(io);
    if (!std.mem.eql(u8, try marker(a, io, owner, "terminal.exit"), try std.fmt.allocPrint(a, "{d}", .{exit})))
        return error.TerminalExitMismatch;
    const identity = try json.field(tx, "file");
    const relative = try json.str(identity, "path");
    if (!policy.relative(relative)) return error.InvalidReportPath;
    if (!std.mem.eql(u8, relative, try marker(a, io, owner, "collection.path"))) return error.CollectionPathMismatch;

    const root = try Io.Dir.cwd().realPathFileAlloc(io, project_root, a);
    const path = try std.fs.path.join(a, &.{ root, relative });
    const report = CheckedFile.open(a, io, path, identity) catch |err| switch (err) {
        error.FileNotFound => return error.TerminalReportNotFound,
        else => return err,
    };
    defer report.parent.close(io);
    // Reuse the exact metadata from hashFile. readFile checks the same named
    // entry and descriptor before and after reading the fields we compare.
    const contents = try audit.metadata.readFile(a, io, report.parent, report.name, report.metadata, @intCast(report.metadata.size));
    const native = (try json.parse(a, contents)).value;
    for ([_][]const u8{ "mode", "status", "current_integrity_verified", "removed", "reclaimed_allocated_file_bytes" }) |key| {
        if (!json.eql(try json.field(tx, key), try json.field(native, key))) return error.ReportFieldMismatch;
    }

    const log_identity = try json.field(storage, "final_log");
    const recorded_log = try json.str(log_identity, "path");
    if (!std.fs.path.isAbsolute(recorded_log) and !policy.relative(recorded_log)) return error.InvalidLogPath;
    const log_path = if (std.fs.path.isAbsolute(recorded_log)) recorded_log else try std.fs.path.join(a, &.{ root, recorded_log });
    if (exit > 0 and try json.integer(try json.field(log_identity, "bytes")) <= 0) return error.UndocumentedDeferral;
    const log = try CheckedFile.open(a, io, log_path, log_identity);
    log.parent.close(io);
    return bytes;
}
