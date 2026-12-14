//! Execute the other eight optimizer fixtures with the existing C harnesses.
//! Local runs never invoke LLVM tools. The audit uses the unadapted candidates.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const numeric = @import("internal_numeric.zig");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const S = []const u8;
const A = std.mem.Allocator;
const eq = std.mem.eql;
const Family = enum {
    adce_operands,
    optimizer_review_boundaries,
    symbol_spelling,
    reference_attributes,
    globaldce_references,
    reference_metadata,
    optimizer_checkpoint,
    numeric_local_names,

    fn pipelines(f: Family) []const S {
        return switch (f) {
            .adce_operands => &.{ "original", "adce", "release-o3" },
            .optimizer_review_boundaries => &.{ "original", "instcombine,dce", "release-o3" },
            .symbol_spelling => &.{ "original", "globaldce", "globalopt", "release-o3" },
            .reference_metadata, .reference_attributes => &.{ "original", "globaldce", "globalopt", "constmerge", "globalopt,constmerge,globaldce", "release-o3" },
            .globaldce_references => &.{ "original", "globaldce", "adce", "release-o3" },
            .optimizer_checkpoint => &.{ "original", "instcombine", "constmerge", "vector-combine", "release-o3" },
            .numeric_local_names => &.{ "original", "simplifycfg", "instcombine,dce,simplifycfg", "release-o3" },
        };
    }

    fn names(f: Family) []const S {
        return switch (f) {
            .adce_operands => &.{"adce_vector_result"},
            .optimizer_review_boundaries => &.{ "boundary_min", "boundary_max", "boundary_udiv127", "boundary_urem127", "boundary_udiv128", "boundary_alloca", "boundary_folded_alloca" },
            .symbol_spelling => &.{ "spelling_address", "spelling_alias_store_load", "spelling_escape_store_load", "spelling_read_constants", "spelling_reverse_store_load", "spelling_store_load" },
            .reference_attributes => &.{ "attribute_read_constant", "attribute_store_load", "attribute_helper", "attribute_call_chain", "attribute_alias_load", "attribute_merged_load" },
            .globaldce_references => &.{ "dce_leaf", "dce_alias_pointer", "dce_call_callback", "dce_read_array", "dce_read_expression" },
            .reference_metadata => &.{ "metadata_read_constant", "metadata_store_gep_load", "metadata_helper", "metadata_table_call", "metadata_alias_load", "metadata_constant_refs" },
            .optimizer_checkpoint => &.{ "checkpoint_global", "checkpoint_loop", "checkpoint_forward", "checkpoint_lane", "checkpoint_signed_lane", "checkpoint_bypass", "checkpoint_distinct", "checkpoint_shuffle", "checkpoint_shl", "checkpoint_lshr", "checkpoint_ashr" },
            .numeric_local_names => &.{ "numeric_order", "numeric_blocks", "numeric_implicit", "numeric_loop", "numeric_call", "numeric_switch", "numeric_jump", "numeric_address_only", "numeric_select", "quoted_select" },
        };
    }

    fn calls(f: Family) usize {
        return switch (f) {
            .adce_operands => 156,
            .optimizer_review_boundaries => 134,
            .symbol_spelling, .reference_attributes, .reference_metadata => 16 * 5,
            .globaldce_references => 5,
            .optimizer_checkpoint => 1640,
            .numeric_local_names => 160,
        };
    }

    fn expected(f: Family, a: A) !S {
        var text = std.Io.Writer.Allocating.init(a);
        defer text.deinit();
        const out = &text.writer;
        switch (f) {
            .adce_operands => return "ok ADCE vector operands: 156 observations\n",
            .optimizer_review_boundaries => return "ok optimizer review boundaries: 7 functions, 134 observations\n",
            .globaldce_references => return "ok GlobalDCE references: 5 entry points\n",
            .optimizer_checkpoint => return "ok correctness checkpoint: 11 functions, 1640 observations, seed=5eed1234\n",
            .symbol_spelling => {
                const min = std.math.minInt(i32);
                const max = std.math.maxInt(i32);
                for ([_]i32{ min, min + 1, -1000000, -1024, -31, -1, 0, 1, 7, 17, 23, 29, 31, 1000000, max - 1, max }, 0..) |x, i|
                    try out.print("{d} {d} {d} {d} {d} {d}\n", .{ i, x, x, x, x, 11 * 100 + 19 + 29 });
            },
            .reference_attributes, .reference_metadata => {
                for ([_]u32{ 0, 1, 7, 17, 23, 31, 1024, 1000000, 0x7ffffffe, 0x7fffffff, 0x80000000, 0x80000001, 0xffffffdf, 0xfffffffb, 0xfffffffe, 0xffffffff }, 0..) |x, i|
                    try out.print("{d} {d} {d} {d} {d} 14\n", .{ i, x +% 23, x, x +% 5, x });
            },
            .numeric_local_names => {
                for ([_]u32{ 0, 1, 2, 3, 7, 8, 31, 32, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff, 0x5a5a5a5a, 0xa5a5a5a5, 0x01234567, 0x89abcdef }, 0..) |x, i| {
                    const odd = x & 1 == 1;
                    const values = [_]u32{ (x ^ 7) +% 3, (x ^ 7) +% 3, x +% 1, x % 32, (x ^ 0xa5a5a5a5) +% 3, if (x == 0) 7 else 9, if (odd) 29 else 17, x +% 9, if (odd) 17 else 29, if (odd) 17 else 29 };
                    for (values, 0..) |v, j| try out.print("{d}:{d}:{x:0>8}\n", .{ i, j, v });
                }
            },
        }
        return text.toOwnedSlice();
    }
};

// The object writer accepts a direct address, but not all constant GEPs.
// Only substitute these exact, all-zero offsets in the known fixtures.
// An unexpected expression must stay visible as a failure.
fn directAddress(a: A, text: S, symbol: S, comptime table: bool) !S {
    const expr = try std.fmt.allocPrint(a, if (table) "getelementptr ([1 x ptr], ptr @{s}, i64 0, i64 0)" else "getelementptr (i32, ptr @{s}, i64 0)", .{symbol});
    if (std.mem.count(u8, text, expr) != 1) return error.UnexpectedAddressExpression;
    const name = try std.mem.concat(a, u8, &.{ "@", symbol });
    return std.mem.replaceOwned(u8, a, text, expr, name);
}

fn prepare(a: A, f: Family, text: S) !S {
    switch (f) {
        .numeric_local_names => return numeric.prepare(a, text),
        .globaldce_references => return directAddress(a, text, "dce_value", false),
        .reference_metadata => {
            const stored = try directAddress(a, text, "metadata_mutable", false);
            const called = try directAddress(a, stored, "metadata_callbacks", true);
            return directAddress(a, called, "metadata_a", false);
        },
        .optimizer_checkpoint => {
            var result = try directAddress(a, text, "checkpoint.a", false);
            // Out-of-range i8 literals denote their low eight bits. Restrict
            // this adaptation to the three immediate shifts in this fixture.
            for ([_]S{ "shl i8 1", "lshr i8 -128", "ashr i8 -4" }, [_]i32{ 256, 257, -255 }) |op, value| {
                const old = try std.fmt.allocPrint(a, " = {s}, {d}\n", .{ op, value });
                const bits: u8 = @truncate(@as(u32, @bitCast(value)));
                const new = try std.fmt.allocPrint(a, " = {s}, {d}\n", .{ op, bits });
                result = try std.mem.replaceOwned(u8, a, result, old, new);
            }
            return result;
        },
        else => return text,
    }
}

// Alter exactly one operand in the original module of each family. Require
// the diagnostic from the affected check, including on the Clang route.
const Fault = struct {
    before: S,
    after: S,
    diagnostic: S,

    fn init(f: Family) Fault {
        return switch (f) {
            .adce_operands => .{ .before = "add i32 %x, 3", .after = "add i32 %x, 2", .diagnostic = "adce_vector_result(x, index) ==" },
            .optimizer_review_boundaries => .{ .before = "@llvm.smin.i8(i8 255,", .after = "@llvm.smin.i8(i8 254,", .diagnostic = "boundary_min() == -1" },
            .symbol_spelling => .{ .before = "%b = load i32, ptr @\"\\30\"", .after = "%b = load i32, ptr @0", .diagnostic = "spelling_alias == x && constants == 1148" },
            .reference_attributes, .reference_metadata => .{ .before = "add i32 %x, 5", .after = "add i32 %x, 6", .diagnostic = "called == x +" },
            .globaldce_references => .{ .before = "ret i32 19", .after = "ret i32 18", .diagnostic = "dce_export() == 19" },
            .optimizer_checkpoint => .{ .before = "shl i8 1, 256", .after = "shl i8 1, 1", .diagnostic = "checkpoint_shl() == 1" },
            .numeric_local_names => .{ .before = "ret i32 17", .after = "ret i32 18", .diagnostic = "numeric local mismatch input=0 function=6" },
        };
    }

    fn mutate(f: Fault, a: A, text: S) !S {
        if (std.mem.count(u8, text, f.before) != 1) return error.AmbiguousFault;
        return std.mem.replaceOwned(u8, a, text, f.before, f.after);
    }
};

// Only an independent run emits an object and ownership digest immediately
// before each result. Consume the records in order, including the controls.
const IndependentLog = struct {
    rest: S,

    fn next(log: *IndependentLog) !S {
        const end = std.mem.indexOfScalar(u8, log.rest, '\n') orelse return error.IncompleteFixtureLog;
        const line = log.rest[0..end];
        log.rest = log.rest[end + 1 ..];
        return line;
    }

    fn hashField(field: S, prefix: S) bool {
        if (!std.mem.startsWith(u8, field, prefix) or field.len != prefix.len + 64) return false;
        for (field[prefix.len..]) |ch| if (!std.ascii.isHex(ch)) return false;
        return true;
    }

    fn init(text: S) !IndependentLog {
        var log = IndependentLog{ .rest = text };
        const prefix = "fixture-run revision=";
        const header = try log.next();
        if (!std.mem.startsWith(u8, header, prefix) or !std.mem.endsWith(u8, text, summary)) return error.IncompleteFixtureLog;
        var fields = std.mem.splitScalar(u8, header[prefix.len..], ' ');
        if (fields.next().?.len == 0 or !hashField(fields.next() orelse "", "provider=") or
            !eq(u8, fields.rest(), "zig=" ++ @import("builtin").zig_version_string ++ " audit=false target=x86_64-linux-gnu"))
            return error.InvalidFixtureHeader;
        return log;
    }

    fn match(log: *IndependentLog, name: S, pass: S, row: S) !void {
        var buf: [160]u8 = undefined;
        const prefix = try std.fmt.bufPrint(&buf, "fixture-object case={s} pipeline={s} ", .{ name, pass });
        const object = try log.next();
        if (!std.mem.startsWith(u8, object, prefix)) return error.MissingNativeObject;
        var fields = std.mem.splitScalar(u8, object[prefix.len..], ' ');
        if (!hashField(fields.next().?, "object=") or !hashField(fields.rest(), "owners=")) return error.InvalidObjectDigests;
        if (!eq(u8, try log.next(), row)) return error.MissingOrChangedCandidate;
    }

    fn finish(log: IndependentLog) !void {
        if (!eq(u8, log.rest, summary)) return error.IncompleteFixtureLog;
    }
};

fn checkOwners(c: *u.Context, family: Family, text: S) !void {
    // The direct return of an alias address still uses the structural
    // selector. Pin this single exception and check the four other owners.
    if (family == .globaldce_references) {
        const expected =
            "row_identity\tselection_owner\n" ++
            "dce_alias_pointer\tstructural_fallback\n" ++
            "dce_call_callback\tcomposed_block\n" ++
            "dce_leaf\tcomposed_block\n" ++
            "dce_read_array\tcomposed_block\n" ++
            "dce_read_expression\tcomposed_block\n";
        if (!eq(u8, text, expected)) return error.UnexpectedAliasOwners;
        return;
    }
    try @import("validation/native_canaries.zig").owners(c, text, family.names());
}

const Suite = struct {
    c: *u.Context,
    runner: *Runner,
    env: *std.process.Environ.Map,
    tmp: S,
    compiler: S,
    audit_log: ?*IndependentLog,

    fn command(s: Suite, id: S, phase: S) !S {
        return s.c.fmt("{s}/{s}-{s}", .{ s.runner.output, id, phase });
    }

    fn path(s: Suite, id: S, ext: S) !S {
        return s.c.fmt("{s}/{s}.{s}", .{ s.tmp, id, ext });
    }

    fn observeFault(s: Suite, exe: S, stem: S, family: Family, diagnostic: S, want: S) !void {
        const c = s.c;
        const result = try s.runner.run(&.{exe}, stem, s.env, .{ .timeout_ms = 5000 });
        const stdout = try c.read(try c.fmt("{s}.stdout", .{stem}));
        const stderr = try c.read(try c.fmt("{s}.stderr", .{stem}));
        if (family == .numeric_local_names) {
            const first_bad = std.mem.indexOf(u8, want, "0:6:") orelse return error.InvalidNumericTranscript;
            if (result.completed and result.code == 1 and eq(u8, stdout, want[0..first_bad]) and
                eq(u8, stderr, try c.fmt("{s}\n", .{diagnostic}))) return;
        } else if (!result.completed and result.code == -6 and stdout.len == 0 and
            std.mem.indexOf(u8, stderr, "Assertion") != null and std.mem.indexOf(u8, stderr, diagnostic) != null) return; // SIGABRT
        return c.fail("wrong fault result in {s}, expected {s}", .{ stem, diagnostic });
    }

    fn execute(s: Suite, family: Family, pass: S, want: S) !bool {
        const c = s.c;
        const name = @tagName(family);
        const id = try c.fmt("{s}-{s}", .{ name, pass });
        const src = try c.fmt("test/opt/inputs/{s}.ll", .{name});
        const harness = try c.fmt("test/opt/{s}_harness.c", .{name});
        const control = eq(u8, pass, "control");
        const fault = Fault.init(family);
        const input = if (eq(u8, pass, "original")) src else if (control) blk: {
            const ll = try s.path(id, "ll");
            try c.write(ll, try fault.mutate(c.a, try c.read(src)));
            break :blk ll;
        } else blk: {
            const ll = try s.path(id, "ll");
            try s.runner.requireOutput(&.{ s.compiler, try c.fmt("--passes={s}", .{pass}), src }, try s.command(id, "optimize"), s.env, ll);
            break :blk ll;
        };
        const check = try s.command(id, "verify");
        const exe = try s.path(id, "exe");
        if (s.audit_log == null) try s.runner.require(&.{ s.compiler, "--passes=verify", input }, check, s.env);
        const source = try c.read(input);
        const adapted = try prepare(c.a, family, source);
        const derived = !eq(u8, source, adapted);
        const outcome = if (control) try c.fmt("caught={s}", .{fault.diagnostic}) else try c.fmt("observations={d} stdout={s} exit=0", .{ family.calls(), try u.digestBytes(c.a, want) });
        const row = try c.fmt("fixture-{s} case={s} pipeline={s} input={s} candidate={s} harness={s} derived={} native_ir={s} {s}", .{ if (control) "control" else "result", name, pass, try c.digest(src), try u.digestBytes(c.a, source), try c.digest(harness), derived, try u.digestBytes(c.a, adapted), outcome });
        if (s.audit_log) |log| {
            try log.match(name, pass, row);
            try s.runner.require(&.{ "opt-22", "-passes=verify", "-disable-output", input }, check, s.env);
            try s.runner.require(&.{ "clang-22", "-Wno-override-module", if (eq(u8, pass, "original")) "-O2" else "-O0", input, harness, "-o", exe }, try s.command(id, "clang"), s.env);
        } else {
            const native_input = if (derived) blk: {
                const path_ir = try s.path(id, "derived.ll");
                try c.write(path_ir, adapted);
                try s.runner.require(&.{ s.compiler, "--passes=verify", path_ir }, try s.command(id, "verify-derived"), s.env);
                break :blk path_ir;
            } else input;
            const obj = try s.path(id, "o");
            const owners = try s.command(id, "owners.tsv");
            try s.runner.requireOutput(&.{ s.compiler, "--generic-cfg-selector", "--codegen-reachable", "--emit=obj", "--target=x86_64-unknown-linux-gnu", try c.fmt("--selection-owner-output={s}", .{owners}), native_input }, try s.command(id, "emit"), s.env, obj);
            try checkOwners(c, family, try c.read(owners));
            try s.runner.require(&.{ "gcc", "-O2", "-UNDEBUG", "-no-pie", "-Wl,-z,noexecstack", harness, obj, "-o", exe }, try s.command(id, "gcc"), s.env);
            try c.print("fixture-object case={s} pipeline={s} object={s} owners={s}\n", .{ name, pass, try c.digest(obj), try c.digest(owners) });
        }
        const stem = try s.command(id, "run");
        if (control) try s.observeFault(exe, stem, family, fault.diagnostic, want) else try s.runner.observe(exe, &.{}, 0, want, stem, s.env);
        try c.print("{s}\n", .{row});
        return derived;
    }

    fn run(s: Suite) !void {
        const c = s.c;
        const audit = s.audit_log != null;
        if (!audit) {
            const macros = try c.capture(&.{ "gcc", "-dM", "-E", "-x", "c", "/dev/null" });
            if (std.mem.indexOf(u8, macros, "#define __GNUC__ ") == null or std.mem.indexOf(u8, macros, "#define __clang__ ") != null) return error.ExpectedGcc;
        }
        try c.print("fixture-run revision={s} provider={s} zig={s} audit={} target=x86_64-linux-gnu\n", .{ c.env.get("GITHUB_SHA") orelse c.env.get("ZLLVM_REVISION") orelse "unrecorded", try c.digest(s.compiler), @import("builtin").zig_version_string, audit });
        var total: usize = 0;
        var programs: usize = 0;
        var derived: usize = 0;
        for (std.enums.values(Family)) |family| {
            const want = try family.expected(c.a);
            for (family.pipelines()) |pass| {
                errdefer std.debug.print("fixture failed case={s} pipeline={s}\n", .{ @tagName(family), pass });
                derived += @intFromBool(try s.execute(family, pass, want));
                total += family.calls();
                programs += 1;
            }
            errdefer std.debug.print("control failed case={s}\n", .{@tagName(family)});
            _ = try s.execute(family, "control", want);
        }
        if (programs != 35 or total != 11010 or derived != 19) return error.IncompleteFixtureCoverage;
        if (s.audit_log) |log| try log.finish();
        try c.print("{s}", .{if (audit) "summary fixture-audit fixtures=8 programs=35 observations=11010 paired=35 controls=8\n" else summary});
    }
};
const summary = "summary fixture-internal fixtures=8 programs=35 observations=11010 direct=16 derived=19 controls=8\n";

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    try std.posix.setrlimit(.CORE, .{ .cur = 0, .max = 0 });
    const args = try u.Args.parse(c.a, (try init.minimal.args.toSlice(c.a))[1..], &.{"independent-log"}, &.{"audit"});
    if (args.flag("audit") != (args.get("independent-log") != null)) return error.ExpectedAuditAndLog;
    const compiler = try common.resolveZllvm(init);
    defer init.gpa.free(compiler);
    const temp = try workspace.initTemp(init, "optimizer_fixtures");
    var ok = false;
    defer if (ok) temp.deinit(init.gpa, init.io) else init.gpa.free(temp.path);
    const scratch = try c.join(&.{temp.path});
    const evidence = if (c.env.get("ZLLVM_RUN_ROOT")) |root| try c.newOutput(try c.join(&.{ root, std.fs.path.basename(scratch) })) else scratch;
    var runner = Runner.init(&c, evidence);
    var env = try c.cleanEnvironment();
    try env.put("LC_ALL", "C");
    var log: ?IndependentLog = if (args.get("independent-log")) |file| try IndependentLog.init(try c.read(file)) else null;
    const suite = Suite{ .c = &c, .runner = &runner, .env = &env, .tmp = scratch, .compiler = compiler, .audit_log = if (log) |*reader| reader else null };
    suite.run() catch |err| {
        std.debug.print("{s} (command records in {s})\n", .{ c.diagnostic orelse @errorName(err), evidence });
        return err;
    };
    ok = true;
}

test "a nonzero pointer offset cannot pass as the base address" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.UnexpectedAddressExpression, prepare(a, .globaldce_references, "ptr getelementptr (i32, ptr @dce_value, i64 1)"));
    try std.testing.expectEqualStrings("ptr @dce_value", try prepare(a, .globaldce_references, "ptr getelementptr (i32, ptr @dce_value, i64 0)"));
}

test "pair one native object and one complete result per candidate" {
    const digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const header = "fixture-run revision=test provider=" ++ digest ++ " zig=" ++ @import("builtin").zig_version_string;
    const local = header ++ " audit=false target=x86_64-linux-gnu\n";
    const object = "fixture-object case=f pipeline=p object=" ++ digest ++ " owners=" ++ digest ++ "\n";
    const row = "fixture-result candidate=a native_ir=b";
    const body = object ++ row ++ "\n";
    var valid = try IndependentLog.init(local ++ body ++ summary);
    try valid.match("f", "p", row);
    try valid.finish();
    try std.testing.expectError(error.IncompleteFixtureLog, IndependentLog.init(body ++ summary));
    try std.testing.expectError(error.InvalidFixtureHeader, IndependentLog.init(header ++ " audit=true target=x86_64-linux-gnu\n" ++ body ++ summary));
    var missing = try IndependentLog.init(local ++ row ++ "\n" ++ summary);
    try std.testing.expectError(error.MissingNativeObject, missing.match("f", "p", row));
    var malformed = try IndependentLog.init(local ++ "fixture-object case=f pipeline=p object=" ++ digest ++ " owners=ab\n" ++ row ++ "\n" ++ summary);
    try std.testing.expectError(error.InvalidObjectDigests, malformed.match("f", "p", row));
    var duplicate = try IndependentLog.init(local ++ object ++ body ++ summary);
    try std.testing.expectError(error.MissingOrChangedCandidate, duplicate.match("f", "p", row));
    var stale = try IndependentLog.init(local ++ body ++ summary);
    try std.testing.expectError(error.MissingOrChangedCandidate, stale.match("f", "p", row ++ "c"));
    var extra = try IndependentLog.init(local ++ body ++ body ++ summary);
    try extra.match("f", "p", row);
    try std.testing.expectError(error.IncompleteFixtureLog, extra.finish());
}

test {
    _ = numeric;
}
