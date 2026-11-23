//! Project completed retry brackets from the incremental poller's durable rows.
const std = @import("std");
const u = @import("common.zig");
const j = u.json;

pub const Return = struct {
    ordinal: usize,
    iteration: i64,
    stage: []const u8,
    rewrite_sequence: i64,
    begin_sequence: i64,
    end_sequence: i64,
    outcome: []const u8,
    error_name: u.Value,
    refusal: u.Value,
    elapsed_ns: i64,
};

pub const Summary = struct {
    attempts: []Return,
    total_elapsed_ns: i64,
    terminal: bool,
};

fn number(v: u.Value, field: []const u8) !i64 {
    return j.integer(try j.field(v, field));
}

pub fn summarize(a: std.mem.Allocator, state: u.Value) !Summary {
    const observations = try j.field(state, "notifications");
    if (observations != .object) return error.InvalidCursor;
    var result: std.ArrayList(Return) = .empty;
    var iteration: i64 = 0;
    var rewrite: ?u.Value = null;
    var begin: ?i64 = null;
    var refusal: u.Value = .null;
    var total: i64 = 0;
    var terminal = false;
    var previous: i64 = -1;
    // poll_validation_progress inserts the observations in stream order.
    for (observations.object.keys(), observations.object.values()) |key, row| {
        const seq = try number(row, "sequence");
        if (seq <= previous or terminal or try std.fmt.parseInt(i64, key, 10) != seq) return error.UnorderedCheckpoints;
        previous = seq;
        const kind = try j.field(row, "event");
        const detail = try j.field(row, "details");
        if (j.is(kind, "iteration")) {
            if (begin != null) return error.OpenRetry;
            iteration = try number(detail, "iteration");
            rewrite = null;
        } else if (j.is(kind, "legalizer_end")) {
            if (iteration <= 0 or rewrite != null or begin != null) return error.UnexpectedRewrite;
            rewrite = row;
        } else if (j.is(kind, "retry_begin")) {
            const proposed = rewrite orelse return error.MissingProposedRewrite;
            if (begin != null or iteration != try number(detail, "iteration") or
                !j.eql(try j.field(detail, "stage"), try j.field(try j.field(proposed, "details"), "stage"))) return error.WrongProposal;
            begin = seq;
            refusal = .null;
        } else if (j.is(kind, "retry_point")) {
            if (begin == null) return error.RefusalOutsideRetry;
            // Use the CFG boundary as a fallback for retries without a more specific refusal.
            if (refusal == .null or !j.is(try j.field(detail, "name"), "cfg_refusal"))
                refusal = try j.field(detail, "observation");
        } else if (j.is(kind, "retry_end")) {
            const start = begin orelse return error.ReturnWithoutBegin;
            const proposed = rewrite orelse return error.MissingProposedRewrite;
            const outcome = try j.field(detail, "outcome");
            const name = try j.field(detail, "error_name");
            const elapsed = try number(detail, "elapsed_ns");
            if (!(j.is(outcome, "accepted") or j.is(outcome, "refused") or j.is(outcome, "errored")) or
                elapsed < 0 or (name != .null) != j.is(outcome, "errored") or
                (j.is(outcome, "accepted") and refusal != .null)) return error.InvalidReturn;
            try result.append(a, .{
                .ordinal = result.items.len + 1,
                .iteration = iteration,
                .stage = try j.str(try j.field(proposed, "details"), "stage"),
                .rewrite_sequence = try number(proposed, "sequence"),
                .begin_sequence = start,
                .end_sequence = seq,
                .outcome = try j.string(outcome),
                .error_name = name,
                .refusal = refusal,
                .elapsed_ns = elapsed,
            });
            total = try std.math.add(i64, total, elapsed);
            begin = null;
            rewrite = null;
        } else if (j.is(kind, "profile_end")) {
            const counters = try j.field(detail, "counters");
            if (begin != null or !j.eql(try j.field(detail, "succeeded"), .{ .bool = true }) or
                try number(counters, "selected_functions") != 1 or
                try number(counters, "original_form_retries") != result.items.len) return error.IncompleteTrace;
            terminal = true;
        } else return error.UnexpectedCheckpoint;
    }
    return .{ .attempts = try result.toOwnedSlice(a), .total_elapsed_ns = total, .terminal = terminal };
}
