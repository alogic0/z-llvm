//! Independent native witnesses and a separately selected LLVM audit.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const fp = @import("internal_floating.zig");
const S = []const u8;
const integer = "test/opt/inputs/optimizer_correctness.ll";
const floating = "test/opt/inputs/fast_math_cancellation.ll";
const pipelines = [_]S{ "original", "early-cse,instcombine,licm,sccp,globalopt", "release-o3" };
const expected = "ok optimizer correctness: 17 functions\n";
const Fault = enum { clean, swapped, misdirected };

// The generic CFG selector rejects the unrelated indexed GEP in licm_load.
// Select two functions from the already optimized module. Preserve their
// definitions, declarations, attribute groups and storage exactly as printed.
fn project(a: std.mem.Allocator, source: S) !S {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(a);
    var lines = std.mem.splitScalar(u8, source, '\n');
    var copying = false;
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "define ")) {
            if (copying) return error.UnterminatedFunction;
            copying = std.mem.startsWith(u8, line, "define i32 @sccp_loop_argument(") or
                std.mem.startsWith(u8, line, "define i32 @global_indirect_write(");
        }
        if (copying or std.mem.startsWith(u8, line, "@escaped_") or
            std.mem.startsWith(u8, line, "declare i32 @optimizer_observe(") or
            std.mem.startsWith(u8, line, "attributes "))
        {
            try output.appendSlice(a, line);
            try output.append(a, '\n');
        }
        if (std.mem.eql(u8, line, "}")) copying = false;
    }
    if (copying) return error.UnterminatedFunction;
    for ([_]S{ "define i32 @sccp_loop_argument(", "define i32 @global_indirect_write(", "@escaped_pointer =", "@escaped_cell =", "declare i32 @optimizer_observe(" }) |marker| {
        if (std.mem.count(u8, output.items, marker) != 1) return error.MissingOrDuplicateWitness;
    }
    return output.toOwnedSlice(a);
}

fn mutate(a: std.mem.Allocator, source: S, fault: Fault) !S {
    if (fault == .clean) return source;
    const before = if (fault == .swapped) "@optimizer_observe(i32 %i, i32 7)" else "store i32 %new, ptr %p";
    const after = if (fault == .swapped) "@optimizer_observe(i32 7, i32 %i)" else "store i32 %new, ptr @escaped_cell";
    if (std.mem.count(u8, source, before) != 1) return error.AmbiguousMutation;
    return std.mem.replaceOwned(u8, a, source, before, after);
}

fn transcript(a: std.mem.Allocator, fault: Fault) !S {
    var text = std.Io.Writer.Allocating.init(a);
    defer text.deinit();
    const out = &text.writer;
    for (1..5) |n| {
        try out.print("loop {d} result {d} calls {d}", .{ n, n + 6, n });
        for (0..n) |i| try out.print(" {d},{d}", .{
            if (fault == .swapped) @as(usize, 7) else i,
            if (fault == .swapped) i else @as(usize, 7),
        });
        try out.writeByte('\n');
    }
    try out.writeAll(if (fault == .misdirected) "store -3 -3 42 pointer_intact=true\n" else "store 1 1 -3 pointer_intact=true\n");
    return text.toOwnedSlice();
}

fn matchDigest(log: S, family: S, pipeline: S, digest: S) !void {
    var buffer: [256]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&buffer, "{s}-ir pipeline={s} sha256=", .{ family, pipeline });
    var lines = std.mem.splitScalar(u8, log, '\n');
    var found = false;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        if (found) return error.DuplicateDigest;
        if (!std.mem.eql(u8, line[prefix.len..], digest)) return error.CandidateChanged;
        found = true;
    }
    if (!found) return error.MissingDigest;
}

fn requireCompleted(log: S, kind: enum { integer, cancellation }) !void {
    const prefix = switch (kind) {
        .integer => "summary optimizer-internal ",
        .cancellation => "summary floating-internal ",
    };
    const summary = switch (kind) {
        .integer => "summary optimizer-internal functions=17 versions=3 folded_functions=9 original_invocations=102 extra_checks=6 controls=19 prefix_controls=1 native_executions=0 exit=0\n",
        .cancellation => "summary floating-internal case=cancellation fallback_functions=0 local_fail=0\n",
    };
    if (std.mem.count(u8, log, prefix) != 1) return error.IncompleteIndependentRun;
    if (kind == .cancellation and std.mem.endsWith(u8, log, "summary floating-internal case=default fallback_functions=0 local_fail=0\n")) return;
    if (!std.mem.endsWith(u8, log, summary)) return error.IncompleteIndependentRun;
}

const Suite = struct {
    c: *u.Context,
    runner: *Runner,
    scratch: S,
    compiler: S,
    env: *std.process.Environ.Map,
    audit: bool,

    fn log(s: Suite, id: S, tag: S) !S {
        return s.c.fmt("{s}/{s}-{s}", .{ s.runner.output, id, tag });
    }

    fn file(s: Suite, id: S, extension: S) !S {
        return s.c.fmt("{s}/{s}.{s}", .{ s.scratch, id, extension });
    }

    fn candidate(s: Suite, family: S, input: S, pipeline: S, audit_log: ?S) !S {
        const c = s.c;
        const id = try c.fmt("{s}-{s}", .{ family, pipeline });
        const path = if (std.mem.eql(u8, pipeline, "original")) input else blk: {
            const output = try s.file(id, "ll");
            try s.runner.requireOutput(&.{ s.compiler, try c.fmt("--passes={s}", .{pipeline}), input }, try s.log(id, "opt"), s.env, output);
            break :blk output;
        };
        const digest = try c.digest(path);
        if (audit_log) |evidence| try matchDigest(evidence, family, pipeline, digest);
        try c.print("native-candidate family={s} pipeline={s} sha256={s} paired={}\n", .{ family, pipeline, digest, s.audit });
        return path;
    }

    fn witnesses(s: Suite, input: S, pipeline: S) !void {
        const c = s.c;
        const source = try c.read(input);
        for ([_]Fault{ .clean, .swapped, .misdirected }) |fault| {
            const id = try c.fmt("{s}-{s}", .{ pipeline, @tagName(fault) });
            const path = try s.file(id, "ll");
            const obj = try s.file(id, "o");
            const exe = try s.file(id, "witness");
            const altered = try mutate(c.a, source, fault);
            try c.write(path, if (s.audit) altered else try project(c.a, altered));
            if (s.audit) {
                try s.runner.require(&.{ "opt-22", "-passes=verify", "-disable-output", path }, try s.log(id, "verify"), s.env);
                try s.runner.require(&.{ "clang-22", "-Wno-override-module", "-O0", "-c", path, "-o", obj }, try s.log(id, "clang"), s.env);
                const harness = try s.file(id, "harness");
                try s.runner.require(&.{ "clang-22", "-O0", "test/opt/optimizer_correctness_harness.c", obj, "-o", harness }, try s.log(id, "original-link"), s.env);
                try s.runner.observe(harness, &.{}, 0, expected, try s.log(id, "original"), s.env);
            } else {
                const owners = try s.log(id, "owners.tsv");
                try s.runner.requireOutput(&.{ s.compiler, "--generic-cfg-selector", "--emit=obj", "--target=x86_64-unknown-linux-gnu", try c.fmt("--selection-owner-output={s}", .{owners}), path }, try s.log(id, "emit"), s.env, obj);
                try @import("validation/native_canaries.zig").owners(c, try c.read(owners), &.{ "sccp_loop_argument", "global_indirect_write" });
            }
            try s.runner.require(&.{ "zig", "build-exe", "test/internal_optimizer/witness.zig", obj, "-O", "Debug", "-fno-llvm", "-fno-lld", "-fstrip", try c.fmt("-femit-bin={s}", .{exe}) }, try s.log(id, "link"), s.env);
            const want = try transcript(c.a, fault);
            try s.runner.observe(exe, &.{}, 0, want, try s.log(id, "run"), s.env);
            try c.print("native-witness pipeline={s} fault={s} source={s} object={s} transcript={s} exit=0\n", .{ pipeline, @tagName(fault), try c.digest(path), try c.digest(obj), try u.digestBytes(c.a, want) });
        }
    }

    fn floatingExecutable(s: Suite, id: S, path: S, harness: S, reference: bool) !S {
        const exe = try s.file(id, "exe");
        try s.runner.require(&.{ "opt-22", "-passes=verify", "-disable-output", path }, try s.log(id, "verify"), s.env);
        try s.runner.require(&.{ "clang-22", "-Wno-override-module", if (reference) "-O2" else "-O0", path, harness, "-o", exe }, try s.log(id, "link"), s.env);
        return exe;
    }

    fn extendedNegation(s: Suite, audit_log: S) !void {
        if (std.mem.count(u8, audit_log, "floating-ok case=extended_fneg ") != 3) return error.IncompleteExtendedRows;
        for ([_]S{ "original", "zig-release-safe-accepted", "zig-release-fast-accepted", "zig-release-small-accepted" }, 0..) |pipeline, i| {
            if (i != 0 and std.mem.count(u8, audit_log, try s.c.fmt(fp.extended_ok, .{pipeline})) != 1) return error.WrongExtendedRow;
            const path = try s.candidate("extended", "test/opt/inputs/extended_fneg.ll", pipeline, audit_log);
            const id = try s.c.fmt("extended-{s}", .{pipeline});
            const exe = try s.floatingExecutable(id, path, "test/opt/extended_fneg_harness.c", i == 0);
            try s.runner.observe(exe, &.{}, 0, fp.extended_summary, try s.log(id, "run"), s.env);
        }
        try s.c.print("extended-audit paired_pipelines=3 observations=3168 reference_observations=1056\n", .{});
    }

    fn cancellation(s: Suite, audit_log: S) !void {
        const c = s.c;
        for ([_]S{ "original", "instcombine,dce", "zig-release-safe-accepted", "zig-release-fast-accepted", "zig-release-small-accepted" }, 0..) |pipeline, i| {
            const path = try s.candidate("floating", floating, pipeline, audit_log);
            const id = try c.fmt("floating-{s}", .{pipeline});
            const exe = try s.floatingExecutable(id, path, "test/opt/fast_math_cancellation_harness.c", i == 0);
            for (0..5) |fault| {
                const label = try c.fmt("{s}-fault-{d}", .{ id, fault });
                const stem = try s.log(label, "run");
                const argv = [_]S{ exe, try c.fmt("{d}", .{fault}) };
                const result = try s.runner.run(argv[0..@as(usize, if (fault == 0) 1 else 2)], stem, s.env, .{ .timeout_ms = 5000 });
                if (!result.completed) return error.AuditDidNotExit;
                try fp.checkCancellation(@intCast(fault), result.code, try c.read(try c.fmt("{s}.stdout", .{stem})), try c.read(try c.fmt("{s}.stderr", .{stem})));
            }
        }
    }

    fn run(s: Suite, integer_log: ?S, floating_log: ?S) !void {
        const revision = s.c.env.get("GITHUB_SHA") orelse s.c.env.get("ZLLVM_REVISION") orelse "unrecorded";
        try s.c.print("optimizer-native target=x86_64-linux-gnu revision={s} zig={s} backend={s} zllvm_sha256={s}\n", .{
            revision, @import("builtin").zig_version_string, if (s.audit) "clang-22-full" else "local-two-function-projection", try s.c.digest(s.compiler),
        });
        for (pipelines) |pipeline| try s.witnesses(try s.candidate("optimizer", integer, pipeline, integer_log), pipeline);
        if (floating_log) |evidence| {
            try s.cancellation(evidence);
            try s.c.print("floating-audit paired_pipelines=4 observations=20480 controls=16 reference_observations=5120 reference_controls=4\n", .{});
            if (std.mem.indexOf(u8, evidence, "summary floating-internal case=default ") != null) try s.extendedNegation(evidence);
        }
        try s.c.print("optimizer-native pipelines=3 clean=3 ordered_calls=30 rebound_stores=3 fault_controls=6 audit={} missed_by_original_harness={s}\n", .{ s.audit, if (s.audit) "6" else "unmeasured" });
    }
};

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    const argv = (try init.minimal.args.toSlice(c.a))[1..];
    const args = try u.Args.parse(c.a, argv, &.{ "integer-log", "floating-log" }, &.{"audit"});
    const audit = args.flag("audit");
    if (argv.len != 0 and !audit) return error.ExpectedAudit;
    const integer_log = if (audit) try c.read(try args.require("integer-log")) else null;
    const floating_log = if (audit) try c.read(try args.require("floating-log")) else null;
    if (integer_log) |text| {
        try requireCompleted(text, .integer);
        try @import("internal_optimizer.zig").checkAuditRows(text);
    }
    if (floating_log) |text| {
        try requireCompleted(text, .cancellation);
        try fp.checkAuditRows(text);
    }
    const compiler = try common.resolveZllvm(init);
    defer init.gpa.free(compiler);
    const temp = try workspace.initTemp(init, "optimizer_native");
    var success = false;
    defer if (success) temp.deinit(init.gpa, init.io) else init.gpa.free(temp.path);
    const scratch = try c.join(&.{temp.path});
    const evidence = if (c.env.get("ZLLVM_RUN_ROOT")) |root| try c.newOutput(try c.join(&.{ root, std.fs.path.basename(scratch) })) else scratch;
    var runner = Runner.init(&c, evidence);
    var env = try c.cleanEnvironment();
    try env.put("LC_ALL", "C");
    const suite = Suite{ .c = &c, .runner = &runner, .scratch = scratch, .compiler = compiler, .env = &env, .audit = audit };
    suite.run(integer_log, floating_log) catch |err| {
        std.debug.print("{s} (commands in {s})\n", .{ c.diagnostic orelse @errorName(err), evidence });
        return err;
    };
    success = true;
}

test "paired audit rejects stale, missing and duplicate candidates" {
    const row = "optimizer-ir pipeline=original sha256=123\n";
    try std.testing.expectError(error.IncompleteIndependentRun, requireCompleted(row, .integer));
    const done = "summary floating-internal case=cancellation fallback_functions=0 local_fail=0\n";
    try requireCompleted(done, .cancellation);
    try std.testing.expectError(error.IncompleteCancellationRows, fp.checkAuditRows(done));
    try std.testing.expectError(error.WrongCancellationRow, fp.checkAuditRows("floating-control pipeline=unknown exit=1\n" ++ done));
    try std.testing.expectError(error.IncompleteOptimizerRows, @import("internal_optimizer.zig").checkAuditRows(row));
    try std.testing.expectError(error.WrongOptimizerRow, @import("internal_optimizer.zig").checkAuditRows(row ++ "optimizer-row pipeline=original row=1\n"));
    try std.testing.expectError(error.IncompleteIndependentRun, requireCompleted(done ++ done, .cancellation));
    try matchDigest(row, "optimizer", "original", "123");
    try std.testing.expectError(error.DuplicateDigest, matchDigest(row ++ row, "optimizer", "original", "123"));
    try std.testing.expectError(error.MissingDigest, matchDigest(row, "optimizer", "release-o3", "123"));
    try std.testing.expectError(error.CandidateChanged, matchDigest(row, "optimizer", "original", "124"));
}
