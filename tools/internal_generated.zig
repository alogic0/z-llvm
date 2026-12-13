//! Standalone, deterministic discovery checks. All expected values are derived
//! in this process, without using the compiler's evaluator or a reference build.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const ir = @import("internal_ir.zig");
const process = @import("vendor/process/src/root.zig");
const files = @import("vendor/test_support/src/files.zig");
const model = @import("internal_generated/program.zig");
const report = @import("internal_generated/report.zig");
const inputs = @import("internal_generated/driver.zig").inputs;
const Program = model.Program;
const S = []const u8;
const target = "--target=x86_64-unknown-linux-gnu";
const eq = std.mem.eql;

const Options = struct {
    seed: u32 = 0,
    count: u32 = 8,
    report_path: ?S = null,

    fn parse(args: []const S) !Options {
        var options = Options{};
        var seed_set = false;
        var count_set = false;
        var i: usize = 0;
        while (i < args.len) : (i += 2) {
            if (i + 1 >= args.len) return error.MissingArgument;
            if (eq(u8, args[i], "--seed") and !seed_set) {
                options.seed = try std.fmt.parseInt(u32, args[i + 1], 0);
                seed_set = true;
            } else if (eq(u8, args[i], "--count") and !count_set) {
                options.count = try std.fmt.parseInt(u32, args[i + 1], 10);
                if (options.count == 0 or options.count > 256) return error.InvalidCount;
                count_set = true;
            } else if (eq(u8, args[i], "--report") and options.report_path == null) {
                const path = args[i + 1];
                if (path.len == 0 or std.mem.startsWith(u8, path, "--")) return error.InvalidArgument;
                options.report_path = path;
            } else return error.InvalidArgument;
        }
        return options;
    }
};

fn sha256(text: S) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(text, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

const Progress = struct {
    stage: S = "generation",
    digest: ?[64]u8 = null,
};

// Count actual decoded instructions in the two input modules. A shorter
// spelling or a later optimization cannot satisfy the reduction control.
const Structure = struct {
    blocks: usize,
    branches: usize = 0,
    phis: usize = 0,
    calls: usize = 0,

    fn measure(a: std.mem.Allocator, source: S) !Structure {
        var module = try ir.Program.parse(a, source);
        defer module.deinit();
        var result = Structure{ .blocks = module.functions[module.probe].blocks.items.len };
        for (module.functions) |function| for (function.blocks.items) |block| {
            for (block.instructions.items) |ins| switch (ins.kind) {
                .jump => result.branches += 1,
                .phi => result.phis += 1,
                .call => result.calls += 1,
                else => {},
            };
        };
        return result;
    }

    fn smaller(self: Structure, before: Structure) bool {
        return self.branches < before.branches or self.phis < before.phis or self.calls < before.calls;
    }
};

const Mismatch = struct {
    stage: enum { interpretation, execution, optimizer, optimized_execution },
    row: usize,
    expected: i32,
    actual: i32,
};

fn expectedFor(spec: Program) [inputs.len]i32 {
    var answers: [inputs.len]i32 = undefined;
    for (inputs, 0..) |pair, i| answers[i] = spec.expected(pair);
    return answers;
}

fn interpret(a: std.mem.Allocator, source: S) ![inputs.len]i32 {
    var p = try ir.Program.parse(a, source);
    defer p.deinit();
    var answers: [inputs.len]i32 = undefined;
    for (inputs, 0..) |pair, i| answers[i] = try p.eval(pair.x, pair.y);
    return answers;
}

/// Require an exact transcript, including the arguments and final newline.
/// A malformed or incomplete run must never count as a successful fault test.
fn compare(text: S, expected: [inputs.len]i32, interpreted: [inputs.len]i32, fault: bool) !?Mismatch {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var mismatch: ?Mismatch = null;
    for (inputs, 0..) |pair, i| {
        const line = lines.next() orelse return error.ShortTranscript;
        var fields = std.mem.splitScalar(u8, line, ' ');
        const row = try std.fmt.parseInt(usize, fields.next() orelse return error.MissingInput, 10);
        const x = try std.fmt.parseInt(i32, fields.next() orelse return error.MissingInput, 10);
        const y = try std.fmt.parseInt(i32, fields.next() orelse return error.MissingInput, 10);
        const result = try std.fmt.parseInt(i32, fields.next() orelse return error.MissingValue, 10);
        if (fields.next() != null or row != i or x != pair.x or y != pair.y) return error.UnexpectedInput;
        var buf: [96]u8 = undefined;
        if (!eq(u8, line, try std.fmt.bufPrint(&buf, "{d} {d} {d} {d}", .{ i, x, y, result }))) return error.NonCanonicalRow;
        if (fault and result != interpreted[i]) return error.FaultControlMiscompiled;
        if (mismatch == null and result != expected[i]) {
            mismatch = .{ .stage = .execution, .row = i, .expected = expected[i], .actual = result };
        }
    }
    if ((lines.next() orelse return error.MissingNewline).len != 0 or lines.next() != null) return error.ExtraOutput;
    return mismatch;
}

const Owner = enum { composed_block, composed_cfg };
fn ownership(text: S, names: []const S) !Owner {
    var rows = std.mem.splitScalar(u8, text, '\n');
    if (!eq(u8, rows.next() orelse return error.NoOwner, "row_identity\tselection_owner") or names.len == 0) return error.NoOwner;
    var owner: Owner = undefined;
    for (names) |name| {
        var fields = std.mem.splitScalar(u8, rows.next() orelse return error.NoOwner, '\t');
        if (!eq(u8, fields.next() orelse return error.NoOwner, name)) return error.WrongOwnerName;
        owner = std.meta.stringToEnum(Owner, fields.next() orelse return error.NoOwner) orelse return error.Fallback;
        if (fields.next() != null) return error.ExtraOwner;
    }
    if ((rows.next() orelse return error.NoOwner).len != 0 or rows.next() != null) return error.ExtraOwner;
    return owner;
}

/// Count matching frame stores and reads across the call in AT&T assembly.
/// A reload of a different slot or a load after that slot was overwritten
/// cannot establish that a value was kept live.
fn savedSlots(probe: S) !usize {
    var slots: [64]S = undefined;
    var len: usize = 0;
    var called = false;
    var saved: usize = 0;
    var lines = std.mem.splitScalar(u8, probe, '\n');
    while (lines.next()) |line| {
        if (eq(u8, line, "\tcallq helper")) {
            called = true;
            continue;
        }
        if (!std.mem.startsWith(u8, line, "\tmovl ")) continue;
        var operands = std.mem.splitSequence(u8, line[6..], ", ");
        const src = operands.next() orelse continue;
        const dest = operands.next() orelse continue;
        const slot = if (std.mem.endsWith(u8, dest, "(%rsp)")) dest else src;
        if (!std.mem.endsWith(u8, slot, "(%rsp)")) continue;
        for (slots[0..len], 0..) |prev, i| {
            if (!eq(u8, prev, slot)) continue;
            if (called) {
                if (eq(u8, slot, src)) saved += 1;
                len -= 1;
                slots[i] = slots[len];
            }
            break;
        } else if (!called and eq(u8, slot, dest)) {
            if (len == slots.len) return error.TooManyFrameSlots;
            slots[len] = slot;
            len += 1;
        }
    }
    if (!called) return error.ExpectedHelperCall;
    return saved;
}

const Runner = struct {
    init: std.process.Init,
    zllvm: S,
    source: S,
    optimized: S,
    object: S,
    executable: S,
    owners: S,
    evidence: S,
    out: *std.Io.Writer,
    progress: ?*Progress = null,

    fn prepare(init: std.process.Init, temp: common.TempDir, zllvm: S, out: *std.Io.Writer) !Runner {
        const arena = init.arena.allocator();
        return .{
            .init = init,
            .zllvm = zllvm,
            .source = try temp.join(arena, "input.ll"),
            .optimized = try temp.join(arena, "optimized.ll"),
            .object = try temp.join(arena, "candidate.o"),
            .executable = try temp.join(arena, "probe"),
            .owners = try temp.join(arena, "owners.tsv"),
            .evidence = if (init.environ_map.get("ZLLVM_RUN_ROOT")) |root|
                try std.fs.path.join(arena, &.{ root, std.fs.path.basename(temp.path) })
            else
                temp.path,
            .out = out,
        };
    }

    fn at(self: Runner, stage: S) void {
        if (self.progress) |p| p.stage = stage;
    }

    fn command(self: Runner, stage: S, argv: []const S, rejection: ?struct { code: u8, diagnostic: S }) ![]u8 {
        const result = process.run(self.init.gpa, self.init.io, .{
            .spawn = .{ .argv = argv, .search_path = true, .environ_map = self.init.environ_map },
            .timeout_ms = if (eq(u8, stage, "execution")) 5000 else 120000,
            .stdout_limit = 2 * 1024 * 1024,
            .stderr_limit = 2 * 1024 * 1024,
        }) catch |err| {
            std.debug.print("generated-failure stage=runner command={s} reason={s}\n", .{ stage, @errorName(err) });
            return err;
        };
        defer self.init.gpa.free(result.stderr);
        errdefer self.init.gpa.free(result.stdout);
        const ok = if (rejection) |want|
            result.outcome == .completed and result.term == .exited and result.term.exited == want.code and
                result.stdout.len == 0 and eq(u8, std.mem.sliceTo(result.stderr, '\n'), want.diagnostic)
        else
            result.success() and result.stderr.len == 0;
        if (!ok) {
            std.debug.print("generated-failure stage={s} outcome={s} termination={any} stderr={s}\n", .{ stage, @tagName(result.outcome), result.term, result.stderr });
            switch (result.outcome) {
                .timed_out => return error.CommandTimedOut,
                .canceled => return error.CommandCanceled,
                .output_limit => return error.CommandOutputLimit,
                .completed => {},
            }
            if (result.term != .exited) return error.CommandCrashed;
            if (rejection != null) return error.ChangedRejection;
            if (result.term.exited != 0 and std.mem.indexOf(u8, result.stderr, "Unsupported") != null)
                return error.LostSupport;
            return error.UnexpectedCommandResult;
        }
        return result.stdout;
    }

    fn verify(self: Runner, path: S) !void {
        const text = try self.command("verification", &.{ self.zllvm, "--emit=ir", "--passes=verify", path }, null);
        defer self.init.gpa.free(text);
        if (text.len == 0) return error.MissingVerifiedIR;
    }

    fn optimizerRegressions(self: Runner) !void {
        const a = self.init.gpa;
        const cwd = std.Io.Dir.cwd();
        const original = try cwd.readFileAlloc(self.init.io, ir.optimizer_fixture, a, .limited(1024 * 1024));
        defer a.free(original);
        try self.verify(ir.optimizer_fixture);
        const checked = try ir.checkOptimizerIntegers(a, original, false);
        for ([_]S{ "--passes=early-cse,instcombine,licm,sccp,globalopt", "--passes=release-o3" }) |option| {
            const optimized = try self.command("optimization", &.{ self.zllvm, option, ir.optimizer_fixture }, null);
            defer a.free(optimized);
            try cwd.writeFile(self.init.io, .{ .sub_path = self.optimized, .data = optimized });
            try self.verify(self.optimized);
            if (try ir.checkOptimizerIntegers(a, optimized, true) != checked) return error.IncompleteCoverage;
            try self.out.print("optimizer-internal fixture={s} pipeline={s} folded_functions={} interpreted_functions={}\n", .{ ir.optimizer_fixture, option, checked, checked });
        }
    }

    fn inventoryC(self: Runner, fixture: S) !void {
        const a = self.init.gpa;
        const result = try process.run(a, self.init.io, .{
            .spawn = .{ .argv = &.{ self.zllvm, target, "--generic-cfg-selector", "--report-all-codegen-failures", "--emit=obj", fixture }, .environ_map = self.init.environ_map },
            .timeout_ms = 120000,
            .stdout_limit = 2 * 1024 * 1024,
            .stderr_limit = 2 * 1024 * 1024,
        });
        defer a.free(result.stdout);
        defer a.free(result.stderr);
        errdefer std.debug.print("generated-failure stage=lowering fixture={s} termination={any} stderr={s}\n", .{ fixture, result.term, result.stderr });
        if (result.outcome != .completed or result.term != .exited or result.term.exited != 1 or result.stdout.len != 0)
            return error.UnexpectedInventoryResult;
        try checkInventory(result.stderr);
        try self.out.print("generated-gap origin=c fixture={s} stage=lowering operation=phi widths=140,200,256 affected_functions=3 programs=1 diagnostic=UnsupportedCodegenControlFlow\n", .{fixture});
        try self.out.print("generated-gap origin=c fixture={s} stage=lowering operation=alloca widths=495 affected_functions=1 programs=1 diagnostic=UnsupportedCodegenControlFlow\n", .{fixture});
    }

    fn emit(self: Runner, path: S, names: []const S) !Owner {
        const a = self.init.gpa;
        const output = try std.fmt.allocPrint(a, "--selection-owner-output={s}", .{self.owners});
        defer a.free(output);
        // Clear an old sidecar so a successful but incomplete invocation fails.
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.owners, .data = "" });
        const bytes = try self.command("object", &.{ self.zllvm, target, "--generic-cfg-selector", "--emit=obj", output, path }, null);
        defer a.free(bytes);
        if (!std.mem.startsWith(u8, bytes, "\x7fELF")) return error.MissingObject;
        const manifest = try std.Io.Dir.cwd().readFileAlloc(self.init.io, self.owners, a, .limited(4096));
        defer a.free(manifest);
        const owner = try ownership(manifest, names);
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.object, .data = bytes });
        return owner;
    }

    fn checkCall(self: Runner, family: model.Family) !usize {
        const assembly = try self.command("assembly", &.{ self.zllvm, target, "--generic-cfg-selector", "--emit=asm", self.source }, null);
        defer self.init.gpa.free(assembly);
        const probe = std.mem.indexOf(u8, assembly, "\nprobe:\n") orelse return error.MissingProbe;
        if (family == .split_high and std.mem.indexOf(u8, assembly[0..probe], "\tcallq extract\n") == null) return error.ExpectedNestedCall;
        const count = try savedSlots(assembly[probe..]);
        if (count < @as(usize, if (family == .pressure) 2 else 1)) return error.ExpectedStackTrafficAcrossCall;
        return count;
    }

    fn linkRun(self: Runner, driver: S, optimized: bool) ![]u8 {
        self.at(if (optimized) "optimized_link" else "link");
        const a = self.init.gpa;
        const emit_arg = try std.fmt.allocPrint(a, "-femit-bin={s}", .{self.executable});
        defer a.free(emit_arg);
        const linked = try self.command("link", &.{ "zig", "build-exe", driver, self.object, "-O", "Debug", "-fno-llvm", "-fno-lld", "-fstrip", emit_arg }, null);
        defer a.free(linked);
        self.at(if (optimized) "optimized_execution" else "execution");
        return self.command("execution", &.{self.executable}, null);
    }

    fn run(self: Runner, spec: Program, source: S, replay: bool) !?Mismatch {
        const a = self.init.gpa;
        const expected = expectedFor(spec);
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.source, .data = source });
        self.at("verification");
        try self.verify(self.source);
        self.at("interpretation");
        const answers = interpret(a, source) catch |err| {
            std.debug.print("generated-failure stage=model seed={} family={s} diagnostic={s}\n", .{ spec.seed, @tagName(spec.family), @errorName(err) });
            return err;
        };
        if (!spec.fault) {
            for (answers, 0..) |value, i| {
                if (value != expected[i]) return .{ .stage = .interpretation, .row = i, .expected = expected[i], .actual = value };
            }
        }
        const functions = spec.functions();
        self.at("object");
        const owner = try self.emit(self.source, functions);
        self.at("assembly");
        const saved = if (spec.calls()) try self.checkCall(spec.family) else 0;
        const driver = "tools/internal_generated/driver.zig";
        const transcript = try self.linkRun(driver, false);
        defer a.free(transcript);
        if (try compare(transcript, expected, answers, spec.fault)) |mismatch| return mismatch;
        if (spec.fault) return error.MutationUndetected;

        self.at("optimization");
        const optimized = try self.command("optimization", &.{ self.zllvm, "--passes=release-o3", self.source }, null);
        defer a.free(optimized);
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.optimized, .data = optimized });
        self.at("optimized_verification");
        try self.verify(self.optimized);
        self.at("optimizer");
        const after = interpret(a, optimized) catch |err| {
            std.debug.print("generated-failure stage=model passes=release-o3 seed={} family={s} diagnostic={s}\n", .{ spec.seed, @tagName(spec.family), @errorName(err) });
            return err;
        };
        for (after, 0..) |value, i| {
            if (value != expected[i]) return .{ .stage = .optimizer, .row = i, .expected = expected[i], .actual = value };
        }
        self.at("optimized_object");
        const optimized_owner = try self.emit(self.optimized, functions);
        const second = try self.linkRun(driver, true);
        defer a.free(second);
        if (try compare(second, expected, after, false)) |mismatch| {
            var result = mismatch;
            result.stage = .optimized_execution;
            return result;
        }
        if (!replay) {
            if (spec.fixture()) |path| {
                try self.out.print("generated-historical fixture={s}", .{path});
            } else {
                try self.out.print("generated-row seed={}", .{spec.seed});
            }
            try self.out.print(" family={s} stage=execution mode=Debug passes=direct,release-o3 owner={s} optimized_owner={s} saved_slots={} inputs={} exit=0 ir_sha256={s} optimized_ir_sha256={s} output_sha256={s}\n", .{
                @tagName(spec.family), @tagName(owner), @tagName(optimized_owner), saved, inputs.len, sha256(source), sha256(optimized), sha256(transcript),
            });
            try self.out.flush();
        }
        return null;
    }

    fn save(self: Runner, name: S, source: S) !void {
        const dest = try std.fs.path.join(self.init.gpa, &.{ self.evidence, name });
        defer self.init.gpa.free(dest);
        try std.Io.Dir.cwd().createDirPath(self.init.io, self.evidence);
        const file = try std.Io.Dir.cwd().createFile(self.init.io, dest, .{ .exclusive = true });
        defer file.close(self.init.io);
        try file.writeStreamingAll(self.init.io, source);
    }

    // Give the second replay an unused directory, separate objects and two
    // empty Zig caches. Keep its lifetime within the original workspace.
    fn coldReplay(self: Runner, spec: Program, source: S, failure: Mismatch) !void {
        const a = self.init.arena.allocator();
        const temp = common.TempDir{ .path = try std.fs.path.join(a, &.{ std.fs.path.dirname(self.source).?, "replay" }) };
        try std.Io.Dir.cwd().createDir(self.init.io, temp.path, .default_dir);
        var env = try self.init.environ_map.clone(self.init.gpa);
        defer env.deinit();
        try env.put("ZIG_LOCAL_CACHE_DIR", try temp.join(a, "local-cache"));
        try env.put("ZIG_GLOBAL_CACHE_DIR", try temp.join(a, "global-cache"));
        var init = self.init;
        init.environ_map = &env;
        const cold = try Runner.prepare(init, temp, self.zllvm, self.out);
        const observed = try cold.run(spec, source, true) orelse return error.MismatchLost;
        if (!std.meta.eql(observed, failure)) return error.ChangedMismatch;
        const pair = inputs[failure.row];
        try self.out.print("generated-replay origin={s} caches=empty ir_sha256={s} stage={s} row={} x={} y={} expected={} actual={}\n", .{
            if (spec.fault) "control" else "generated", sha256(source), @tagName(failure.stage), failure.row, pair.x, pair.y, failure.expected, failure.actual,
        });
        try self.out.flush();
    }

    /// Reduce control flow and inline helpers before trying layer removal
    /// alone. Search only subsets of the original layers. Failed subprocesses
    /// and partial transcripts cannot stand in for a reproduced mismatch.
    fn reduce(self: Runner, spec: Program, original: S, failure: Mismatch) !bool {
        if (spec.fixture() != null) return false;
        const a = self.init.gpa;
        const before = try Structure.measure(a, original);
        var replay = self;
        replay.progress = null;
        for ([_]bool{ true, false }) |compact| {
            if (compact and !spec.canCompact()) continue;
            for ([_]u3{ 0, 1, 2, 4, 3, 5, 6, 7 }) |layers| {
                if (layers & spec.layers != layers or (!compact and layers == spec.layers)) continue;
                var smaller = spec;
                smaller.layers = layers;
                smaller.compact = compact;
                const candidate = try smaller.render(a);
                defer a.free(candidate);
                if (candidate.len >= original.len) continue;
                const after = try Structure.measure(a, candidate);
                if (compact and !after.smaller(before)) return error.MissingStructuralReduction;
                if (spec.fault and (spec.layers != 0 or before.blocks < 2 or after.blocks < 2 or !after.smaller(before)))
                    return error.InvalidReductionControl;
                const mismatch = try replay.run(smaller, candidate, true) orelse continue;
                if (!std.meta.eql(mismatch, failure)) continue;
                try replay.coldReplay(smaller, candidate, failure);
                if (!spec.fault) try self.save("generated-reduced.ll", candidate);
                try self.out.print("generated-reduction origin={s} original_bytes={} reduced_bytes={} blocks={}->{} branches={}->{} phis={}->{} calls={}->{}\n", .{
                    if (spec.fault) "control" else "generated", original.len, candidate.len, before.blocks, after.blocks, before.branches, after.branches, before.phis, after.phis, before.calls, after.calls,
                });
                try self.out.flush();
                return true;
            }
        }
        return false;
    }

    fn check(self: Runner, spec: Program) !void {
        const a = self.init.gpa;
        const source = if (spec.fixture()) |path|
            try std.Io.Dir.cwd().readFileAlloc(self.init.io, path, a, .limited(4096))
        else
            try spec.render(a);
        defer a.free(source);
        if (self.progress) |p| p.digest = sha256(source);
        errdefer std.debug.print("generated-case origin={s} family={s} source={s}\n", .{ if (spec.fault) "control" else if (spec.fixture() != null) "historical" else "generated", @tagName(spec.family), self.source });
        const result = self.run(spec, source, spec.fault) catch |err| {
            if (self.progress != null) try self.save("generated-failing.ll", source);
            return err;
        };
        const mismatch = result orelse {
            if (spec.fault) return error.MutationUndetected;
            return;
        };
        const pair = inputs[mismatch.row];
        if (spec.fault) {
            if (mismatch.stage != .execution or mismatch.row != 0 or mismatch.expected != -1013904223 or mismatch.actual != 1013904223)
                return error.WrongWitness;
        } else {
            std.debug.print("generated-mismatch origin={s} family={s} stage={s} row={} x={} y={} expected={} actual={}\n", .{ if (spec.fixture() != null) "historical" else "generated", @tagName(spec.family), @tagName(mismatch.stage), mismatch.row, pair.x, pair.y, mismatch.expected, mismatch.actual });
            try self.save("generated-failing.ll", source);
        }
        const reduced = try self.reduce(spec, source, mismatch);
        if (!spec.fault) return error.GeneratedMismatch;
        if (!reduced) return error.NoReduction;
        try self.out.print("generated-control signed-as-unsigned x={} y={} expected={} actual={} stage=execution neutral_pairs=0\n", .{ pair.x, pair.y, mismatch.expected, mismatch.actual });
    }

    // Only this path can publish a seed. Historical fixtures, the fault
    // control and its replays do not contribute to the requested range.
    fn generated(self: Runner, seed: u32, journal: report.Journal) ![64]u8 {
        const spec = Program.generate(seed);
        const family = @tagName(spec.family);
        try journal.record(.{ .seed_start = .{ .seed = seed, .family = family } });
        var progress = Progress{};
        var active = self;
        active.progress = &progress;
        active.check(spec) catch |err| {
            std.debug.print("generated-failure seed={} family={s} stage={s} diagnostic={s} replay='zig build test-generated-internal -- --seed {} --count 1'\n", .{
                seed, family, progress.stage, @errorName(err), seed,
            });
            try journal.record(.{ .seed_end = .{
                .seed = seed,
                .family = family,
                .status = .failed,
                .stage = progress.stage,
                .ir_sha256 = if (progress.digest) |*hash| hash else null,
                .diagnostic = @errorName(err),
            } });
            return err;
        };
        const hash = progress.digest.?;
        try journal.record(.{ .seed_end = .{
            .seed = seed,
            .family = family,
            .status = .passed,
            .stage = progress.stage,
            .ir_sha256 = &hash,
            .diagnostic = null,
        } });
        return hash;
    }

    fn suite(self: Runner, options: Options, journal: report.Journal) !void {
        try self.inventory();
        try self.optimizerRegressions();
        var digests = std.AutoHashMap([64]u8, u32).init(self.init.gpa);
        defer digests.deinit();
        for (0..options.count) |i| {
            const seed = options.seed +% @as(u32, @intCast(i));
            const digest = try self.generated(seed, journal);
            const entry = try digests.getOrPut(digest);
            if (entry.found_existing) {
                try self.out.print("generated-duplicate seed={} first_seed={} ir_sha256={s}\n", .{ seed, entry.value_ptr.*, digest });
            } else entry.value_ptr.* = seed;
        }
        try self.check(Program.retained(.alias));
        try self.check(Program.retained(.sext));
        var bad = Program.generate(0);
        bad.layers = 0;
        bad.fault = true;
        try self.check(bad);
        try self.out.print("summary generated-internal seed={} generated={} historical_executed=2 zig_samples_executed=1 programs_executed={} direct_observations={} release_o3_observations={} gap_groups=3 affected_c_functions=4 mutation_reduced=1 fallback_functions=0 local_fail=0 distinct_ir={} repeated_ir={}\n", .{
            options.seed, options.count, options.count + 3, (options.count + 2) * inputs.len + 5, (options.count + 2) * inputs.len, digests.count(), options.count - digests.count(),
        });
        try self.out.flush();
    }

    fn inventory(self: Runner) !void {
        const a = self.init.gpa;
        const scalable =
            \\define <vscale x 2 x i32> @bad(<vscale x 2 x i32> %x) {
            \\entry:
            \\  ret <vscale x 2 x i32> %x
            \\}
            \\
        ;
        try std.Io.Dir.cwd().writeFile(self.init.io, .{ .sub_path = self.source, .data = scalable });
        const parse = try self.command("parse", &.{ self.zllvm, "--emit=ir", "--passes=verify", self.source }, .{ .code = 1, .diagnostic = "error: InvalidFunctionHeader" });
        a.free(parse);
        try self.out.writeAll("generated-gap origin=controlled stage=parse operation=scalable-vector type=i32 diagnostic=InvalidFunctionHeader exit=1\n");

        // Both captures are read unchanged. The Zig fixture exports aliases
        // for the two private functions. The C fixture has a known rejection.
        const zig_sample = "test/zig/captured/tiny_scalar.ReleaseFast.x86_64.ll";
        try self.verify(zig_sample);
        const owner = try self.emit(zig_sample, &.{ "tiny_scalar.add", "tiny_scalar.sideEffectFree" });
        const transcript = try self.linkRun("tools/internal_generated/tiny_scalar.zig", false);
        defer a.free(transcript);
        if (!eq(u8, transcript, "0\n42\n-1\n2147483647\n-2147483648\n")) return error.TinyScalarMismatch;
        try self.out.print("generated-sample origin=zig fixture={s} stage=execution functions=2 owner={s} executed=1 observations=5\n", .{ zig_sample, @tagName(owner) });
        const c_sample = "test/real_programs/limb_intrinsics_reference_v262.ll";
        try self.verify(c_sample);
        const failure = try self.command("lowering", &.{ self.zllvm, target, "--generic-cfg-selector", "--emit=obj", c_sample }, .{
            .code = 2,
            .diagnostic = "codegen failed for function limb_intrinsics_140: error.UnsupportedCodegenControlFlow",
        });
        a.free(failure);
        try self.out.print("generated-first-rejection fixture={s} stage=lowering function=limb_intrinsics_140 diagnostic=UnsupportedCodegenControlFlow exit=2\n", .{c_sample});
        try self.inventoryC(c_sample);
        try self.out.flush();
    }
};

fn checkInventory(stderr: S) !void {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    inline for (.{ "140", "200", "256", "495" }, .{ "phi", "phi", "phi", "alloca" }) |bits, detail| {
        const expected = "zllvm-codegen-failure function=limb_intrinsics_" ++ bits ++ " diagnostic=UnsupportedCodegenControlFlow selector_tag=unsupported_type selector_detail=" ++ detail;
        if (!eq(u8, lines.next() orelse return error.MissingGap, expected)) return error.ChangedGap;
    }
    const summary = "summary zllvm-codegen-report-all target=x86_64-unknown-linux-gnu selected_functions=5 emitted_functions=1 failed_functions=4 first_failing_function=limb_intrinsics_140 first_failing_diagnostic=UnsupportedCodegenControlFlow first_failing_selector_tag=unsupported_type first_failing_selector_detail=phi local_fail=1";
    if (!eq(u8, lines.next() orelse return error.MissingSummary, summary) or
        !eq(u8, lines.next() orelse return error.MissingDiagnostic, "error: CodegenFunctionsFailed")) return error.ChangedGap;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const options = try Options.parse(args[1..]);
    const zllvm = try common.resolveZllvm(init);
    defer init.gpa.free(zllvm);
    const temp = try workspace.initTemp(init, "internal_generated");
    var success = false;
    defer if (success) temp.deinit(init.gpa, init.io) else {
        std.debug.print("generated failure artifacts: {s}\n", .{temp.path});
        init.gpa.free(temp.path);
    };
    var buffer: [4096]u8 = undefined;
    var stream = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const runner = try Runner.prepare(init, temp, zllvm, &stream.interface);
    const report_path = options.report_path orelse blk: {
        try std.Io.Dir.cwd().createDirPath(init.io, runner.evidence);
        break :blk try std.fs.path.join(arena, &.{ runner.evidence, "generated.ndjson" });
    };
    const journal = try report.Journal.create(init.io, report_path);
    defer journal.close();
    try journal.record(.{ .run_start = .{ .seed = options.seed, .count = options.count } });
    const revision = init.environ_map.get("GITHUB_SHA") orelse init.environ_map.get("ZLLVM_REVISION") orelse "unrecorded";
    try runner.out.print("generated-run revision={s} provider_sha256={s} zig={s} target=x86_64-linux-gnu replay='zig build test-generated-internal -- --seed {d} --count {d}'\n", .{
        revision, std.fmt.bytesToHex(try files.sha256(init.io, zllvm), .lower), @import("builtin").zig_version_string, options.seed, options.count,
    });
    if (options.report_path != null or init.environ_map.get("ZLLVM_RUN_ROOT") != null) {
        try runner.out.print("generated-report path={s}\n", .{report_path});
        try runner.out.flush();
    }
    runner.suite(options, journal) catch |err| {
        try journal.record(.{ .run_end = .{ .seed = options.seed, .count = options.count, .status = .failed } });
        return err;
    };
    try journal.record(.{ .run_end = .{ .seed = options.seed, .count = options.count, .status = .passed } });
    success = true;
}

test "seed and count are bounded, unambiguous and replayable" {
    const options = try Options.parse(&.{ "--seed", "0xffffffff", "--count", "4", "--report", "range.ndjson" });
    try std.testing.expectEqual(std.math.maxInt(u32), options.seed);
    try std.testing.expectEqual(4, options.count);
    try std.testing.expectEqualStrings("range.ndjson", options.report_path.?);
    try std.testing.expectError(error.InvalidArgument, Options.parse(&.{ "--report", "one", "--report", "two" }));
    try std.testing.expectError(error.InvalidArgument, Options.parse(&.{ "--report", "--count" }));
    try std.testing.expectError(error.InvalidArgument, Options.parse(&.{ "--seed", "7", "--seed", "7" }));
    try std.testing.expectError(error.MissingArgument, Options.parse(&.{"--seed"}));
    try std.testing.expectError(error.InvalidCount, Options.parse(&.{ "--count", "0" }));
    try std.testing.expectError(error.InvalidCount, Options.parse(&.{ "--count", "257" }));
}

test "structural reductions preserve answers without neutral pairs" {
    const a = std.testing.allocator;
    for ([_]u32{ 0, 1, 2, 3, 5, 0xfffffff8 }) |seed| {
        var spec = Program.generate(seed);
        spec.layers = 0;
        const original = try spec.render(a);
        defer a.free(original);
        const before = try Structure.measure(a, original);
        const expected = expectedFor(spec);
        try std.testing.expect(spec.canCompact());
        spec.compact = true;
        const reduced = try spec.render(a);
        defer a.free(reduced);
        const after = try Structure.measure(a, reduced);
        try std.testing.expect(reduced.len < original.len and after.smaller(before));
        try std.testing.expectEqualSlices(i32, &expected, &try interpret(a, reduced));
        try std.testing.expectEqual(1, spec.functions().len);
        if (before.calls != 0) try std.testing.expectEqual(0, after.calls);
        if (before.phis != 0) try std.testing.expectEqual(0, after.phis);
    }
}

test "removing neutral pairs alone cannot satisfy the structural control" {
    const a = std.testing.allocator;
    var spec = Program.generate(0);
    spec.fault = true;
    const original = try spec.render(a);
    defer a.free(original);
    spec.layers = 0;
    const plain = try spec.render(a);
    defer a.free(plain);
    const before = try Structure.measure(a, plain);
    try std.testing.expect(!before.smaller(try Structure.measure(a, original)));
    spec.compact = true;
    const reduced = try spec.render(a);
    defer a.free(reduced);
    const after = try Structure.measure(a, reduced);
    try std.testing.expect(after.blocks >= 2 and after.branches < before.branches and after.phis < before.phis);
    try std.testing.expectEqualSlices(i32, &try interpret(a, plain), &try interpret(a, reduced));
}

test "all typed families reproduce across edge inputs and reduced layers" {
    const a = std.testing.allocator;
    for ([_]u32{ 0, 8, 0xfffffff8 }) |first| for (0..8) |i| {
        var spec = Program.generate(first + @as(u32, @intCast(i)));
        const source = try spec.render(a);
        defer a.free(source);
        const replay = try Program.generate(spec.seed).render(a);
        defer a.free(replay);
        try std.testing.expectEqualStrings(source, replay);
        const expected = expectedFor(spec);
        try std.testing.expectEqualSlices(i32, &expected, &try interpret(a, source));
        spec.layers = 0;
        const reduced = try spec.render(a);
        defer a.free(reduced);
        try std.testing.expect(reduced.len < source.len);
        try std.testing.expectEqualSlices(i32, &expected, &try interpret(a, reduced));
    };
}

test "signed substitution remains observable after reduction" {
    var spec = Program.generate(0);
    spec.fault = true;
    for ([_]u3{ 7, 1, 0 }) |layers| {
        spec.layers = layers;
        const source = try spec.render(std.testing.allocator);
        defer std.testing.allocator.free(source);
        const actual = try interpret(std.testing.allocator, source);
        try std.testing.expectEqual(-1013904223, spec.expected(inputs[0]));
        try std.testing.expectEqual(1013904223, actual[0]);
    }
}

test "incomplete results and incorrect function sets cannot pass" {
    const expected = expectedFor(Program.generate(0));
    try std.testing.expectError(error.ShortTranscript, compare("0 -1 1 4", expected, expected, false));
    try std.testing.expectError(error.UnexpectedInput, compare("1 -1 1 4", expected, expected, false));
    try std.testing.expectError(error.FaultControlMiscompiled, compare("0 -1 1 4", expected, expected, true));
    const header = "row_identity\tselection_owner\n";
    const row = "probe\tcomposed_block\n";
    try std.testing.expectError(error.Fallback, ownership(header ++ "probe\tother\n", &.{"probe"}));
    try std.testing.expectError(error.ExtraOwner, ownership(header ++ row ++ row, &.{"probe"}));
    try std.testing.expectError(error.WrongOwnerName, ownership(header ++ row, &.{"helper"}));
}

test "pressure observation requires matching frame traffic around a call" {
    const store = "\tmovl %eax, 16(%rsp)\n";
    const reload = "\tmovl 16(%rsp), %ecx\n";
    const call = "\tcallq helper\n";
    try std.testing.expectError(error.ExpectedHelperCall, savedSlots(store ++ reload));
    try std.testing.expectEqual(1, try savedSlots(store ++ call ++ reload ++ reload));
    try std.testing.expectEqual(0, try savedSlots(store ++ call ++ store ++ reload));
    try std.testing.expectEqual(0, try savedSlots(store ++ call ++ "\tmovl 24(%rsp), %ecx\n"));
}
