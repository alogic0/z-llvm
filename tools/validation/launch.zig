//! Public run-validation command policy, after the shell's compiler bootstrap.
const std = @import("std");
const u = @import("common.zig");
const storage = @import("storage_lifecycle.zig");
const S = []const u8;

pub fn validLabel(label: S) bool {
    if (label.len == 0) return false;
    for (label) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return false;
    return true;
}

pub fn checkedArgs(c: *u.Context, source: S, supplied: []const S) ![]const S {
    const retained = supplied.len > 0 and std.mem.eql(u8, supplied[0], "--retain-products");
    const args = if (retained) supplied[1..] else supplied;
    if (args.len < 4 or !std.mem.eql(u8, args[0], "--output-root")) {
        return c.fail("usage: tools/run-validation [--project-root DIR] [--storage-root DIR] [--retain-products] --output-root DIR LABEL TOOL [ARG...]\n       tools/run-validation [OPTIONS] --output-root DIR LABEL --command COMMAND [ARG...]", .{});
    }
    const owner = (try storage.projectRoot(c)) orelse return error.InvalidStorageOwner;
    const requested = if (std.fs.path.isAbsolute(args[1])) args[1] else try std.fs.path.join(c.a, &.{ owner, args[1] });
    // realpath -m also follows dangling links and resolves ".." after symlinks.
    const canonical = try c.capture(&.{ "realpath", "-mz", "--", requested });
    const output = try c.ownedPath(std.mem.trimEnd(u8, canonical, "\x00"));
    if (!validLabel(args[2])) return c.fail("managed output must be under {s}/local-state/validations/SUITE/BATCH/RUN; got {s}", .{ owner, output });
    var result: std.ArrayList(S) = .empty;
    if (retained) try result.append(c.a, "--retain-products");
    try result.appendSlice(c.a, &.{ "--output-root", output, args[2], "--" });
    const tool = args[3];
    if (std.mem.eql(u8, tool, "--command")) {
        if (args.len == 4) return c.fail("--command requires a command", .{});
    } else {
        for (tool) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return c.fail("unknown validation tool: {s}", .{tool});
        const module = try c.fmt("{s}/tools/{s}.zig", .{ source, tool });
        const stat = std.Io.Dir.cwd().statFile(c.io, module, .{}) catch return c.fail("unknown validation tool: {s}", .{tool});
        if (tool.len == 0 or stat.kind != .file) return c.fail("unknown validation tool: {s}", .{tool});
        const zig = c.env.get("ZIG") orelse "";
        try result.appendSlice(c.a, &.{ if (zig.len == 0) "zig" else zig, "run", "-O", "ReleaseFast", module, "--" });
    }
    try result.appendSlice(c.a, args[4..]);

    // Keep the original command visible to queued-input detection during collection.
    var env = try c.env.clone(c.a);
    try storage.maintenanceEnvironment(&env, owner);
    var child = std.process.spawn(c.io, .{
        .argv = &.{ try c.fmt("{s}/tools/clean-storage", .{source}), "--minimal", "--apply" },
        .environ_map = &env,
    }) catch {
        warn(c);
        return result.items;
    };
    defer child.kill(c.io);
    const term = child.wait(c.io) catch {
        warn(c);
        return result.items;
    };
    if (!term.success()) warn(c);
    return result.items;
}

fn warn(c: *u.Context) void {
    std.Io.File.stderr().writeStreamingAll(c.io, "Storage cleanup before validation deferred; continuing with managed ownership.\n") catch {};
}
