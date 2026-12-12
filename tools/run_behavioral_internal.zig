//! The reference compiler is a separate, opt-in audit of the specifications.
const std = @import("std");
const common = @import("tool_common.zig");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const owners = @import("validation/native_canaries.zig").owners;
const workspace = @import("internal_workspace.zig");
const corpus = @import("behavioral_cases.zig");
const driver = @import("behavioral_driver.zig");
const models = @import("behavioral_models.zig");
const ir = @import("internal_ir.zig");
const Model = models.Model;
const S = []const u8;

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    const args = try u.Args.parse(c.a, (try init.minimal.args.toSlice(c.a))[1..], &.{"case"}, &.{"audit"});
    const compiler = try common.resolveZllvm(init);
    defer init.gpa.free(compiler);
    const dir = try workspace.initTemp(init, "behavioral");
    var success = false;
    defer if (success) dir.deinit(init.gpa, init.io) else {
        std.debug.print("behavioral failure artifacts {s}\n", .{dir.path});
        init.gpa.free(dir.path);
    };
    const scratch = try c.join(&.{dir.path});
    const evidence = if (c.env.get("ZLLVM_RUN_ROOT")) |root|
        try c.newOutput(try c.join(&.{ root, std.fs.path.basename(scratch) }))
    else
        scratch;
    var runner = Runner.init(&c, evidence);
    var suite = Suite{
        .c = &c,
        .runner = &runner,
        .scratch = scratch,
        .compiler = compiler,
        .audit = args.flag("audit"),
        .env = try c.cleanEnvironment(),
    };
    suite.run(args.get("case")) catch |err| {
        std.debug.print("{s} (commands in {s})\n", .{ c.diagnostic orelse @errorName(err), evidence });
        return err;
    };
    success = true;
}

const Suite = struct {
    c: *u.Context,
    runner: *Runner,
    scratch: S,
    compiler: S,
    audit: bool,
    env: std.process.Environ.Map,
    cases: usize = 0,
    functions: usize = 0,
    original: usize = 0,
    witnesses: usize = 0,
    optimized: usize = 0,
    controls: usize = 0,
    ir_controls: usize = 0,
    references: usize = 0,
    reference_faults: usize = 0,
    reference_misses: usize = 0,

    fn run(s: *Suite, selected: ?S) !void {
        const c = s.c;
        const start = std.Io.Clock.awake.now(c.io);
        try c.print("behavioral-internal target=x86_64-linux-gnu provider_sha256={s} audit={}\n", .{ try c.digest(s.compiler), s.audit });
        if (s.audit) {
            const version = try s.log("clang", "version");
            const result = try s.runner.run(&.{ "clang-22", "--version" }, version, &s.env, .{});
            if (!result.completed or result.code != 0 or
                std.mem.indexOf(u8, try c.read(try c.fmt("{s}.stdout", .{version})), "clang version 22.") == null)
                return c.fail("--audit requires clang-22 on PATH (exit {d})", .{result.code});
        }
        for (corpus.cases) |id| {
            if (selected) |name| if (!std.mem.eql(u8, name, id)) continue;
            try s.exercise(id, try Model.fixed(id), try c.fmt("test/behavioral/{s}.ll", .{id}));
        }
        for (corpus.seeds) |seed| {
            const id = try c.fmt("generated_{x}", .{seed});
            if (selected) |name| if (!std.mem.eql(u8, name, id)) continue;
            const path = try s.file(id, ".ll");
            try c.write(path, try corpus.generated(c.a, seed));
            try s.exercise(id, .{ .generated = seed }, path);
        }
        if (s.cases == 0) return error.UnknownCase;
        if (selected == null and (s.cases != 8 or s.functions != 10 or s.original != 6528 or s.witnesses != 6 or
            s.optimized != 6534 or s.controls != 24 or s.ir_controls != 2)) return error.IncompleteCoverage;
        if (s.audit) {
            if (s.references != s.original or s.reference_faults + s.reference_misses != s.controls) return error.IncompleteAudit;
            try c.print("behavioral-audit original_harness_faults={d} original_harness_misses={d} internal_faults={d} internal_misses=0\n", .{ s.reference_faults, s.reference_misses, s.controls });
        }
        const elapsed = std.Io.Clock.awake.now(c.io).nanoseconds - start.nanoseconds;
        try c.print("summary behavioral-internal cases={d} functions={d} harness_modes=3 original_observations={d} extra_observations={d} release_o3_observations={d} fault_controls={d} ir_controls={d} clang_observations={d} fallback_functions=0 elapsed_ms={d}\n", .{
            s.cases, s.functions, s.original, s.witnesses, s.optimized, s.controls, s.ir_controls, s.references, @divTrunc(elapsed, std.time.ns_per_ms),
        });
    }

    fn log(s: *Suite, stem: S, stage: S) !S {
        return s.c.fmt("{s}/{s}-{s}", .{ s.runner.output, stem, stage });
    }

    fn file(s: *Suite, stem: S, suffix: S) !S {
        return s.c.fmt("{s}/{s}{s}", .{ s.scratch, stem, suffix });
    }

    fn emit(s: *Suite, stem: S, input: S, names: []const S) !S {
        const c = s.c;
        const object = try s.file(stem, ".o");
        const manifest = try s.log(stem, "owners.tsv");
        const base = corpus.emitArgs(s.compiler, "--emit=obj", input);
        const args = base[0..4].* ++ [_]S{ try c.fmt("--selection-owner-output={s}", .{manifest}), input };
        try s.runner.requireOutput(&args, try s.log(stem, "emit"), &s.env, object);
        try owners(c, try c.read(manifest), names);
        return object;
    }

    fn interpret(s: *Suite, stem: S, input: S, model: Model) !void {
        const c = s.c;
        try s.runner.require(&.{ s.compiler, "--emit=ir", "--passes=verify", input }, try s.log(stem, "verify"), &s.env);
        const source = try c.read(input);
        var program = ir.Program.parse(c.gpa, source) catch |err|
            return c.fail("case={s} interpreter parse failed {s}", .{ stem, @errorName(err) });
        defer program.deinit();
        for (model.inputs()) |row| {
            const value = program.eval(row.x, row.y) catch |err|
                return c.fail("case={s} x={d} y={d} interpretation failed {s}", .{ stem, row.x, row.y, @errorName(err) });
            const expected = model.expected(row.x, row.y);
            if (value != expected) return c.fail("case={s} x={d} y={d} model={d} interpreter={d}", .{ stem, row.x, row.y, expected, value });
        }
    }

    fn exercise(s: *Suite, id: S, model: Model, path: S) !void {
        const c = s.c;
        const names: []const S = if (model == .nested_calls) &.{ "leaf", "middle", "probe" } else &.{"probe"};
        const opt_id = try c.fmt("{s}-release-o3", .{id});
        const opt = try s.file(opt_id, ".ll");
        try s.interpret(id, path, model);
        try s.runner.requireOutput(&.{ s.compiler, "--passes=release-o3", path }, try s.log(id, "optimize"), &s.env, opt);
        try s.interpret(opt_id, opt, model);
        if (model == .arguments_branches) {
            try verifyOptimizerControls(c, try c.read(opt));
            s.ir_controls += 2;
        }
        const direct = try s.emit(id, path, names);
        const optimized = try s.emit(opt_id, opt, names);
        const fault = models.mutation(model);
        const broken_path = try s.file(id, ".fault.ll");
        try c.write(broken_path, try replaceOnce(c, try c.read(path), fault.before, fault.after));
        const broken = try s.emit(try c.fmt("{s}-fault", .{id}), broken_path, names);
        try c.print("behavioral-input case={s} original_sha256={s} release_o3_sha256={s} functions={d}\n", .{ id, try c.digest(path), try c.digest(opt), names.len });
        for (corpus.modes) |mode| {
            const stem = try c.fmt("{s}-{s}", .{ id, mode });
            const actual = try s.execute(stem, mode, direct, model, null);
            _ = try s.execute(try c.fmt("{s}-optimized", .{stem}), mode, optimized, model, null);
            _ = try s.execute(try c.fmt("{s}-fault", .{stem}), mode, broken, model, fault);
            if (s.audit) try s.compareClang(stem, mode, path, actual, broken, model);
            s.original += driver.originals.len;
            s.witnesses += model.inputs().len - driver.originals.len;
            s.optimized += model.inputs().len;
            s.controls += 1;
            try c.print("behavioral-row case={s} mode={s} inputs={d} fault={s} x={d} y={d} expected={d} wrong={d} detected=1\n", .{
                id, mode, model.inputs().len, fault.name, fault.witness.x, fault.witness.y, model.expected(fault.witness.x, fault.witness.y), fault.wrong,
            });
        }
        s.functions += names.len;
        s.cases += 1;
    }

    fn linkRun(s: *Suite, stem: S, mode: S, driver_path: S, object: S, nested: bool) !S {
        const c = s.c;
        const exe = try s.file(stem, ".exe");
        try s.runner.require(&.{ "zig", "build-exe", driver_path, object, "-O", mode, "-fno-llvm", "-fno-lld", "-fstrip", try c.fmt("-femit-bin={s}", .{exe}) }, try s.log(stem, "link"), &s.env);
        const run_log = try s.log(stem, "run");
        const args: []const S = if (nested) &.{ exe, "--nested" } else &.{exe};
        try s.runner.requireWithOptions(args, run_log, &s.env, .{ .timeout_ms = 5000 });
        if ((try c.read(try c.fmt("{s}.stderr", .{run_log}))).len != 0) return error.UnexpectedStderr;
        return c.read(try c.fmt("{s}.stdout", .{run_log}));
    }

    fn execute(s: *Suite, stem: S, mode: S, object: S, model: Model, fault: ?models.Fault) !S {
        const result = try s.linkRun(stem, mode, "tools/behavioral_driver.zig", object, model == .nested_calls);
        const mismatch = models.compare(model, result, fault) catch |err|
            return s.c.fail("case={s} invalid observation {s}", .{ stem, @errorName(err) });
        if (fault == null) if (mismatch) |m| {
            const row = model.inputs()[m.index];
            return s.c.fail("case={s} row={d} x={d} y={d} expected={d} observed={d}", .{ stem, m.index, row.x, row.y, m.expected, m.actual });
        };
        return result;
    }

    /// Use the original harness as a second, independent enumeration of inputs.
    fn compareClang(s: *Suite, stem: S, mode: S, fixture: S, actual: S, broken: S, model: Model) !void {
        const c = s.c;
        const reference = try s.file(stem, ".reference.o");
        try s.runner.require(&.{ "clang-22", "-Wno-override-module", corpus.clangOpt(mode), "-c", fixture, "-o", reference }, try s.log(stem, "clang"), &s.env);
        const text = try s.linkRun(try c.fmt("{s}-reference", .{stem}), mode, "test/behavioral/harness.zig", reference, false);
        var original = std.mem.splitScalar(u8, text, '\n');
        var checked = std.mem.splitScalar(u8, actual, '\n');
        for (driver.originals, 0..) |input, i| {
            const row = checked.next() orelse return error.MissingRow;
            const expected = original.next() orelse return error.MissingReference;
            const offset = std.mem.lastIndexOfScalar(u8, row, ' ') orelse return error.MissingValue;
            if (!std.mem.eql(u8, row[offset + 1 ..], expected))
                return c.fail("audit={s} row={d} x={d} y={d} reference={s} observed={s}", .{ stem, i, input.x, input.y, expected, row });
            s.references += 1;
        }
        if ((original.next() orelse return error.MissingNewline).len != 0 or original.next() != null) return error.ExtraReference;
        // Run the identical faulty candidate with the old input set. Only
        // nested_calls needs the additional +/- witnesses to distinguish it.
        const altered = try s.linkRun(try c.fmt("{s}-reference-fault", .{stem}), mode, "test/behavioral/harness.zig", broken, false);
        if (std.mem.count(u8, altered, "\n") != driver.originals.len) return error.IncompleteFaultRun;
        const missed = std.mem.eql(u8, text, altered);
        if (missed != (model == .nested_calls)) return c.fail("case={s} unexpected original harness fault result missed={}", .{ stem, missed });
        if (missed) s.reference_misses += 1 else s.reference_faults += 1;
    }
};

fn replaceOnce(c: *u.Context, source: S, from: S, to: S) !S {
    if (std.mem.count(u8, source, from) != 1) return c.fail("mutation requires one occurrence of '{s}'", .{from});
    return std.mem.replaceOwned(u8, c.a, source, from, to);
}

fn verifyOptimizerControls(c: *u.Context, source: S) !void {
    const comparison = try replaceOnce(c, source, "icmp slt i32 %x, 0", "icmp sgt i32 %x, 0");
    const phi = try replaceOnce(c, source, "[ %a, %neg ]", "[ %x, %neg ]");
    if (try ir.evaluate(c.gpa, comparison, -9, 0) != 536870910 or
        try ir.evaluate(c.gpa, phi, -9, 0) != -9) return error.OptimizerControlMissed;
}

test {
    _ = models;
    _ = ir;
}
