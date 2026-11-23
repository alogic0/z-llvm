//! Qualify the ported membership policy against the original seal's independent
//! required paths and delivery loops. The synthetic packets are isolated.
const std = @import("std");
const rec = @import("future_records.zig");
const u = rec.u;
const j = u.json;
const publish = @import("../publish_validation_receipt.zig");
const pairs = [_][2][]const u8{ .{ "build", "build-04" }, .{ "trace", "trace-03" }, .{ "ordinary", "ordinary-02" }, .{ "readback", "readback-05" }, .{ "storage_stage", "close-02" } };
fn add(r: *rec.Records, rows: *u.Value, path: []const u8, bytes: []const u8, project_relative: bool) !void {
    const name = try r.c.fmt("select/{s}", .{path});
    const absolute = try r.path(name);
    try r.c.mkdir(std.fs.path.dirname(absolute).?);
    try r.c.write(absolute, bytes);
    try u.add(rows, try rec.fileIdentity(r.c, absolute, if (project_relative) name else path));
}
fn producerWords(r: *rec.Records, seal: []const u8, variable: []const u8, count: usize) ![]const []const u8 {
    const prefix = try r.c.fmt("for {s} in ", .{variable});
    var words: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, seal, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        if (words.items.len != 0 or !std.mem.endsWith(u8, line, "; do")) return error.InvalidProducerLoop;
        var tokens = std.mem.tokenizeAny(u8, line[prefix.len .. line.len - "; do".len], " \t");
        while (tokens.next()) |word| {
            for (word) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return error.InvalidProducerWord;
            try words.append(r.c.a, word);
        }
    }
    if (words.items.len != count) return error.ProducerContractChanged;
    return words.items;
}

fn reject(r: *rec.Records, original: u.Value, field: []const u8, rows: u.Value, name: []const u8, policy: []const u8, bindings: []const []const u8, reason: ?[]const u8) !void {
    var negative = try u.toValue(r.c.a, original);
    try u.put(r.c.a, &negative, field, rows);
    const path = try r.c.join(&.{ r.project, try r.c.fmt("select-{s}.json", .{name}) });
    try r.c.writeJson(path, negative);
    if (publish.run(r, .publish, "select", policy, path, bindings)) |_| return error.InvalidCandidatePublished else |err| if (err != error.ValidationFailed) return err;
    if (reason) |expected| {
        const diagnostic = try r.c.read(try r.c.fmt("{s}/query-{d}.stderr", .{ r.work, r.sequence }));
        if (std.mem.indexOf(u8, diagnostic, expected) == null) return error.UnexpectedPolicyRejection;
    }
}

fn checkDeliveryContent(r: *rec.Records, original: u.Value, delivery: u.Value, candidate_path: []const u8, policy: []const u8, bindings: []const []const u8) !void {
    const marker = try j.str(delivery.array.items[1], "path");
    const marker_bytes = try r.read(marker);
    const changed = try r.c.a.dupe(u8, marker_bytes);
    changed[0] ^= 1;
    try r.c.write(try r.path(marker), changed);
    if (publish.run(r, .publish, "select", policy, candidate_path, bindings)) |_| return error.ChangedAcceptancePublished else |err| if (err != error.MemberDigestMismatch) return err;
    try r.c.write(try r.path(marker), "");
    var empty_acceptance = try u.toValue(r.c.a, delivery);
    empty_acceptance.array.items[1] = try r.identity(marker);
    try reject(r, original, "delivery", empty_acceptance, "empty-acceptance", policy, bindings, "empty_acceptance");
    try r.c.write(try r.path(marker), marker_bytes);

    const message = try j.str(delivery.array.items[0], "path");
    const message_bytes = try r.read(message);
    try r.c.write(try r.path(message), "");
    var empty_message = try u.toValue(r.c.a, delivery);
    empty_message.array.items[0] = try r.identity(message);
    var candidate = try u.toValue(r.c.a, original);
    try u.put(r.c.a, &candidate, "delivery", empty_message);
    const path = try r.c.join(&.{ r.project, "select-empty-message.json" });
    try r.c.writeJson(path, candidate);
    _ = try publish.run(r, .verify, "select", policy, path, bindings);
    try r.c.write(try r.path(message), message_bytes);
}

pub fn check(r: *rec.Records, seal: []const u8) !void {
    const marker = "\nmust=(";
    const start = (std.mem.indexOf(u8, seal, marker) orelse return error.MissingLegacyList) + marker.len;
    const end = std.mem.indexOfPos(u8, seal, start, ")\nfor p") orelse return error.MissingLegacyList;
    var tokens = std.mem.tokenizeAny(u8, seal[start..end], " \n\t");
    const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const report = try r.encode(.{ .source = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", .bounded_product = .{ .sha256 = digest }, .full_provider_sha256 = digest, .captured_module = digest, .definition = digest, .attempts = @as([8]struct { elapsed_ns: u32 }, @splat(.{ .elapsed_ns = 1 })), .traced = .{ .nested_original_ns = 8 } });
    var members = u.array(r.c.a);
    while (tokens.next()) |token| {
        var path = std.mem.trim(u8, token, "\"");
        for (pairs) |p| path = try std.mem.replaceOwned(u8, r.c.a, path, try r.c.fmt("${s}", .{p[0]}), p[1]);
        const bytes = if (std.mem.eql(u8, path, "readback-05/report.json")) report else if (std.mem.eql(u8, path, "storage/final.json")) "{\"status\":\"physically_closed\"}" else "fixture\n";
        try add(r, &members, path, bytes, false);
    }
    for ([_][]const u8{ "inputs-01", "build-04", "trace-03", "ordinary-02", "readback-05" }) |stage| {
        try add(r, &members, try r.c.fmt("{s}/checks.json", .{stage}), "{\"status\":\"finished\",\"returncode\":0,\"actual_returncode\":0}", false);
        try add(r, &members, try r.c.fmt("{s}/launcher.exit", .{stage}), "0\n", false);
    }
    const events = try producerWords(r, seal, "event", 8);
    const recipients = try producerWords(r, seal, "thread", 2);
    var delivery = u.array(r.c.a);
    var four_events = u.array(r.c.a);
    for (events, 0..) |event, event_index| {
        const first = delivery.array.items.len;
        try add(r, &delivery, try r.c.fmt("handoff/{s}.message", .{event}), "message\n", true);
        for (recipients, 0..) |id, recipient_index| {
            // The seal accepts opaque nonempty bytes. Distinct contents also
            // let a stale digest expose a mix-up between two acceptances.
            const content = [_]u8{ 0xff, @intCast(event_index), @intCast(recipient_index) };
            try add(r, &delivery, try r.c.fmt("handoff/notifications/{s}/{s}/accepted.txt", .{ event, id }), &content, true);
        }
        for ([_][]const u8{ "plan", "first-attempt", "seventh-attempt", "comparisons-ready" }) |old| {
            if (std.mem.eql(u8, event, old)) try four_events.array.appendSlice(delivery.array.items[first..]);
        }
    }
    if (four_events.array.items.len != 12) return error.HistoricalFixtureChanged;
    try r.c.writeJson(try r.c.join(&.{ r.project, "producer-delivery.json" }), .{ .events = events, .recipients = recipients, .delivery = delivery });
    const candidate = try r.c.join(&.{ r.project, "select-candidate.json" });
    const v = try u.toValue(r.c.a, .{ .schema = "current-select-body-sealed-v1", .source = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", .bounded_binary_sha256 = digest, .full_provider_sha256 = digest, .capture_sha256 = digest, .definition_sha256 = digest, .historical_full_receipt = "00513cecc57ec646193f43356c2b39b0e16f38af5b8c18b0fc041ed77b1e1fb9", .state = "physically_closed", .delivery = delivery, .members = members });
    const policy = try r.rule("future_validation/select-current.jqz");
    var bindings: std.ArrayList([]const u8) = .empty;
    try bindings.appendSlice(r.c.a, &.{ "--bind", "report", "readback-05/report.json", "--bind", "ledger", "storage/final.json" });
    try bindings.appendSlice(r.c.a, &.{ "--stage", "inputs", "inputs-01" });
    for (pairs, 0..) |p, i| try bindings.appendSlice(r.c.a, &.{ if (i == 4) "--arg" else "--stage", p[0], p[1] });
    try r.c.writeJson(candidate, v);
    const verified = try publish.run(r, .verify, "select", policy, candidate, bindings.items);
    _ = members.array.orderedRemove(0);
    try reject(r, v, "members", members, "missing-member", policy, bindings.items, null);
    try reject(r, v, "delivery", four_events, "four-events", policy, bindings.items, "delivery_inventory");
    for (0..delivery.array.items.len) |i| {
        var missing = try u.toValue(r.c.a, delivery);
        _ = missing.array.orderedRemove(i);
        try reject(r, v, "delivery", missing, try r.c.fmt("missing-delivery-{d}", .{i}), policy, bindings.items, "delivery_inventory");
    }
    var duplicate = try u.toValue(r.c.a, delivery);
    try u.add(&duplicate, delivery.array.items[0]);
    try reject(r, v, "delivery", duplicate, "extra-duplicate", policy, bindings.items, "delivery_inventory");
    duplicate.array.items.len -= 1;
    duplicate.array.items[1] = duplicate.array.items[0];
    try reject(r, v, "delivery", duplicate, "duplicate-substitution", policy, bindings.items, "delivery_inventory");
    var wrong = try u.toValue(r.c.a, delivery);
    _ = wrong.array.orderedRemove(1);
    try add(r, &wrong, "handoff/notifications/plan/unassigned/accepted.txt", "accepted\n", true);
    try reject(r, v, "delivery", wrong, "wrong-recipient", policy, bindings.items, "required_delivery");
    var wrong_event = try u.toValue(r.c.a, delivery);
    _ = wrong_event.array.orderedRemove(0);
    try add(r, &wrong_event, "handoff/unlisted-event.message", "message\n", true);
    try reject(r, v, "delivery", wrong_event, "wrong-event", policy, bindings.items, "required_delivery");
    try checkDeliveryContent(r, v, delivery, candidate, policy, bindings.items);
    for ([_][]const u8{ "select/receipt.json", "select/receipt.sha256" }) |dest| {
        if (r.identity(dest)) |_| return error.PrematurePublication else |err| if (err != error.FileNotFound) return err;
    }
    for ([_][]const u8{ "publish", "recheck" }) |mode| {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(r.c.a, &.{ r.c.env.get("ZIG") orelse "zig", "run", "-O", "ReleaseFast", try r.c.join(&.{ r.c.root, "tools/publish_validation_receipt.zig" }), "--", mode, r.project, "select", policy, candidate, try r.c.join(&.{ r.work, mode }) });
        try argv.appendSlice(r.c.a, bindings.items);
        if (!std.mem.eql(u8, try r.query(argv.items), verified)) return error.SelectReceiptDigestMismatch;
    }
    try r.c.write(try r.c.join(&.{ r.work, "qualification.txt" }), "Eight producer events, two recipients, 24 verified delivery identities. Public publish and recheck matched with 16 distinct opaque acceptances. The four-event subset, every single omission, extra and substituted duplicates, wrong event, wrong recipient, stale acceptance digest, and empty acceptance failed before publication. An audited empty message passed the seal content check.\n");
}
