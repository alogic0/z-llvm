//! READBACK_STAGE COLLECTOR_OWNER EXPECTED_PARENT_SHA256
//! The new managed seal stage and readback stage share a fresh packet directory.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 4) return error.ExpectedReadbackStageCollectorOwnerAndParentDigest;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, c.env.get("ZLLVM_STORAGE_ROOT") orelse c.root, try c.join(&.{ out, "commands" }));
    const stage = args[1];
    if (!rec.policy.candidate(stage) or !rec.policy.relative(args[2]) or !rec.policy.hash(args[3])) return error.InvalidInputs;
    const packet = std.fs.path.dirname(stage).?;
    const seal = std.fs.path.basename(out);
    if (!std.mem.eql(u8, std.fs.path.dirname(out).?, try r.path(packet)) or std.mem.eql(u8, seal, std.fs.path.basename(stage))) return error.WrongSealStage;
    const layout = try c.fmt("{s}/checks.storage-layout.json", .{stage});
    const zig = c.env.get("ZIG") orelse "zig";
    _ = try r.query(&.{ zig, "run", "-O", "ReleaseFast", try c.join(&.{ c.root, "tools/account_validation_storage.zig" }), "--", r.project, args[2], layout, try c.join(&.{ out, "storage" }), "1", layout });
    const names = [_][]const u8{ "checks.json", "checks.storage-layout.json", "readback.json", "progress.json", "storage/final.json" };
    const bindings = [_][]const u8{ "checks", "layout", "readback", "cursor", "ledger" };
    const readback = std.fs.path.basename(stage);
    var members = u.array(c.a);
    var flags: std.ArrayList([]const u8) = .empty;
    for (names, bindings, 0..) |name, binding, i| {
        const rel = try c.fmt("{s}/{s}", .{ if (i == 4) seal else readback, name });
        try u.add(&members, try rec.fileIdentity(&c, try r.path(try c.fmt("{s}/{s}", .{ packet, rel })), rel));
        try flags.appendSlice(c.a, &.{ "--bind", binding, rel });
    }
    const candidate = try c.join(&.{ out, "candidate.json" });
    try c.writeJson(candidate, .{ .schema = "select-retry-readback-receipt-v1", .parent_sha256 = args[3], .members = members });
    const rule_sha = try c.digest(try r.rule("future_validation/select-retry-events.jqz"));
    try flags.appendSlice(c.a, &.{ "--arg", "stage", readback, "--arg", "seal", seal, "--arg", "parent", args[3], "--arg", "rule_sha256", rule_sha });
    for ([_][]const u8{ "publish", "recheck" }) |mode| {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(c.a, &.{ zig, "run", "-O", "ReleaseFast", try c.join(&.{ c.root, "tools/publish_validation_receipt.zig" }), "--", mode, r.project, packet, try r.rule("future_validation/select-retry-readback.jqz"), candidate, try c.join(&.{ out, mode }) });
        try argv.appendSlice(c.a, flags.items);
        const output = try r.query(argv.items);
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, output, "\n"), try c.digest(candidate))) return error.UnexpectedReceiptDigest;
    }
}
