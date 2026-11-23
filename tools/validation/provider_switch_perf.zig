const std = @import("std");
const u = @import("common.zig");
const files = @import("provider_switch_files.zig");
const Text = []const u8;

pub const Case = struct {
    name: Text,
    function: Text,
    input: Text,
    object: Text,
    owner: Text,
};
pub const cases = [_]Case{
    .{ .name = "binop", .function = "codegen.sparc64.CodeGen.binOpRegister", .input = "10a5a4d46baf08af16eea5a5da2f685f45cf52cb427f63dc3a5a42679806bcca", .object = "466f00576453d9095f6d60dc2570c98ea07a150f53fc5e3c9c9f0546d5bd22fe", .owner = "365fd3236459d2ce581d2d6d169914c3e307cc9ab56a5e792da6887e6849f663" },
    .{ .name = "unwind", .function = "link.MachO.Object.parseUnwindRecords", .input = "8e8a70cd841d90a78e6ff1267acc117ce1222f52ce3a9ff7002b2049ccb30a65", .object = "5a1e078f16db4e73ae562f2ca9b22353a4238be9f79bcb55ddc1033dbb45d774", .owner = "e7cf7538e4f6f93daf03f927eb2ff39ffefe202c24b222bd44255c5c2511a319" },
};
pub const Counts = struct { cycles: u64, instructions: u64, running_ns: u64 };
pub const Row = struct { label: Text, workload: Text, mode: Text, round: usize, position: usize, role: Text, wall_ns: u64, counts: ?Counts, input_sha256: Text, object_sha256: Text, owners_sha256: Text };
const Stat = struct { rounds: usize, wins: usize, baseline: f64, candidate: f64, paired_saved: f64, paired_percent_saved: f64 };
const Measures = struct { plain_wall_ns: Stat, instructions: Stat, cycles: Stat };

fn equal(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
pub fn parseCounts(bytes: Text) !Counts {
    var cycles: ?u64 = null;
    var instructions: ?u64 = null;
    var active: ?u64 = null;
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, ',');
        const value = try std.fmt.parseInt(u64, fields.next() orelse return error.MissingCount, 10);
        if (!equal(fields.next() orelse return error.MissingUnit, "")) return error.UnexpectedUnit;
        const event = fields.next() orelse return error.MissingEvent;
        const ns = try std.fmt.parseInt(u64, fields.next() orelse return error.MissingRuntime, 10);
        const pct = try std.fmt.parseFloat(f64, fields.next() orelse return error.MissingPercentage);
        if (ns == 0 or value == 0 or pct != 100.0) return error.IncompleteCounter;
        if (active) |previous| if (previous != ns) return error.MismatchedGroupRuntime;
        active = ns;
        const dest = if (equal(event, "cycles:u")) &cycles else if (equal(event, "instructions:u")) &instructions else return error.UnknownEvent;
        if (dest.* != null) return error.DuplicateCounter;
        dest.* = value;
    }
    return .{ .cycles = cycles orelse return error.MissingCycles, .instructions = instructions orelse return error.MissingInstructions, .running_ns = active orelse return error.MissingRuntime };
}
fn median(values: []f64) f64 {
    std.mem.sort(f64, values, {}, std.sort.asc(f64));
    return (values[(values.len - 1) / 2] + values[values.len / 2]) / 2;
}
const Metric = enum { wall, instructions, cycles };
fn count(row: Row, metric: Metric) f64 {
    return @floatFromInt(switch (metric) {
        .wall => row.wall_ns,
        .instructions => row.counts.?.instructions,
        .cycles => row.counts.?.cycles,
    });
}
fn summarize(rows: []const Row, metric: Metric, first: ?Text) !Stat {
    var base: [6]f64 = undefined;
    var cand: [6]f64 = undefined;
    var delta: [6]f64 = undefined;
    var pct: [6]f64 = undefined;
    var n: usize = 0;
    var wins: usize = 0;
    var i: usize = 0;
    while (i < rows.len) : (i += 2) {
        const a = rows[i];
        const b = rows[i + 1];
        if (!equal(a.mode, if (metric == .wall) "plain" else "stat")) continue;
        if (first) |role| if (!equal(a.role, role)) continue;
        if (a.round != b.round or !equal(a.mode, b.mode) or a.position != 0 or b.position != 1 or equal(a.role, b.role) or n == base.len) return error.PairOrder;
        const baseline_first = equal(a.role, "baseline");
        base[n] = count(if (baseline_first) a else b, metric);
        cand[n] = count(if (baseline_first) b else a, metric);
        delta[n] = base[n] - cand[n];
        pct[n] = 100 * delta[n] / base[n];
        wins += @intFromBool(delta[n] > 0);
        n += 1;
    }
    if (n != (if (first == null) @as(usize, 6) else 3)) return error.IncompletePairs;
    return .{ .rounds = n, .wins = wins, .baseline = median(base[0..n]), .candidate = median(cand[0..n]), .paired_saved = median(delta[0..n]), .paired_percent_saved = median(pct[0..n]) };
}
pub fn summaries(rows: []const Row, first: ?Text) !Measures {
    return .{ .plain_wall_ns = try summarize(rows, .wall, first), .instructions = try summarize(rows, .instructions, first), .cycles = try summarize(rows, .cycles, first) };
}
pub fn summary(case: Case, rows: []const Row) !Summary {
    return .{ .workload = case, .all = try summaries(rows, null), .baseline_first = try summaries(rows, "baseline"), .candidate_first = try summaries(rows, "candidate"), .children = rows.len };
}
const Summary = struct { workload: Case, all: Measures, baseline_first: Measures, candidate_first: Measures, children: usize };

const Command = struct {
    argv: []const Text,
    cwd: Text,
    stdout: Text,
    stderr: Text,
    returncode: i64,
    actual_returncode: i64,
    wall_ns: u64,
    outcome: Text,
};

fn checkChild(c: *u.Context, saved: Text, original: Text, case: Case, row: Row, command: Command, label: Text, stat: bool, emitter: Text, limit: Text) !void {
    if (!equal(command.outcome, "completed") or command.actual_returncode != 0 or command.returncode != 0 or
        command.wall_ns != row.wall_ns or row.wall_ns == 0 or !equal(row.label, label) or !equal(row.workload, case.name) or
        !equal(row.input_sha256, case.input) or !equal(row.object_sha256, case.object) or !equal(row.owners_sha256, case.owner))
        return error.ChildEvidenceMismatch;
    const expected_log = try c.fmt("{s}/commands/{s}.stderr", .{ original, label });
    if (!equal(command.stderr, expected_log) or !equal(command.stdout, try c.fmt("{s}/current.o", .{command.cwd})))
        return error.CommandOutputMismatch;
    var args = command.argv;
    if (stat) {
        const counter_file = try c.fmt("{s}/pmu/{s}.csv", .{ original, label });
        const prefix = [_]Text{ "/usr/bin/perf", "stat", "--no-big-num", "-x", ",", "-e", "{cycles:u,instructions:u}", "-o", counter_file, "--" };
        if (args.len < prefix.len) return error.PerfCommandMismatch;
        for (args[0..prefix.len], prefix) |arg, expected| if (!equal(arg, expected)) return error.PerfCommandMismatch;
        args = args[prefix.len..];
        const csv = try c.fmt("{s}/pmu/{s}.csv", .{ saved, label });
        if (!std.meta.eql(try parseCounts(try files.read(c, csv)), row.counts orelse return error.MissingCounters))
            return error.RawCountersMismatch;
    } else if (row.counts != null) return error.UnexpectedCounters;
    const expected = [_]Text{ emitter, "--emit=obj", "--generic-cfg-selector", "--codegen-reachable", "--report-all-codegen-failures", "--target=x86_64-unknown-linux-gnu", limit, try c.fmt("--selection-owner-output={s}/current.owners", .{command.cwd}), try c.fmt("{s}/{s}.ll", .{ command.cwd, case.name }) };
    if (args.len != expected.len) return error.EmitterCommandMismatch;
    for (args, expected) |arg, want| if (!equal(arg, want)) return error.EmitterCommandMismatch;
}

fn revisit(c: *u.Context, saved: Text, case: Case, commands: []const Command, original: Text, cwd: Text, baseline: Text, summary_hash: Text) !Summary {
    const input = try files.load(c, struct { historical_sha256: Text, historical_header: Text, unchanged_suffix_bytes: usize }, try c.fmt("{s}/{s}-input.json", .{ saved, case.name }), null);
    if (!equal(input.historical_sha256, case.input)) return error.InputIdentityMismatch;
    const size = try std.math.add(usize, input.unchanged_suffix_bytes, input.historical_header.len);
    const limit = try c.fmt("--input-limit={d}", .{try std.math.add(usize, size, 1)});
    const rows = try files.load(c, []const Row, try c.fmt("{s}/{s}-rows.json", .{ saved, case.name }), null);
    if (rows.len != 26 or commands.len != rows.len) return error.IncompletePairs;
    const candidate = try c.fmt("{s}/candidate", .{cwd});
    if (!std.fs.path.isAbsolute(baseline) or equal(baseline, candidate)) return error.InvalidBaselineCommand;
    for (rows, commands, 0..) |row, command, i| {
        const mode: Text = if (i < 2) "warm" else if (i < 14) "plain" else "stat";
        const round = if (i < 2) 1 else if (i < 14) (i - 2) / 2 + 1 else (i - 14) / 2 + 1;
        const pos = i % 2;
        const base = (round - 1 + pos) % 2 == 0;
        const role: Text = if (base) "baseline" else "candidate";
        if (!equal(command.cwd, cwd) or !equal(row.mode, mode) or row.round != round or row.position != pos or !equal(row.role, role))
            return error.ChildOrderMismatch;
        const label = try c.fmt("{s}-{s}-{d}-{s}", .{ case.name, mode, round, role });
        try checkChild(c, saved, original, case, row, command, label, equal(mode, "stat"), if (base) baseline else candidate, limit);
    }
    if (!equal(try files.digest(c, try c.fmt("{s}/products/{s}.o", .{ saved, case.name })), case.object) or
        !equal(try files.digest(c, try c.fmt("{s}/products/{s}.owners", .{ saved, case.name })), case.owner)) return error.ProductMismatch;
    const recorded = try files.load(c, Summary, try c.fmt("{s}/{s}-summary.json", .{ saved, case.name }), summary_hash);
    const workload = recorded.workload;
    if (!equal(workload.name, case.name) or !equal(workload.function, case.function) or
        !equal(workload.input, case.input) or !equal(workload.object, case.object) or !equal(workload.owner, case.owner))
        return error.WorkloadMismatch;
    const measured = try summary(case, rows);
    if (measured.children != recorded.children or !std.meta.eql(measured.all, recorded.all) or
        !std.meta.eql(measured.baseline_first, recorded.baseline_first) or !std.meta.eql(measured.candidate_first, recorded.candidate_first))
        return error.PairedSummaryMismatch;
    return measured;
}

pub fn readback(c: *u.Context, saved: Text, expected: Text, output: Text) !void {
    const Terminal = struct { outcome: Text, warm: usize, plain: usize, grouped_pmu: usize, commands: Text, link: Text, binop: Text, unwind: Text, baseline: Text, candidate: Text };
    const end = try files.load(c, Terminal, try c.join(&.{ saved, "completed.json" }), expected);
    if (!equal(end.outcome, "verified") or end.warm != 4 or end.plain != 24 or end.grouped_pmu != 24) return error.IncompleteMeasurement;
    const proof = try files.load(c, struct { outcome: Text, baseline_executable_sha256: Text, candidate_executable_sha256: Text }, try c.join(&.{ saved, "link/proof.json" }), end.link);
    if (!equal(proof.outcome, "verified") or !equal(proof.baseline_executable_sha256, end.baseline) or !equal(proof.candidate_executable_sha256, end.candidate))
        return error.ExecutableBindingMismatch;
    const commands = try files.load(c, []const Command, try c.join(&.{ saved, "commands.json" }), end.commands);
    if (commands.len < 52) return error.IncompleteCommands;
    const children = commands[commands.len - 52 ..];
    const logs = std.fs.path.dirname(children[0].stderr) orelse return error.MissingOriginalLogDirectory;
    const original = std.fs.path.dirname(logs) orelse return error.MissingOriginalRun;
    const cwd = children[0].cwd;
    if (children[0].argv.len == 0) return error.MissingBaselineCommand;
    // The supplied terminal digest binds commands.json, including the executable
    // path of the first (unwrapped, baseline) warm-up and the original link proof.
    const baseline = children[0].argv[0];
    const binop = try revisit(c, saved, cases[0], children[0..26], original, cwd, baseline, end.binop);
    const unwind = try revisit(c, saved, cases[1], children[26..], original, cwd, baseline, end.unwind);
    try c.writeJson(try c.join(&.{ output, "perf-readback.json" }), .{ .source = saved, .terminal_sha256 = expected, .commands_sha256 = end.commands, .link_sha256 = end.link, .original_run = original, .baseline = end.baseline, .candidate = end.candidate, .checked_children = children.len, .raw_pmu_files = 24, .binop = binop, .unwind = unwind });
}
