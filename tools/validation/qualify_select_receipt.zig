//! Qualify the ported membership policy against the original seal's independent
//! required-path list. The synthetic packet and both candidates are retained.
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
    var delivery = u.array(r.c.a);
    for ([_][]const u8{ "plan", "first-attempt", "seventh-attempt", "comparisons-ready" }) |event| {
        try add(r, &delivery, try r.c.fmt("handoff/{s}.message", .{event}), "message\n", true);
        for ([_][]const u8{ "01a1f063-a071-7603-b797-a927dcf66233", "01a1ed95-6d13-7532-803a-576eed555ef8" }) |id| try add(r, &delivery, try r.c.fmt("handoff/notifications/{s}/{s}/accepted.txt", .{ event, id }), "accepted\n", true);
    }
    const candidate = try r.c.join(&.{ r.project, "select-candidate.json" });
    var v = try u.toValue(r.c.a, .{ .schema = "current-select-body-sealed-v1", .source = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", .bounded_binary_sha256 = digest, .full_provider_sha256 = digest, .capture_sha256 = digest, .definition_sha256 = digest, .historical_full_receipt = "00513cecc57ec646193f43356c2b39b0e16f38af5b8c18b0fc041ed77b1e1fb9", .state = "physically_closed", .delivery = delivery, .members = members });
    const policy = try r.rule("future_validation/select-current.jqz");
    var bindings: std.ArrayList([]const u8) = .empty;
    try bindings.appendSlice(r.c.a, &.{ "--bind", "report", "readback-05/report.json", "--bind", "ledger", "storage/final.json" });
    try bindings.appendSlice(r.c.a, &.{ "--stage", "inputs", "inputs-01" });
    for (pairs, 0..) |p, i| try bindings.appendSlice(r.c.a, &.{ if (i == 4) "--arg" else "--stage", p[0], p[1] });
    try r.c.writeJson(candidate, v);
    _ = try publish.run(r, .verify, "select", policy, candidate, bindings.items);
    _ = members.array.orderedRemove(0);
    try u.put(r.c.a, &v, "members", members);
    const missing_member = try r.c.join(&.{ r.project, "select-missing-member.json" });
    try r.c.writeJson(missing_member, v);
    if (publish.run(r, .verify, "select", policy, missing_member, bindings.items)) |_| return error.RequiredMemberMissing else |err| if (err != error.ValidationFailed) return err;
}
