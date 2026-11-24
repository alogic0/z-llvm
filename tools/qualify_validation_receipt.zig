const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const publish = @import("publish_validation_receipt.zig");
const archival = @import("validation/qualify_archival_receipts.zig");

const bindings: []const []const u8 = &.{ "--bind", "checks", "checks.json", "--bind", "storage", "storage.json", "--bind", "ids", "identities.json", "--bind", "summary", "summary.json" };
const small_bindings: []const []const u8 = &.{ "--bind", "checks", "checks.json", "--arg", "stage", "next-01" };
fn small(r: *rec.Records, mode: publish.Mode, policy: []const u8, candidate: []const u8) ![]const u8 {
    return publish.run(r, mode, "packet", policy, candidate, small_bindings);
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 3 and args.len != 4) return error.ExpectedProjectAndSavedBatch;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    const archives_only = args.len == 4 and std.mem.eql(u8, args[3], "--archives-only");
    if (args.len == 3 or archives_only) {
        var host = try rec.Records.init(&c, args[1], try c.join(&.{ out, "isolation" }));
        const lock_path = try c.join(&.{ tmp, "archive-owner.lock" });
        const owner = try std.Io.Dir.cwd().createFile(c.io, lock_path, .{ .exclusive = true });
        defer owner.close(c.io);
        try owner.lock(c.io, .exclusive);
        const exe = try std.Io.Dir.cwd().realPathFileAlloc(c.io, "/proc/self/exe", c.a);
        try host.runner.requireWithOptions(&.{
            try c.join(&.{ c.root, "tools/run-archival-fixture" }), exe, host.project, args[2], lock_path, if (archives_only) "--private-archives" else "--private-view",
        }, try c.join(&.{ host.work, "container" }), &c.env, .{ .timeout_ms = 900_000 });
        return;
    }
    const private_archives = std.mem.eql(u8, args[3], "--private-archives");
    if ((!private_archives and !std.mem.eql(u8, args[3], "--private-view")) or !std.mem.eql(u8, tmp, "/archive-fixture") or
        !std.mem.eql(u8, out, "/results")) return error.PrivateArchiveViewRequired;
    try archival.requireMounts(&c, tmp, args[1]);
    var real = try rec.Records.init(&c, args[1], try c.join(&.{ out, "saved" }));
    const copies = try c.join(&.{ tmp, "archival-fixtures" });
    try c.mkdir(copies);
    var archive = try rec.Records.init(&c, copies, try c.join(&.{ out, "archive-controls" }));
    for ([_][]const u8{ "fixed-input-quoted-scan-01", "select-body-attempts-01" }, [_][]const u8{ "quoted-scan-original.jqz", "select-attempts-original.jqz" }, 0..) |stage, profile, i| {
        const packet = try c.join(&.{ try real.path(args[2]), stage });
        const rel = packet[real.project.len + 1 ..];
        const file = try c.join(&.{ packet, "receipt.json" });
        var options: std.ArrayList([]const u8) = .empty;
        try options.appendSlice(c.a, bindings);
        const owner = if (i == 0) try c.fmt("{s}/storage/fixed-input-quoted-scan-closure-01", .{args[2]}) else null;
        if (owner) |path| try options.appendSlice(c.a, &.{ "--closure", "storage.json", path });
        const rule = try real.rule(try c.fmt("future_validation/{s}", .{profile}));
        const hash = try archival.verifyOriginal(&real, rel, rule, file, options.items);
        try c.write(try c.join(&.{ real.work, try c.fmt("{s}.sha256", .{stage}) }), hash);
        try archival.check(&real, &archive, rel, rule, options.items, owner);
    }
    try c.write(try c.join(&.{ archive.work, "qualification.txt" }), "The public CLI verified both frozen receipts and their members. For each policy, publish, recheck, changed receipt bytes and binding overrides failed. Changing a launcher member while preserving the exact receipt failed with MemberDigestMismatch. The recomputed quoted failure-marker inventory, omitted Select.body launcher.exit and incremented command count each failed with archival_receipt. Neither isolated packet acquired a receipt or sidecar.\n");
    const dir = try c.join(&.{ tmp, "packet" });
    try c.mkdir(dir);
    var r = try rec.Records.init(&c, tmp, try c.join(&.{ out, "fixtures" }));
    if (!private_archives) {
        const select_packet = try c.join(&.{ tmp, "select-fixture" });
        try c.mkdir(select_packet);
        const select_records = try c.join(&.{ out, "select-fixture" });
        try c.mkdir(select_records);
        var select_fixture = try rec.Records.init(&c, select_packet, try c.join(&.{ out, "select-policy" }));
        const seal = try c.fmt("{s}/select-body-current-attempts-01/seal.sh", .{args[2]});
        const seal_bytes = try real.read(seal);
        try c.writeJson(try c.join(&.{ select_records, "producer-identity.json" }), .{
            .path = seal,
            .bytes = seal_bytes.len,
            .sha256 = try u.digestBytes(c.a, seal_bytes),
        });
        try @import("validation/qualify_select_receipt.zig").check(&select_fixture, seal_bytes);
        for ([_][]const u8{ "producer-delivery.json", "select-candidate.json" }) |name|
            try c.write(try c.join(&.{ select_records, name }), try select_fixture.read(name));
    }
    const policy = try r.rule("future_validation/validation-result.jqz");
    const cand = try c.join(&.{ tmp, "candidate.json" });
    const member = try r.path("packet/verification.txt");
    try c.write(try r.path("packet/checks.json"), "{\"status\":\"finished\",\"returncode\":0,\"actual_returncode\":0}\n");
    try c.write(member, "pass\n");
    const audit_exe = c.env.get("ZIG_FILE_AUDIT") orelse "zig-file-audit";
    const inventory = try r.query(&.{ audit_exe, "scan", dir, "--hash", "--max-depth", "0" });
    const audit_path = try c.join(&.{ r.work, "inventory.json" });
    try c.write(audit_path, inventory);
    const bytes = try r.query(&.{ "jqz", "-e", "--arg", "stage", "next-01", "-f", try r.rule("future_validation/construct-validation-result.jqz"), audit_path });
    try c.write(cand, bytes);
    try c.write(member, "fail\n");
    if (small(&r, .publish, policy, cand)) |_| return error.ChangedMemberAccepted else |err| if (err != error.MemberDigestMismatch) return err;
    const packet_dir = try rec.audit.openRoot(c.io, dir);
    defer packet_dir.close(c.io);
    try packet_dir.deleteFile(c.io, "verification.txt");
    if (small(&r, .publish, policy, cand)) |_| return error.MissingMemberAccepted else |err| if (err != error.FileNotFound) return err;
    if (rec.audit.child(c.a, packet_dir, "receipt.json")) |_| return error.PrematurePublication else |err| if (err != error.FileNotFound) return err;
    try c.write(member, "pass\n");
    const sealed = try small(&r, .publish, policy, cand);
    _ = try small(&r, .recheck, policy, cand);
    // Recreate the durable prefix of an interrupt after receipt publication.
    try packet_dir.deleteFile(c.io, "receipt.sha256");
    if (small(&r, .recheck, policy, cand)) |_| return error.InterruptedSealAccepted else |err| if (err != error.FileNotFound) return err;
    const before = try rec.audit.child(c.a, packet_dir, "receipt.json");
    if (!std.mem.eql(u8, sealed, try small(&r, .publish, policy, cand))) return error.DifferentReceipt;
    _ = try small(&r, .publish, policy, cand);
    _ = try small(&r, .recheck, policy, cand);
    if (!before.eql(try rec.audit.child(c.a, packet_dir, "receipt.json"))) return error.ReceiptReplacedOnReentry;
    try c.write(cand, try c.fmt(" {s}", .{bytes}));
    if (small(&r, .publish, policy, cand)) |_| return error.ConflictAccepted else |err| if (err != error.ConflictingPublication) return err;
    try c.write(cand, bytes);
    const cli_digest = try r.query(&.{
        c.env.get("ZIG") orelse "zig", "run",                                "-O",      "ReleaseFast", try c.join(&.{ c.root, "tools/publish_validation_receipt.zig" }),
        "--",                          "recheck",                            tmp,       "packet",      policy,
        cand,                          try c.join(&.{ out, "cli-recheck" }), "--bind",  "checks",      "checks.json",
        "--arg",                       "stage",                              "next-01",
    });
    if (!std.mem.eql(u8, cli_digest, sealed)) return error.CliRecheckDigestMismatch;
    try c.write(try c.join(&.{ out, "qualification.txt" }), "Verified both saved packets. Changed and missing bytes rejected before publication. Interrupted seal recovered. Reentry preserved receipt inode and bytes. Conflicting candidate refused.\n");
}
