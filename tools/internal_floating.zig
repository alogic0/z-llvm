//! Independent x86-64 floating-point execution. GCC links the unmodified
//! harnesses and a bit transport. Only this controller computes the second
//! set of answers, using integer arithmetic.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const canaries = @import("validation/native_canaries.zig");
const vectors = @import("internal_floating/vectors.zig");
const S = []const u8;
const eq = std.mem.eql;
const local = "tools/internal_floating/";
const release = [_]S{ "zig-release-safe-accepted", "zig-release-fast-accepted", "zig-release-small-accepted" };
const pipelines = [_]S{"instcombine,dce"} ++ release;
const Case = enum { cancellation, extended_fneg, conversions, fma, frozen_fma };

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    try std.posix.setrlimit(.CORE, .{ .cur = 0, .max = 0 });
    const args = try u.Args.parse(c.a, (try init.minimal.args.toSlice(c.a))[1..], &.{"case"}, &.{});
    const filter: ?Case = if (args.get("case")) |name| std.meta.stringToEnum(Case, name) orelse return error.UnknownFloatingCase else null;
    const compiler = try common.resolveZllvm(init);
    defer init.gpa.free(compiler);
    const temp = try workspace.initTemp(init, "internal_floating");
    var success = false;
    defer if (success) temp.deinit(init.gpa, init.io) else {
        std.debug.print("floating failure artifacts {s}\n", .{temp.path});
        init.gpa.free(temp.path);
    };
    const scratch = try c.join(&.{temp.path});
    const evidence = if (c.env.get("ZLLVM_RUN_ROOT")) |run| try c.newOutput(try c.join(&.{ run, std.fs.path.basename(scratch) })) else scratch;
    var runner = Runner.init(&c, evidence);
    var suite = Suite{ .c = &c, .runner = &runner, .compiler = compiler, .scratch = scratch, .env = try c.cleanEnvironment() };
    suite.run(filter) catch |err| {
        std.debug.print("floating failure {s} (commands in {s})\n", .{ c.diagnostic orelse @errorName(err), evidence });
        return err;
    };
    success = true;
}

const cancellation_summary = "fastmath-cancellation functions=9 observations=5120 independent-c-bit-goldens=finite-payloads=strict-rounding=partial-flags=shared-values=preserved\n";
pub const extended_summary = "ok extended fneg: 4 functions, 1056 exact payload observations\n";
pub const extended_ok = "floating-ok case=extended_fneg pipeline={s} functions=4 observations=1056\n";
const Fault = struct {
    id: S,
    kind: u8,
    expected: u64 = 0,

    fn diagnostic(f: Fault, buf: []u8) !S {
        return std.fmt.bufPrint(buf, "fastmath-cancellation kind={d} input=0 fault={s} actual={x:0>16} expected={x:0>16}\n", .{ f.kind, f.id, f.expected ^ 1, f.expected });
    }
};
const faults = [_]Fault{
    .{ .id = "1", .kind = 0 },                                 .{ .id = "2", .kind = 5 },
    .{ .id = "3", .kind = 4, .expected = 0x4270000000000000 }, .{ .id = "4", .kind = 8 },
};

/// Validate the unmodified harness identically in the local and audit runs.
/// Callers check for normal process completion before passing the exit code.
pub fn checkCancellation(fault: u8, code: i64, stdout: S, stderr: S) !void {
    if (fault == 0) {
        if (code != 0 or stderr.len != 0 or !eq(u8, stdout, cancellation_summary)) return error.InvalidCancellationBaseline;
        return;
    }
    if (fault > faults.len) return error.UnknownCancellationFault;
    var buffer: [160]u8 = undefined;
    const expected = try faults[fault - 1].diagnostic(&buffer);
    if (code != 1 or stdout.len != 0 or !eq(u8, stderr, expected)) return error.InvalidCancellationControl;
}

const cancellation_ok = "floating-ok case=cancellation pipeline={s} functions=9 observations=5120 integer_cross_checks=5120 extra_halfway_observations=20 controls=4\n";
const cancellation_control = "floating-control pipeline={s} exit=1 {s}";

pub fn checkAuditRows(log: S) !void {
    var seen: usize = 0;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "floating-control ") and !std.mem.startsWith(u8, line, "floating-ok case=cancellation ")) continue;
        const pipeline_index = seen / (faults.len + 1);
        const index = seen % (faults.len + 1);
        if (pipeline_index >= pipelines.len) return error.ExtraCancellationRow;
        const pipeline = pipelines[pipeline_index];
        var buf: [256]u8 = undefined;
        var diag: [160]u8 = undefined;
        const expected = if (index == faults.len)
            try std.fmt.bufPrint(&buf, cancellation_ok, .{pipeline})
        else
            try std.fmt.bufPrint(&buf, cancellation_control, .{ pipeline, try faults[index].diagnostic(&diag) });
        if (!eq(u8, line, std.mem.trimEnd(u8, expected, "\n"))) return error.WrongCancellationRow;
        seen += 1;
    }
    if (seen != pipelines.len * (faults.len + 1)) return error.IncompleteCancellationRows;
}

const Suite = struct {
    c: *u.Context,
    runner: *Runner,
    compiler: S,
    scratch: S,
    env: std.process.Environ.Map,

    fn run(self: *Suite, filter: ?Case) !void {
        const c = self.c;
        try self.env.put("LC_ALL", "C");
        const macros = try self.log("gcc", "macros");
        try self.runner.require(&.{ "gcc", "-dM", "-E", "-x", "c", "/dev/null" }, macros, &self.env);
        const text = try self.stream(macros, "stdout");
        if (std.mem.indexOf(u8, text, "#define __GNUC__ ") == null or std.mem.indexOf(u8, text, "#define __clang__ ") != null) return error.ExpectedGcc;
        const revision = c.env.get("GITHUB_SHA") orelse c.env.get("ZLLVM_REVISION") orelse "unrecorded";
        try c.print("floating-internal target=x86_64-linux-gnu revision={s} zig={s} provider_sha256={s} gcc={s}\n", .{
            revision, @import("builtin").zig_version_string, try c.digest(self.compiler), std.mem.trim(u8, try c.capture(&.{ "gcc", "-dumpfullversion" }), "\n"),
        });
        for (std.enums.values(Case)) |case| {
            if (filter != null and filter.? != case) continue;
            // The historical frozen IR can disagree with mathematical FMA
            // even under Clang. Keep this challenge explicitly selectable.
            if (case == .frozen_fma and filter == null) continue;
            try c.print("floating-case case={s} replay='zig build test-floating-internal -- --case {s}'\n", .{ @tagName(case), @tagName(case) });
            switch (case) {
                .cancellation => try self.cancellation(),
                .extended_fneg => {
                    try c.print("extended-ir pipeline=original sha256={s}\n", .{try c.digest("test/opt/inputs/extended_fneg.ll")});
                    const driver = try self.compile("extended", "test/opt/extended_fneg_harness.c", "-UNDEBUG");
                    for (release) |pipeline| {
                        const id = try c.fmt("extended-{s}", .{pipeline});
                        const object = try self.emit(id, "test/opt/inputs/extended_fneg.ll", pipeline, &.{ "negate80", "negate128", "negate_vector80", "negate_vector128" });
                        const exe = try self.link(id, driver, object, null, false);
                        try self.clean(id, exe, extended_summary);
                        try c.print(extended_ok, .{pipeline});
                    }
                },
                .conversions => try self.examples("conversions", local ++ "conversions.ll", "-DCONVERSIONS", try vectors.conversions(c.a)),
                .fma => try self.examples("fma", local ++ "fma.ll", "-DFMA_INTRINSICS", try vectors.fma(c.a)),
                .frozen_fma => {
                    const frozen = try self.emit("frozen", "test/zig/integrated/compiler_rt_fma.ll", null, &.{"compiler_rt.fma.fma"});
                    const helpers = try self.emit("helpers", "test/zig/integrated/compiler_rt_fma_helpers.ll", null, &.{
                        "math.ldexp.ldexp__anon_5959", "compiler_rt.fma.add_and_denorm", "zllvm_fma_proof_ldexp", "zllvm_fma_proof_add_and_denorm",
                    });
                    const driver = try self.compile("frozen", local ++ "driver.c", "-DFMA_FROZEN");
                    const exe = try self.link("frozen", driver, frozen, helpers, false);
                    try self.check("frozen_fma", "direct", exe, try vectors.frozen(c.a));
                },
            }
        }
        try c.print("summary floating-internal case={s} fallback_functions=0 local_fail=0\n", .{if (filter) |case| @tagName(case) else "default"});
    }

    fn log(self: Suite, id: S, stage: S) !S {
        return self.c.fmt("{s}/{s}-{s}", .{ self.runner.output, id, stage });
    }
    fn file(self: Suite, id: S, extension: S) !S {
        return self.c.fmt("{s}/{s}.{s}", .{ self.scratch, id, extension });
    }
    fn stream(self: Suite, stem: S, extension: S) !S {
        return self.c.read(try self.c.fmt("{s}.{s}", .{ stem, extension }));
    }

    fn compile(self: Suite, id: S, source: S, option: S) !S {
        const object = try self.file(id, "driver.o");
        try self.runner.require(&.{ "gcc", "-O2", "-fno-fast-math", "-ffp-contract=off", option, "-c", source, "-o", object }, try self.log(id, "driver"), &self.env);
        return object;
    }

    fn emit(self: Suite, id: S, source: S, pipeline: ?S, functions: []const S) !S {
        const c = self.c;
        const input = if (pipeline) |name| blk: {
            const path = try self.file(id, "ll");
            try self.runner.requireOutput(&.{ self.compiler, try c.fmt("--passes={s}", .{name}), source }, try self.log(id, "opt"), &self.env, path);
            break :blk path;
        } else source;
        const transformed = try c.digest(input);
        if (std.mem.startsWith(u8, id, "cancellation-")) try c.print("floating-ir pipeline={s} sha256={s}\n", .{ pipeline.?, transformed });
        if (std.mem.startsWith(u8, id, "extended-")) try c.print("extended-ir pipeline={s} sha256={s}\n", .{ pipeline.?, transformed });
        try self.runner.requireOutput(&.{ self.compiler, "--passes=verify", input }, try self.log(id, "verify"), &self.env, try self.file(id, "verified.ll"));
        const object = try self.file(id, "o");
        const owners = try self.log(id, "owners.tsv");
        const stem = try self.log(id, "emit");
        const result = try self.runner.run(&.{ self.compiler, "--emit=obj", "--generic-cfg-selector", "--target=x86_64-unknown-linux-gnu", try c.fmt("--selection-owner-output={s}", .{owners}), input }, stem, &self.env, .{ .stdout_file = object });
        if (!result.completed or result.code != 0) return c.fail("stage=object case={s} completed={} status={d} diagnostic={s}", .{ id, result.completed, result.code, try self.stream(stem, "stderr") });
        try canaries.owners(c, try c.read(owners), functions);
        try c.print("floating-object case={s} fixture={s} input_sha256={s} ir_sha256={s} object_sha256={s} functions={d}\n", .{
            id, source, try c.digest(source), transformed, try c.digest(object), functions.len,
        });
        return object;
    }

    fn link(self: Suite, id: S, driver: S, object: S, helpers: ?S, libm: bool) !S {
        const exe = try self.file(id, "exe");
        const base = [_]S{ "gcc", "-no-pie", "-Wl,-z,noexecstack", "-o", exe, driver, object };
        const args: []const S = if (helpers) |extra| &(base ++ [_]S{extra}) else if (libm) &(base ++ [_]S{"-lm"}) else &base;
        try self.runner.require(args, try self.log(id, "link"), &self.env);
        return exe;
    }

    fn clean(self: Suite, id: S, exe: S, summary: S) !void {
        const stem = try self.log(id, "clean");
        const result = try self.runner.run(&.{exe}, stem, &self.env, .{ .timeout_ms = 5000 });
        if (!result.completed or result.code != 0 or !eq(u8, try self.stream(stem, "stdout"), summary) or (try self.stream(stem, "stderr")).len != 0)
            return self.c.fail("invalid clean baseline case={s} exit={d}", .{ id, result.code });
    }

    fn cancellation(self: Suite) !void {
        const c = self.c;
        const fixture = "test/opt/inputs/fast_math_cancellation.ll";
        try c.print("floating-ir pipeline=original sha256={s}\n", .{try c.digest(fixture)});
        const harness = try self.compile("cancellation", "test/opt/fast_math_cancellation_harness.c", "-UNDEBUG");
        const driver = try self.compile("cancellation-bits", local ++ "driver.c", "-DCANCELLATION");
        const values = try vectors.cancellation(c.a);
        for (pipelines) |pipeline| {
            const id = try c.fmt("cancellation-{s}", .{pipeline});
            const object = try self.emit(id, fixture, pipeline, &.{
                "fast_cancel64", "fast_commute64", "fast_sub_add64", "fast_shared64", "strict_cancel64", "strict_inner64", "partial_outer64", "fast_cancel32", "strict_cancel32",
            });
            const exe = try self.link(id, harness, object, null, false);
            for (0..faults.len + 1) |fault| {
                const stem = try self.log(id, try c.fmt("fault-{d}", .{fault}));
                const argv: []const S = if (fault == 0) &.{exe} else &.{ exe, faults[fault - 1].id };
                const result = try self.runner.run(argv, stem, &self.env, .{ .timeout_ms = 5000 });
                if (!result.completed) return error.IncompleteCancellationProcess;
                const stderr = try self.stream(stem, "stderr");
                checkCancellation(@intCast(fault), result.code, try self.stream(stem, "stdout"), stderr) catch |err|
                    return c.fail("{s} pipeline={s} fault={d} exit={d} stderr={s}", .{ @errorName(err), pipeline, fault, result.code, stderr });
                if (fault != 0) try c.print(cancellation_control, .{ pipeline, stderr });
            }
            const extra = try c.fmt("{s}-bits", .{id});
            const probe = try self.link(extra, driver, object, null, false);
            try self.check(extra, pipeline, probe, values);
            try c.print(cancellation_ok, .{pipeline});
        }
    }

    fn examples(self: Suite, name: S, source: S, option: S, values: vectors.Vectors) !void {
        const driver = try self.compile(name, local ++ "driver.c", option);
        for (release) |pipeline| {
            const id = try self.c.fmt("{s}-{s}", .{ name, pipeline });
            const object = try self.emit(id, source, pipeline, values.labels);
            const exe = try self.link(id, driver, object, null, eq(u8, name, "fma"));
            try self.check(id, pipeline, exe, values);
        }
    }

    fn check(self: Suite, id: S, pipeline: S, exe: S, values: vectors.Vectors) !void {
        const c = self.c;
        const input = try self.file(id, "words");
        try c.write(input, values.inputs());
        const stem = try self.log(id, "bits");
        const result = try self.runner.run(&.{exe}, stem, &self.env, .{ .timeout_ms = 5000, .stdin_file = input });
        if (!result.completed or result.code != 0 or (try self.stream(stem, "stderr")).len != 0)
            return c.fail("stage=execution case={s} exit={d}", .{ id, result.code });
        const actual = try self.stream(stem, "stdout");
        try values.check(id, pipeline, actual);
        try c.print("floating-bits case={s} pipeline={s} observations={d} expected_sha256={s} actual_sha256={s} exit=0\n", .{
            id, pipeline, values.expected.items.len, try u.digestBytes(c.a, std.mem.sliceAsBytes(values.expected.items)), try u.digestBytes(c.a, actual),
        });
    }
};

test {
    _ = @import("internal_floating/rounding.zig");
    _ = vectors;
}

test "cancellation controls require the intended mismatch and exact streams" {
    try checkCancellation(0, 0, cancellation_summary, "");
    try std.testing.expectError(error.InvalidCancellationBaseline, checkCancellation(0, 0, cancellation_summary, "extra"));
    try std.testing.expectError(error.InvalidCancellationBaseline, checkCancellation(0, 0, "", ""));
    try std.testing.expectError(error.InvalidCancellationBaseline, checkCancellation(0, 1, cancellation_summary, ""));
    try std.testing.expectError(error.UnknownCancellationFault, checkCancellation(5, 1, "", ""));
    const line = "fastmath-cancellation kind=4 input=0 fault=3 actual=4270000000000001 expected=4270000000000000\n";
    try checkCancellation(3, 1, "", line);
    for ([_]S{
        "fault=3\n",
        "fastmath-cancellation kind=5 input=0 fault=3 actual=4270000000000001 expected=4270000000000000\n",
        "fastmath-cancellation kind=4 input=1 fault=3 actual=4270000000000001 expected=4270000000000000\n",
        "fastmath-cancellation kind=4 input=0 fault=3 actual=4270000000000002 expected=4270000000000000\n",
        "fastmath-cancellation kind=4 input=0 fault=3 actual=4270000000000001 expected=4270000000000002\n",
        line ++ "extra\n",
        line[0 .. line.len - 1],
    }) |bad| try std.testing.expectError(error.InvalidCancellationControl, checkCancellation(3, 1, "", bad));
    try std.testing.expectError(error.InvalidCancellationControl, checkCancellation(3, 1, "x", line));
    try std.testing.expectError(error.InvalidCancellationControl, checkCancellation(3, 0, "", line));
    try std.testing.expectError(error.InvalidCancellationControl, checkCancellation(3, -1, "", line));
    try std.testing.expectError(error.InvalidCancellationControl, checkCancellation(2, 1, "", line));
}
