//! Publish a fresh quoted-scan packet under the same directory lock as its historical freezer.
const std = @import("std");
const u = @import("validation/common.zig");
const audit = @import("vendor/file_audit/src/root.zig").metadata;
const closure = @import("validation/storage_closure.zig");
const S = []const u8;
const cwd = std.Io.Dir.cwd();

const queries = .{ "select-files", "construct-receipt", "required-evidence", "verify-files", "closed-storage" };
fn query(comptime name: S) S {
    return @embedFile("validation/quoted_scan_receipt/" ++ name ++ ".jqz");
}

const Publisher = struct {
    init: std.process.Init,
    a: std.mem.Allocator,
    packet: std.Io.Dir,
    path: S,
    project: S,
    owner: S,
    work: S,
    child_exit: u8 = 1,

    fn scratch(p: Publisher, name: S) !S {
        return std.fs.path.join(p.a, &.{ p.work, name });
    }

    fn invoke(p: *Publisher, argv: []const S, destination: ?S) !void {
        const out = if (destination) |name| try p.packet.createFile(p.init.io, name, .{}) else null;
        defer if (out) |file| file.close(p.init.io);
        var child = try u.process.Child.spawn(p.init.gpa, p.init.io, .{
            .argv = argv,
            .cwd = .{ .dir = p.packet },
            .environ_map = p.init.environ_map,
            .search_path = true,
            .stdout = if (out) |file| .{ .file = file } else .ignore,
            .stderr = .inherit,
            .cancellation = u.cancellation(),
        });
        defer child.deinit();
        const term = try child.waitUntil(.{ .nanoseconds = std.math.maxInt(i96) }, u.cancellation());
        if (term.success()) return;
        p.child_exit = switch (term) {
            .exited => |code| code,
            .signal => |signal| 128 + @as(u8, @intCast(@backingInt(signal))),
            else => 1,
        };
        std.debug.print("{s}: {f}\n", .{ argv[0], term });
        return error.CommandFailed;
    }

    fn inventory(p: *Publisher, destination: S) !void {
        const override = p.init.environ_map.get("ZIG_FILE_AUDIT") orelse "";
        try p.invoke(&.{
            if (override.len == 0) "zig-file-audit" else override,
            "scan",
            ".",
            "--hash",
            "--max-depth",
            "2",
            "--exclude",
            p.work,
            "--exclude",
            "receipt.json",
        }, destination);
    }

    fn bindBytes(p: *Publisher, inventory_path: S, name: S, bytes: S) !void {
        try p.invoke(&.{
            "jqz",          "-e", "--arg", "name", name, "--arg", "sha", try u.digestBytes(p.a, bytes),
            \\.entries | each | where(.path==$name) | assert(.sha256==$sha,{reason:"bound_input_mismatch",path,expected:$sha,observed:.sha256})
            ,
            inventory_path,
        }, null);
    }

    fn snapshotInput(p: *Publisher, inventory_path: S, name: S) !S {
        const entry = try audit.child(p.a, p.packet, name);
        const bytes = try audit.readFile(p.a, p.init.io, p.packet, name, entry, @intCast(entry.size));
        try p.bindBytes(inventory_path, name, bytes);
        const output = try p.scratch(name);
        try p.packet.writeFile(p.init.io, .{ .sub_path = output, .data = bytes });
        return output;
    }

    fn verifyReceipt(p: *Publisher, receipt: S, digest: S, inventory_path: S) !void {
        try p.invoke(&.{ "jqz", "-e", query("required-evidence"), receipt }, null);
        try p.invoke(&.{
            "jqz",   "-e", "--arg", "sha", digest,
            \\.files | each | where(.path == "storage.json") | assert(.sha256 == $sha, {reason:"digest_mismatch",path,expected:.sha256,observed:$sha})
            ,
            receipt,
        }, null);
        try p.invoke(&.{ "jqz", "-e", "--slurpfile", "receipt", receipt, query("verify-files"), inventory_path }, null);
    }

    fn publish(p: *Publisher) !void {
        const io = p.init.io;
        const inventory_path = try p.scratch("inventory.json");
        const members = try p.scratch("members.json");
        const candidate = try p.scratch("receipt.json");
        const storage = try p.scratch("storage.json");

        // The first inventory binds the bytes used for all admission and construction steps.
        try p.inventory(inventory_path);
        try p.bindBytes(inventory_path, "freeze.sh", @embedFile("publish-quoted-scan-receipt"));
        try p.bindBytes(inventory_path, "freeze.zig", @embedFile("publish_quoted_scan_receipt.zig"));
        inline for (queries) |name| try p.bindBytes(inventory_path, name ++ ".jqz", query(name));
        const launcher = try p.snapshotInput(inventory_path, "launcher.exit");
        const checks = try p.snapshotInput(inventory_path, "checks.json");
        const identities = try p.snapshotInput(inventory_path, "identities.json");
        const summary = try p.snapshotInput(inventory_path, "summary.json");
        try p.invoke(&.{ "jqz", "-se", "assert(length(.)==1 and .[0]==0,{reason:\"launcher_exit\",observed:.})", launcher }, null);
        try p.invoke(&.{ "jqz", "-se", "assert(length(.)==1 and .[0].status==\"finished\" and .[0].returncode==0 and .[0].actual_returncode==0,{reason:\"managed_exit\",observed:.})", checks }, null);
        const verified = try closure.verify(p.a, io, p.project, try std.fs.path.join(p.a, &.{ p.path, "storage.json" }), p.owner);
        try p.packet.writeFile(io, .{ .sub_path = storage, .data = verified });
        const storage_sha = try u.digestBytes(p.a, verified);
        try p.invoke(&.{ "jqz", "-se", query("closed-storage"), storage }, null);
        try p.invoke(&.{ "jqz", query("select-files"), inventory_path }, members);
        try p.invoke(&.{ "jqz", "-p", "--slurpfile", "checks", checks, "--slurpfile", "identities", identities, "--slurpfile", "summary", summary, "--slurpfile", "storage", storage, query("construct-receipt"), members }, candidate);

        try p.inventory(inventory_path);
        try p.verifyReceipt(candidate, storage_sha, inventory_path);
        // verify-files checks each bound file. Re-select to detect additions as well.
        try p.invoke(&.{ "jqz", query("select-files"), inventory_path }, members);
        try p.invoke(&.{ "jqz", "-e", "--slurpfile", "receipt", candidate, "assert(.==$receipt[0].files,{reason:\"changed_membership\"})", members }, null);
        const candidate_bytes = try p.packet.readFileAlloc(io, candidate, p.a, .unlimited);
        if (audit.child(p.a, p.packet, "receipt.json")) |existing| {
            if (existing.kind != .file) return error.ExistingReceiptNotRegular;
            const existing_bytes = try audit.readFile(p.a, io, p.packet, "receipt.json", existing, @intCast(existing.size));
            const snapshot = try p.scratch("existing-receipt.json");
            try p.packet.writeFile(io, .{ .sub_path = snapshot, .data = existing_bytes });
            try p.verifyReceipt(snapshot, storage_sha, inventory_path);
            if (!std.mem.eql(u8, candidate_bytes, existing_bytes)) return error.ConflictingReceipt;
            if (!existing.eql(try audit.child(p.a, p.packet, "receipt.json"))) return error.ExistingReceiptChanged;
        } else |err| {
            if (err != error.FileNotFound) return err;
            try p.packet.hardLink(candidate, p.packet, "receipt.json", io, .{});
        }
        const digest = try u.digestBytes(p.a, candidate_bytes);
        try std.Io.File.stdout().writeStreamingAll(io, try std.fmt.allocPrint(p.a, "{s}\n", .{digest}));
    }
};

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 4) {
        std.debug.print("usage: publish_quoted_scan_receipt PROJECT_ROOT PACKET_DIR OWNER_DIR\n", .{});
        return 2;
    }
    const project = try cwd.realPathFileAlloc(init.io, args[1], a);
    const path = try cwd.realPathFileAlloc(init.io, args[2], a);
    const owner = try cwd.realPathFileAlloc(init.io, args[3], a);
    var packet = try audit.openRoot(init.io, path);
    defer packet.close(init.io);
    const lock: std.Io.File = .{ .handle = packet.handle, .flags = .{ .nonblocking = false } };
    try lock.lock(init.io, .exclusive);
    defer lock.unlock(init.io);
    var random: [16]u8 = undefined;
    try init.io.randomSecure(&random);
    const work = try std.fmt.allocPrint(a, ".receipt.pending.{x}", .{&random});
    try packet.createDir(init.io, work, .fromMode(0o700));
    u.installSignals();
    var p: Publisher = .{ .init = init, .a = a, .packet = packet, .path = path, .project = project, .owner = owner, .work = work };
    const result = p.publish();
    try packet.deleteTree(init.io, work);
    result catch |err| {
        if (err == error.CommandFailed) return p.child_exit;
        return err;
    };
    return 0;
}
