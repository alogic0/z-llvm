//! SEAL_STAGE. Exercise the public CLI on five copied members in a fresh managed workspace.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const j = u.json;

const Case = enum { genuine, empty, reordered, shifted_clocks, wrong_proposal, wrong_refusal };

fn change(c: *u.Context, readback: *u.Value, case: Case) !void {
    const traced = readback.object.getPtr("traced") orelse return error.MissingTable;
    const attempts = traced.object.getPtr("attempts") orelse return error.MissingTable;
    if ((try j.array(attempts.*)).len != 8) return error.WrongReferenceTable;
    const rows = attempts.array.items;
    switch (case) {
        .genuine => {},
        .empty => {
            attempts.* = u.array(c.a);
            try u.put(c.a, traced, "total_elapsed_ns", u.n(0));
        },
        .reordered => std.mem.swap(u.Value, &rows[0], &rows[1]),
        .shifted_clocks => {
            const first = try j.integer(try j.field(rows[0], "elapsed_ns"));
            const second = try j.integer(try j.field(rows[1], "elapsed_ns"));
            try u.put(c.a, &rows[0], "elapsed_ns", u.n(first + 1));
            try u.put(c.a, &rows[1], "elapsed_ns", u.n(second - 1));
        },
        .wrong_proposal => try u.put(c.a, &rows[0], "rewrite_sequence", try j.field(rows[1], "rewrite_sequence")),
        .wrong_refusal => try u.put(c.a, &rows[0], "refusal", .null),
    }
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len != 2 or !rec.policy.candidate(args[1])) return error.ExpectedManagedSeal;
    const packet = std.fs.path.dirname(args[1]).?;
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var r = try rec.Records.init(&c, c.env.get("ZLLVM_STORAGE_ROOT") orelse c.root, try c.join(&.{ out, "controls" }));
    const publish_log = try j.array(try r.load(try c.fmt("{s}/commands/commands.json", .{args[1]})));
    if (publish_log.len != 3) return error.WrongSealLog;
    const recorded = try u.stringSlice(c.a, try j.field(publish_log[2], "argv"));
    if (recorded.len < 12 or !std.mem.eql(u8, recorded[6], "recheck") or !std.mem.eql(u8, recorded[8], packet)) return error.WrongRecheck;
    const candidate = try r.read(try c.fmt("{s}/receipt.json", .{packet}));
    const original = (try j.parse(c.a, candidate)).value;
    const work_packet = try c.join(&.{ tmp, packet });
    const members = try j.arr(original, "members");
    if (members.len != 5) return error.WrongInventory;
    const readback_rel = try j.str(members[2], "path");
    for (members) |member| {
        const rel = try j.str(member, "path");
        if (!rec.policy.relative(rel)) return error.InvalidMember;
        const dest = try c.join(&.{ work_packet, rel });
        try c.mkdir(std.fs.path.dirname(dest).?);
        const contents = try r.read(try c.fmt("{s}/{s}", .{ packet, rel }));
        try c.write(dest, contents);
        if (!j.eql(try rec.fileIdentity(&c, dest, rel), member)) return error.BadFixtureCopy;
    }
    const readback_path = try c.join(&.{ work_packet, readback_rel });
    const readback_bytes = try c.read(readback_path);
    for (std.enums.values(Case)) |case| {
        const name = @tagName(case);
        const stem = try c.join(&.{ r.work, name });
        const candidate_file = try c.fmt("{s}.candidate.json", .{stem});
        const proof = try c.fmt("{s}.policy", .{stem});
        if (case == .genuine) {
            try c.write(candidate_file, candidate);
        } else {
            var table = (try j.parse(c.a, readback_bytes)).value;
            try change(&c, &table, case);
            try c.writeJson(readback_path, table);
            var changed = (try j.parse(c.a, candidate)).value;
            changed.object.getPtr("members").?.array.items[2] = try rec.fileIdentity(&c, readback_path, readback_rel);
            try c.writeJson(candidate_file, changed);
        }
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(c.a, &.{ c.env.get("ZIG") orelse "zig", "run", "-O", "ReleaseFast", try c.join(&.{ c.root, "tools/publish_validation_receipt.zig" }), "--", if (case == .genuine) "verify" else "publish", tmp, packet, try r.rule("future_validation/select-retry-readback.jqz"), candidate_file, proof });
        // Reuse the successful seal's named bindings. The test owns the command and both roots.
        try argv.appendSlice(c.a, recorded[12..]);
        const result = try r.runner.run(argv.items, stem, &c.env, .{});
        const expected: i64 = if (case == .genuine) 0 else 1;
        if (!result.completed or result.code != expected) return error.WrongPublicDisposition;
        if (case == .genuine) {
            const output = try c.read(try c.fmt("{s}.stdout", .{stem}));
            if (!std.mem.eql(u8, std.mem.trimEnd(u8, output, "\n"), try u.digestBytes(c.a, candidate))) return error.WrongReceiptDigest;
        } else {
            const diagnostic = try c.load(try c.join(&.{ proof, "query-1.stderr" }));
            const reason = switch (case) {
                .wrong_proposal, .wrong_refusal => "retry_readback_cursor_attribution",
                else => "retry_readback_cursor_returns",
            };
            if (!j.is(try j.field(try j.field(diagnostic, "detail"), "reason"), reason)) return error.WrongPolicyRejection;
        }
        for ([_][]const u8{ "receipt.json", "receipt.sha256" }) |destination| {
            if (u.exists(c.io, try c.join(&.{ work_packet, destination }))) return error.UnexpectedPublication;
        }
    }
    try c.write(try c.join(&.{ out, "qualification.txt" }), "Genuine copy verified. Freshly hashed empty, reordered, shifted-clock, changed-proposal and changed-refusal tables all failed at their cursor assertions before publication.\n");
}
