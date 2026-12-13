//! Interpret the original optimizer fixture and the bytes each pipeline emits.
//! The provider verifies IR and runs passes. All expected values and execution
//! semantics live in the independent test modules.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const process = @import("vendor/process/src/root.zig");
const files = @import("vendor/test_support/src/files.zig");
const ir = @import("internal_ir.zig");
const cases = @import("internal_optimizer/cases.zig");
const faults = @import("internal_optimizer/faults.zig");
const S = []const u8;
const eq = std.mem.eql;

fn digest(text: S) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(text, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

fn report(out: *std.Io.Writer, stage: S, pipeline: S, index: usize, row: *const cases.Row, fault: ?faults.Fault) !void {
    const key = row.key;
    try out.print("optimizer-{s} pipeline={s} row={d} function={s} input={d} rebound={} fault={s} expected=", .{
        stage, pipeline, index, @tagName(key.function), key.input, key.rebound, if (fault) |f| @tagName(f) else "none",
    });
    try cases.expected(key).write(out, key);
    try out.writeAll(" actual=");
    try row.observed.write(out, key);
    try out.writeByte('\n');
}

const ordered_calls = "optimizer-witness pipeline={s} function=sccp_loop_argument ordered_calls=10 loop_counts=1,2,3,4\n";

fn nextObservation(lines: *std.mem.SplitIterator(u8, .scalar)) ?S {
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "optimizer-row ") or std.mem.startsWith(u8, line, "optimizer-witness ") or
            std.mem.startsWith(u8, line, "optimizer-control ")) return line;
    }
    return null;
}

fn requireObservation(lines: *std.mem.SplitIterator(u8, .scalar), expected: S) !void {
    const actual = nextObservation(lines) orelse return error.IncompleteOptimizerRows;
    if (!eq(u8, actual, std.mem.trimEnd(u8, expected, "\n"))) return error.WrongOptimizerRow;
}

// Reconstruct the rows from the oracle, so a copied summary cannot give
// credit for a missing observation, even if the IR hashes still match.
pub fn checkAuditRows(log: S) !void {
    var lines = std.mem.splitScalar(u8, log, '\n');
    var buf: [1024]u8 = undefined;
    for (cases.pipeline_names, 0..) |pipeline, version| {
        for (cases.keys, 0..) |key, i| {
            var writer = std.Io.Writer.fixed(&buf);
            const row = cases.Row{ .key = key, .observed = cases.expected(key) };
            try report(&writer, if (key.rebound) "witness" else "row", pipeline, i, &row, null);
            try requireObservation(&lines, writer.buffered());
        }
        const calls = try std.fmt.bufPrint(&buf, ordered_calls, .{pipeline});
        try requireObservation(&lines, calls);
        for (std.enums.values(faults.Fault)) |fault| {
            if (!fault.applies(version != 0)) continue;
            const row = fault.witness();
            for (cases.keys, 0..) |key, i| {
                if (!std.meta.eql(row.key, key)) continue;
                var writer = std.Io.Writer.fixed(&buf);
                try report(&writer, "control", pipeline, i, &row, fault);
                try requireObservation(&lines, writer.buffered());
                break;
            } else return error.MissingWitness;
        }
    }
    if (nextObservation(&lines) != null) return error.ExtraOptimizerRow;
}

// Recover the expanded order from this exact provider. Pair before/after
// events, including repeated pass names and no-ops, or leave it unresolved.
const Passes = struct {
    names: [128]S = undefined,
    len: usize = 0,

    fn parse(trace: S) !Passes {
        var passes = Passes{};
        var pending: ?S = null;
        var lines = std.mem.splitScalar(u8, trace, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "; before ")) {
                const name = line["; before ".len..];
                if (name.len == 0 or pending != null) return error.UnresolvedPass;
                pending = name;
            } else if (std.mem.startsWith(u8, line, "; after ")) {
                const name = pending orelse return error.UnresolvedPass;
                const after = line["; after ".len..];
                const end = std.mem.indexOfScalar(u8, after, ':') orelse return error.UnresolvedPass;
                if (!eq(u8, after[0..end], name) or passes.len == passes.names.len) return error.UnresolvedPass;
                passes.names[passes.len] = name;
                passes.len += 1;
                pending = null;
            }
        }
        if (pending != null or passes.len == 0) return error.UnresolvedPass;
        return passes;
    }
};

const Runner = struct {
    init: std.process.Init,
    compiler: S,
    original: S,
    work: S,
    out: *std.Io.Writer,

    fn command(self: Runner, stage: S, argv: []const S) ![]u8 {
        const result = try process.run(self.init.gpa, self.init.io, .{
            .spawn = .{ .argv = argv, .search_path = true, .environ_map = self.init.environ_map },
            .timeout_ms = 120_000,
            .stdout_limit = 2 * 1024 * 1024,
        });
        defer self.init.gpa.free(result.stderr);
        errdefer self.init.gpa.free(result.stdout);
        if (!result.success() or result.stderr.len != 0 or result.stdout.len == 0) {
            std.debug.print("optimizer-failure stage={s} outcome={s} termination={any} stderr={s}\n", .{ stage, @tagName(result.outcome), result.term, result.stderr });
            return error.UnexpectedCommandResult;
        }
        return result.stdout;
    }

    fn verify(self: Runner, text: S) !void {
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.work, .data = text });
        const result = try self.command("verification", &.{ self.compiler, "--emit=ir", "--passes=verify", self.work });
        self.init.gpa.free(result);
    }

    fn optimize(self: Runner, pipeline: S, limit: ?usize, trace: bool) ![]u8 {
        var option: [128]u8 = undefined;
        const passes = try std.fmt.bufPrint(&option, "--passes={s}", .{pipeline});
        if (trace) return self.command("trace", &.{ self.compiler, passes, "--trace", self.original });
        if (limit) |count| {
            var buf: [64]u8 = undefined;
            const stop = try std.fmt.bufPrint(&buf, "--pass-limit={d}", .{count});
            return self.command("prefix", &.{ self.compiler, passes, stop, self.original });
        }
        return self.command("optimization", &.{ self.compiler, passes, self.original });
    }

    /// Re-run every prefix from the same original bytes. The control changes
    /// only the return after instcombine, before LICM runs.
    fn diagnose(self: Runner, pipeline: S, final: S, inject: bool) !void {
        const a = self.init.gpa;
        const trace = try self.optimize(pipeline, null, true);
        defer a.free(trace);
        const passes = try Passes.parse(trace);
        const complete = try self.optimize(pipeline, passes.len, false);
        defer a.free(complete);
        if (!eq(u8, complete, final)) return error.UnresolvedPass;
        const input = try std.Io.Dir.cwd().readFileAlloc(self.init.io, self.original, a, .limited(1024 * 1024));
        defer a.free(input);
        var previous = try cases.evaluate(a, input, false);
        if (try cases.firstMismatch(&previous) != null) return error.NoGoodInput;
        for (passes.names[0..passes.len], 0..) |name, i| {
            const output = try self.optimize(pipeline, i + 1, false);
            defer a.free(output);
            const changed = if (inject and i == 1) try faults.Fault.bit32.mutate(a, output) else null;
            defer if (changed) |bytes| a.free(bytes);
            const text = changed orelse output;
            try self.verify(text);
            const current = try cases.evaluate(a, text, false);
            if (try cases.firstMismatch(&current)) |row| {
                if (inject) {
                    if (i != 1 or passes.len < 3 or !eq(u8, passes.names[0], "early-cse") or
                        !eq(u8, name, "instcombine") or !eq(u8, passes.names[2], "licm") or
                        try faults.Fault.bit32.check(&current) != row) return error.WrongPrefix;
                }
                try self.out.print("optimizer-prefix pipeline={s} injected={} pass_index={d} pass={s} previous={s}\n", .{
                    pipeline, inject, i + 1, name, if (i == 0) "original" else passes.names[i - 1],
                });
                try report(self.out, "last-good", pipeline, row, &previous[row], null);
                try report(self.out, "first-change", pipeline, row, &current[row], if (inject) .bit32 else null);
                return;
            }
            previous = current;
        }
        return error.UnresolvedPass;
    }

    fn controls(self: Runner, pipeline: S, text: S, folded: bool) !usize {
        const a = self.init.gpa;
        var count: usize = 0;
        for (std.enums.values(faults.Fault)) |fault| {
            if (!fault.applies(folded)) continue;
            errdefer std.debug.print("optimizer-control-failure pipeline={s} fault={s}\n", .{ pipeline, @tagName(fault) });
            const changed = try fault.mutate(a, text);
            defer a.free(changed);
            try self.verify(changed);
            const rows = try cases.evaluate(a, changed, folded);
            const i = try fault.check(&rows);
            if (fault == .bit32) {
                try faults.proveLegacyMiss(a, changed);
                try self.out.print("optimizer-legacy pipeline={s} truncated=1 full=4294967297\n", .{pipeline});
            }
            try report(self.out, "control", pipeline, i, &rows[i], fault);
            count += 1;
        }
        return count;
    }

    fn run(self: Runner, source: S) !void {
        var covered = cases.Coverage{};
        var count: usize = 0;
        for (cases.pipeline_names, 0..) |pipeline, index| {
            errdefer std.debug.print("optimizer-failure pipeline={s} replay='zig build test-optimizer-internal'\n", .{pipeline});
            const folded = index != 0;
            const text = if (folded) try self.optimize(pipeline, null, false) else source;
            defer if (folded) self.init.gpa.free(text);
            try self.out.print("optimizer-ir pipeline={s} sha256={s}\n", .{ pipeline, digest(text) });
            try self.verify(text);
            const rows = cases.evaluate(self.init.gpa, text, folded) catch |err| {
                std.debug.print("optimizer-failure stage=interpretation reason={s}\n", .{@errorName(err)});
                return err;
            };
            if (try cases.firstMismatch(&rows)) |i| {
                try report(self.out, "mismatch", pipeline, i, &rows[i], null);
                if (folded) self.diagnose(pipeline, text, false) catch |err| {
                    try self.out.print("optimizer-prefix pipeline={s} pass=unresolved reason={s}\n", .{ pipeline, @errorName(err) });
                };
                return error.WrongAnswer;
            }
            try covered.accept(pipeline, &rows);
            for (&rows, 0..) |*row, i| {
                try report(self.out, if (row.key.rebound) "witness" else "row", pipeline, i, row, null);
            }
            try self.out.print(ordered_calls, .{pipeline});
            count += try self.controls(pipeline, text, folded);
            if (index == 1) try self.diagnose(pipeline, text, true);
            try self.out.flush();
        }
        try covered.finish();
        if (count != 19) return error.IncompleteControls;
        try self.out.print("summary optimizer-internal functions=17 versions=3 folded_functions=9 original_invocations=102 extra_checks=6 controls={d} prefix_controls=1 native_executions=0 exit=0\n", .{count});
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 1) return error.InvalidArgument;
    const compiler = try common.resolveZllvm(init);
    defer init.gpa.free(compiler);
    const temp = try workspace.initTemp(init, "internal_optimizer");
    var success = false;
    defer if (success) temp.deinit(init.gpa, init.io) else {
        std.debug.print("optimizer failure artifacts: {s}\n", .{temp.path});
        init.gpa.free(temp.path);
    };
    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const runner = Runner{
        .init = init,
        .compiler = compiler,
        .original = try temp.join(arena, "input.ll"),
        .work = try temp.join(arena, "candidate.ll"),
        .out = &stdout.interface,
    };
    errdefer runner.out.flush() catch {};
    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, ir.optimizer_fixture, arena, .limited(1024 * 1024));
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = runner.original, .data = source });
    const revision = init.environ_map.get("GITHUB_SHA") orelse init.environ_map.get("ZLLVM_REVISION") orelse "unrecorded";
    try runner.out.print("optimizer-run revision={s} origin=fixture fixture={s} input_sha256={s} provider_sha256={s} target=x86_64-linux-gnu mode=interpretation zig={s} replay='zig build test-optimizer-internal'\n", .{
        revision, ir.optimizer_fixture, digest(source), std.fmt.bytesToHex(try files.sha256(init.io, compiler), .lower), @import("builtin").zig_version_string,
    });
    try runner.run(source);
    try runner.out.flush();
    success = true;
}

test "prefix trace requires matched events and preserves repeated passes" {
    const p = try Passes.parse("; before a\n; after a: changed\n; before a\n; after a: unchanged\n");
    try std.testing.expectEqual(2, p.len);
    try std.testing.expectError(error.UnresolvedPass, Passes.parse("; before a\n; after b: unchanged\n"));
    try std.testing.expectError(error.UnresolvedPass, Passes.parse("; before a\n"));
    try std.testing.expectError(error.UnresolvedPass, Passes.parse(""));
    _ = cases;
    _ = faults;
}
