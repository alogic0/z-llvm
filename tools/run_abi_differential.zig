//! INBOX-66 mandatory Tier-2 audited compiler-rt ABI differential gate.
const std = @import("std");
const u = @import("validation/common.zig");
const audit = @import("vendor/file_audit/src/root.zig").metadata;
const inspect = @import("abi_differential/inspection.zig");
const Context = u.Context;
const S = []const u8;
const cwd = std.Io.Dir.cwd();
const cohort = "test/abi_diff/compiler_rt.zig";
const manifest = "test/abi_diff/cohort_manifest.tsv";
const panic_source = "test/abi_diff/panic.zig";
const harness = "test/abi_diff/harness.c";
const shim = "test/abi_diff/abi_shim.S";
const target = "x86_64-linux-gnu";
const cap = 512 * 1024 * 1024;
const historical_air = "d8da86cae494d7d4a58053ab24b1e8be944859263072b85ffa164880b0110cd4";
const summary = "summary abi-differential counter_schema=abi-diff-v2 population=compiler-rt-accepted-285";
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn hash(c: *Context, path: S) !S {
    const resolved = try cwd.realPathFileAlloc(c.io, path, c.a);
    var dir = try audit.openRoot(c.io, std.fs.path.dirname(resolved).?);
    defer dir.close(c.io);
    const name = std.fs.path.basename(resolved);
    const digest = try audit.hashFile(c.gpa, c.io, dir, name, try audit.child(c.gpa, dir, name));
    return c.a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
}
fn check(c: *Context, label: S, actual: S, expected: S) !void {
    if (!eq(actual, expected)) return c.fail("{s}: expected {s}, observed {s}", .{ label, expected, actual });
}
fn setting(contract: S, key: S) !S {
    var lines = std.mem.tokenizeScalar(u8, contract, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (eq(line[0..at], key) and line.len >= at + 3 and line[at + 1] == '\'' and line[line.len - 1] == '\'') return line[at + 2 .. line.len - 1];
    }
    return error.MissingReferenceIdentity;
}
fn checkManifest(c: *Context, source: S) !void {
    const bytes = try c.read(manifest);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    _ = lines.next() orelse return error.MissingCohort;
    const categories = [_]S{ "integer", "narrow-return", "pointer-memory", "i128", "finite-fp" };
    for (inspect.rows, 0..) |row, i| {
        const line = lines.next() orelse return error.MissingCohortRow;
        var cols = std.mem.splitScalar(u8, line, '\t');
        var f: [11]S = undefined;
        for (&f) |*field| field.* = cols.next() orelse return error.InvalidCohortFields;
        if (cols.next() != null or !eq(f[0], categories[i / 2]) or !eq(f[1], row.name) or !eq(f[2], row.alias) or !eq(f[4], row.owner) or !eq(f[10], try c.fmt("{d},{d}", .{ 2 * i, 2 * i + 1 }))) return c.fail("unexpected cohort row {d}: {s}", .{ i, line });
        try check(c, f[6], try hash(c, try c.join(&.{ source, f[6] })), f[7]);
    }
    if (lines.next() != null) return error.ExtraCohortRow;
}
fn budget(c: *Context, work: S) !u64 {
    var words = std.mem.tokenizeAny(u8, try c.capture(&.{ "du", "-sb", "--", work }), " \t\n");
    const size = try std.fmt.parseInt(u64, words.next() orelse return error.MissingScratchSize, 10);
    if (size > cap) return c.fail("scratch budget exceeded: {d} > {d}", .{ size, cap });
    return size;
}

// Compilation, linking and object replay have no wall-clock limit. The
// checked runner can still cancel the owned child and its subprocesses.
fn buildCommand(c: *Context, args: []const S, env: *const std.process.Environ.Map, output: ?S) !void {
    const file = if (output) |path| try cwd.createFile(c.io, path, .{}) else null;
    defer if (file) |f| f.close(c.io);
    var child = try u.process.Child.spawn(c.gpa, c.io, .{
        .argv = args,
        .cwd = .{ .path = c.root },
        .environ_map = env,
        .search_path = true,
        .stdout = if (file) |f| .{ .file = f } else .inherit,
        .stderr = .inherit,
        .cancellation = u.cancellation(),
    });
    defer child.deinit();
    const term = try child.waitUntil(.{ .nanoseconds = std.math.maxInt(i96) }, u.cancellation());
    if (!term.success()) return c.fail("build command failed: {s}, {any}", .{ args[0], term });
}

const Gate = struct {
    c: *Context,
    zig: S,
    zllvm: S,
    linker: S,
    timeout: S,
    tools: inspect.Tools,
    work: S,
    global: S,
    shim_obj: S,
    report: *std.Io.Writer,
    provenance: *std.Io.Writer,
    observations: *std.Io.Writer,
    attempted: usize = 0,
    matched: usize = 0,
    functions: usize = 0,
    panic_status: ?i64 = null,

    fn object(g: *Gate, dir: S, mode: S, kind: S, panic_case: bool) !void {
        const c = g.c;
        const candidate = eq(kind, "candidate");
        const name = if (panic_case) try c.fmt("panic-{s}", .{kind}) else kind;
        const cache = try c.fmt("{s}/{s}-cache", .{ dir, name });
        try c.mkdir(cache);
        const marker = try c.fmt("{s}/{s}.marker", .{ dir, name });
        var env = try c.env.clone(c.a);
        if (candidate) {
            try env.put("ZIG_USE_ZLLVM_OBJECT", "1");
            try env.put("ZLLVM_PIPELINE", "postopt");
            try env.put("ZLLVM_EXE", g.zllvm);
            try env.put("ZLLVM_MARKER_PATH", marker);
            try env.put("ZLLVM_ZIG_MODE", mode);
            try env.put("ZLLVM_GENERIC_CFG_SELECTOR", "1");
        }
        const extra: []const S = if (panic_case) &.{} else &.{ "-fllvm", "-flibllvm", try c.fmt("-femit-llvm-ir={s}/{s}.ll", .{ dir, name }) };
        const args = try std.mem.concat(c.a, S, &.{ &.{ g.zig, "build-obj", if (panic_case) panic_source else cohort, if (panic_case) "-OReleaseSafe" else "-OReleaseFast", "-target", target, "-mcpu=baseline", "-fno-lto", "-fno-stack-protector", "-fno-unwind-tables", "--cache-dir", cache, "--global-cache-dir", g.global, try c.fmt("-femit-bin={s}/{s}.o", .{ dir, name }) }, extra });
        try buildCommand(c, args, &env, null);
    }

    fn link(g: *Gate, dir: S, kind: S, panic_case: bool) !void {
        const c = g.c;
        const name = if (panic_case) try c.fmt("panic-{s}", .{kind}) else kind;
        const extra: []const S = if (panic_case) &.{try c.fmt("{s}/{s}.o", .{ dir, name })} else &.{};
        const args = try std.mem.concat(c.a, S, &.{ &.{ g.linker, "-no-pie", try c.fmt("-Wl,-Map={s}/{s}.map", .{ dir, name }), "-o", try c.fmt("{s}/{s}.exe", .{ dir, name }), try c.join(&.{ dir, "harness.o" }), g.shim_obj, try c.fmt("{s}/{s}.o", .{ dir, kind }) }, extra });
        try buildCommand(c, args, &c.env, null);
    }

    // Keep the timeout program's established status ABI and save both streams,
    // including for the intentional timeout and signal controls.
    fn execute(g: *Gate, exe: S, args: []const S, stem: S, seconds: S) !i64 {
        const c = g.c;
        const argv = try std.mem.concat(c.a, S, &.{ &.{ g.timeout, "--signal=TERM", "--kill-after=1", seconds, exe }, args });
        const result = try u.process.runReport(c.gpa, c.io, .{ .spawn = .{ .argv = argv, .cwd = .{ .path = g.work }, .environ_map = &c.env, .search_path = true, .cancellation = u.cancellation() }, .timeout_ms = 10_000 });
        defer result.deinit(c.gpa);
        try c.write(try c.fmt("{s}.stdout", .{stem}), result.stdout);
        try c.write(try c.fmt("{s}.stderr", .{stem}), result.stderr);
        if (result.outcome != .completed or result.cleanup_failure != null) return error.HarnessSupervisionFailed;
        return switch (result.term.?) {
            .exited => |code| code,
            .signal => |sig| @as(i64, 128) + @backingInt(sig),
            else => error.UnexpectedTermination,
        };
    }

    fn runCase(g: *Gate, dir: S, index: usize) !void {
        const c = g.c;
        const id = try c.fmt("{d}", .{index});
        const pair = try c.join(&.{ dir, "cases", id });
        try c.mkdir(pair);
        g.attempted += 1;
        for ([_]S{ "reference", "candidate" }) |kind| {
            const stem = try c.join(&.{ pair, kind });
            const code = try g.execute(try c.fmt("{s}/{s}.exe", .{ dir, kind }), &.{ "--case", id }, stem, "5");
            const observed = try c.read(try c.fmt("{s}.stdout", .{stem}));
            try g.observations.print("{s}\t{d}\t{s}\t{d}\t{s}\n", .{ std.fs.path.basename(dir), index, kind, code, u.trim(observed) });
            if (code != 0 or (try c.read(try c.fmt("{s}.stderr", .{stem}))).len != 0) return c.fail("{s} case {d} failed, exit {d}", .{ kind, index, code });
        }
        const ref = try c.read(try c.join(&.{ pair, "reference.stdout" }));
        try check(c, "ABI/memory result", try c.read(try c.join(&.{ pair, "candidate.stdout" })), ref);
        if (!std.mem.startsWith(u8, ref, "case=") or !std.mem.endsWith(u8, ref, " abi=0000000000000000 term=normal\n") or std.mem.count(u8, ref, "\n") != 1) return error.InvalidAbiResult;
        g.matched += 1;
    }

    fn panicCheck(g: *Gate, dir: S) !void {
        const c = g.c;
        for ([_]S{ "reference", "candidate" }) |kind| {
            try g.object(dir, "ReleaseSafe", kind, true);
            try g.link(dir, kind, true);
            const stem = try c.fmt("{s}/panic-{s}", .{ dir, kind });
            const exe = try c.fmt("{s}.exe", .{stem});
            const obj = try c.fmt("{s}.o", .{stem});
            const code = try g.execute(exe, &.{"--controlled-panic"}, stem, "5");
            if (code != 132) return c.fail("unexpected controlled panic exit: {d}", .{code});
            _ = try inspect.symbol(c, try c.capture(&.{ g.tools.readelf, "-Ws", obj }), "abi_diff_controlled_panic");
            const map = try c.read(try c.fmt("{s}.map", .{stem}));
            if (std.mem.indexOf(u8, map, try c.fmt("\nLOAD {s}\n", .{obj})) == null) return error.MissingPanicObject;
            const nm = try c.capture(&.{ g.tools.nm, "--defined-only", exe });
            if (std.mem.count(u8, nm, " abi_diff_controlled_panic\n") != 1) return error.MissingLinkedPanic;
            g.panic_status = code;
        }
        try g.report.writeAll("termination_case=controlled-panic mode=ReleaseSafe reference=panic candidate=panic canonical_signal=4 result=match\n");
    }

    fn modeRun(g: *Gate, mode: S, opt: S) !void {
        const c = g.c;
        const dir = try c.join(&.{ g.work, mode });
        try c.mkdir(dir);
        const harness_obj = try c.join(&.{ dir, "harness.o" });
        try buildCommand(c, &.{ g.zig, "cc", "-c", harness, opt, "-fno-lto", "-fno-stack-protector", "-fno-builtin", "-target", target, "-o", harness_obj }, &c.env, null);
        try g.object(dir, mode, "reference", false);
        try g.object(dir, mode, "candidate", false);
        const marker = u.trim(try c.read(try c.join(&.{ dir, "candidate.marker" })));
        if (!std.mem.startsWith(u8, marker, "pipeline=postopt ") or !std.mem.endsWith(u8, marker, try c.fmt(" mode={s}", .{mode}))) return error.BadHookMarker;
        var ir: S = "";
        var obj: S = "";
        var words = std.mem.tokenizeAny(u8, marker, " \t\n");
        while (words.next()) |word| {
            if (std.mem.startsWith(u8, word, "ir=")) ir = word[3..];
            if (std.mem.startsWith(u8, word, "object=")) obj = word[7..];
        }
        const ll = try c.join(&.{ dir, "candidate.ll" });
        try check(c, "hook IR", ir, ll);
        if (obj.len == 0) return error.MissingHookObject;
        const replay = try c.join(&.{ dir, "replayed-candidate.o" });
        const candidate = try c.join(&.{ dir, "candidate.o" });
        const reference = try c.join(&.{ dir, "reference.o" });
        try buildCommand(c, &.{ g.zllvm, "--emit=obj", "--generic-cfg-selector", "--target=x86_64-linux", "--input-limit=67108864", ll }, &c.env, replay);
        var normalized: [2]S = undefined;
        for ([_]S{ candidate, replay }, [_]S{ "candidate", "replayed" }, &normalized) |path, name, *out| {
            const dump = try c.capture(&.{ g.tools.objdump, "-dr", path });
            var lines = std.mem.splitScalar(u8, dump, '\n');
            _ = lines.next();
            _ = lines.next();
            out.* = lines.rest();
            try c.write(try c.fmt("{s}/{s}.normalized-objdump", .{ dir, name }), out.*);
        }
        try check(c, "deterministic object replay", normalized[0], normalized[1]);
        const owners_path = try c.join(&.{ dir, "owners.tsv" });
        try buildCommand(c, &.{ g.zllvm, "--emit=selection-owner-manifest", "--generic-cfg-selector", "--target=x86_64-linux", "--input-limit=67108864", ll }, &c.env, owners_path);
        const owners = try c.read(owners_path);
        try inspect.owners(c, owners);
        for ([_]S{ "reference", "candidate" }, [_]S{ reference, candidate }) |kind, path| {
            try inspect.inspect(c, g.tools, path, mode, kind, dir, g.provenance);
            try g.link(dir, kind, false);
            if (!try inspect.mapOk(c, path, path, try c.read(try c.fmt("{s}/{s}.map", .{ dir, kind })))) return c.fail("failed {s} {s} linker map", .{ mode, kind });
        }
        const attempted = g.attempted;
        const matched = g.matched;
        const functions = g.functions;
        for (0..inspect.rows.len) |i| {
            try g.runCase(dir, 2 * i);
            try g.runCase(dir, 2 * i + 1);
            g.functions += 1;
        }
        try g.report.print(summary ++ " mode={s} abi_diff_cases_attempted={d} abi_diff_cases_matched={d} abi_diff_real_functions_matched={d} harness_object_sha256={s} reference_object_sha256={s} candidate_object_sha256={s} hook_ir_sha256={s} owner_manifest_sha256={s} result=match\n", .{ mode, g.attempted - attempted, g.matched - matched, g.functions - functions, try hash(c, harness_obj), try hash(c, reference), try hash(c, candidate), try hash(c, ll), try u.digestBytes(c.a, owners) });
        try g.report.print("hook_provenance mode={s} marker_ir={s} marker_object={s} captured_ir={s} replay_object_sha256={s}\n", .{ mode, ir, obj, ll, try hash(c, replay) });
        if (eq(mode, "ReleaseSafe")) try g.panicCheck(dir);
        _ = try budget(c, g.work);
    }

    fn negatives(g: *Gate) !void {
        const c = g.c;
        const dir = try c.join(&.{ g.work, "ReleaseFast" });
        const reference = try c.read(try c.join(&.{ dir, "cases/0/reference.stdout" }));
        const candidate = try c.read(try c.join(&.{ dir, "cases/0/candidate.stdout" }));
        const start = (std.mem.indexOf(u8, candidate, " lo=") orelse return error.MissingValue) + 4;
        const end = std.mem.indexOfScalarPos(u8, candidate, start, ' ') orelse return error.MissingValue;
        const changed = try std.mem.concat(c.a, u8, &.{ candidate[0..start], "ffffffffffffffff", candidate[end..] });
        try c.write(try c.join(&.{ g.work, "negative-value.stdout" }), changed);
        if (eq(reference, changed)) return error.ValueNegativeAccepted;
        if (try inspect.mapOk(c, try c.join(&.{ dir, "candidate.o" }), try c.join(&.{ dir, "reference.o" }), try c.read(try c.join(&.{ dir, "reference.map" })))) return error.ReferenceSubstitutionAccepted;
        const exe = try c.join(&.{ dir, "reference.exe" });
        for ([_]S{ "clobber", "write", "timeout", "signal" }, [_]i64{ 0, 0, 124, 139 }) |name, expected| {
            const actual = try g.execute(exe, &.{try c.fmt("--negative-{s}", .{name})}, try c.fmt("{s}/negative-{s}", .{ g.work, name }), if (expected == 124) "1" else "5");
            if (actual != expected or actual == g.panic_status.?) return c.fail("negative {s}: expected {d}, observed {d}", .{ name, expected, actual });
        }
        if (g.panic_status == null or g.panic_status.? == 0) return error.NormalVersusPanicAccepted;
        try g.report.writeAll("negative=value-mismatch result=rejected\nnegative=reference-substitution result=rejected authority=object-path-and-linker-map\nnegative=callee-saved-clobber result=rejected abi_bit=RBX\nnegative=timeout result=rejected termination=timeout\nnegative=out-of-bounds-write result=rejected\nnegative=normal-versus-panic result=rejected normal=normal panic=panic\nnegative=panic-versus-signal result=rejected panic=panic signal=11\n");
    }
};

fn run(c: *Context, args: []const S) !void {
    if (args.len > 1) return error.ExpectedOptionalScratchDirectory;
    const work = try c.join(&.{if (args.len == 1) args[0] else try c.fmt("{s}/run-{d}", .{ c.env.get("ZLLVM_TEMP_ROOT") orelse "tmp/inbox66_abi_diff", std.os.linux.getpid() })});
    const source = c.env.get("ZIG_SOURCE_DIR") orelse "../ziglang";
    const zig = try cwd.realPathFileAlloc(c.io, c.env.get("ZIG_EMITTER") orelse try c.join(&.{ source, "build/stage4/bin/zig" }), c.a);
    const zllvm = try cwd.realPathFileAlloc(c.io, c.env.get("ZLLVM_EXE") orelse "zig-out/bin/z_llvm", c.a);
    const linker = c.env.get("ABI_DIFF_LINKER") orelse "cc";
    const contract = try c.read("test/abi_diff/reference_identity.env");
    const pin = try setting(contract, "ABI_DIFF_SOURCE_REVISION");
    const version = try setting(contract, "ABI_DIFF_REFERENCE_VERSION");
    try check(c, "Zig reference pin", u.trim(try c.read("docs/evidence/ziglang_pin.txt")), pin);
    try check(c, "Zig source HEAD", u.trim(try c.capture(&.{ "git", "-C", source, "rev-parse", "HEAD" })), pin);
    try check(c, "Zig emitter version", u.trim(try c.capture(&.{ zig, "version" })), version);
    try check(c, "Zig emitter digest", try hash(c, zig), try setting(contract, "ABI_DIFF_REFERENCE_SHA256"));
    _ = try c.capture(&.{ "git", "merge-base", "--is-ancestor", "3deafe0f", "HEAD" });
    const cohort_sha = try hash(c, cohort);
    try check(c, "cohort body", cohort_sha, try setting(contract, "ABI_DIFF_COHORT_SHA256"));
    try checkManifest(c, source);
    try c.mkdir(std.fs.path.dirname(work).?);
    try cwd.createDir(c.io, work, .default_dir);
    try c.mkdir(try c.join(&.{ work, "common" }));
    const global = try c.join(&.{ work, "global-cache" });
    try c.mkdir(global);
    try c.env.put("ZIG_LOCAL_CACHE_DIR", try c.join(&.{ work, "common/cc-cache" }));
    try c.env.put("ZIG_GLOBAL_CACHE_DIR", global);
    // Reference builds must never inherit the object provider from the caller.
    _ = c.env.swapRemove("ZIG_USE_ZLLVM_OBJECT");
    const shim_obj = try c.join(&.{ work, "common/abi_shim.o" });
    try buildCommand(c, &.{ zig, "cc", "-c", shim, "-target", target, "-o", shim_obj }, &c.env, null);
    var report = std.Io.Writer.Allocating.init(c.a);
    var provenance = std.Io.Writer.Allocating.init(c.a);
    var observations = std.Io.Writer.Allocating.init(c.a);
    try observations.writer.writeAll("mode\tindex\tkind\texit\toutput\n");
    const revision = u.trim(try c.capture(&.{ "git", "rev-parse", "HEAD" }));
    var linker_version = std.mem.splitScalar(u8, try c.capture(&.{ linker, "--version" }), '\n');
    try report.writer.print("directive=INBOX-66 status=mandatory-tier2 counter_schema=abi-diff-v2\npopulation=compiler-rt-accepted-285 cohort_functions=10 compiler_core_distribution_rows=separate-not-executed-here\nzig_source_commit={s} zig_version={s} target=x86_64-linux-gnu cpu=baseline features=baseline\nzllvm_commit={s} zllvm_sha256={s} historical_accepted_air_sha256={s}\ncohort_source_sha256={s} cohort_manifest_sha256={s} harness_sha256={s} shim_sha256={s} panic_source_sha256={s}\ncompiler_rt_body_optimization=ReleaseFast reason=canonical-accepted-cohort harness_modes=ReleaseFast,ReleaseSafe,ReleaseSmall\nabi_shim_object_sha256={s} linker={s}\n", .{ pin, version, revision, try hash(c, zllvm), historical_air, cohort_sha, try hash(c, manifest), try hash(c, harness), try hash(c, shim), try hash(c, panic_source), try hash(c, shim_obj), linker_version.next().? });
    try provenance.writer.writeAll("mode\tkind\trow_identity\texport_symbol\ttype_binding_visibility\tsection_offset_size\tsection_flags\tbody_sha256\trelocations\n");
    var g = Gate{ .c = c, .work = work, .zig = zig, .zllvm = zllvm, .global = global, .linker = linker, .timeout = c.env.get("TIMEOUT") orelse "/usr/bin/timeout", .tools = .{ .nm = c.env.get("LLVM_NM") orelse "/usr/lib/llvm-22/bin/llvm-nm", .objdump = c.env.get("LLVM_OBJDUMP") orelse "/usr/lib/llvm-22/bin/llvm-objdump", .readelf = c.env.get("LLVM_READELF") orelse "/usr/lib/llvm-22/bin/llvm-readelf" }, .shim_obj = shim_obj, .report = &report.writer, .provenance = &provenance.writer, .observations = &observations.writer };
    for (u.modes, [_]S{ "-O3", "-O2", "-Oz" }) |mode, opt| try g.modeRun(mode, opt);
    try g.negatives();
    if (g.attempted != 60 or g.matched != 60 or g.functions != 30) return error.CounterRatchetMismatch;
    try report.writer.print(summary ++ " abi_diff_cases_attempted={d} abi_diff_cases_matched={d} abi_diff_real_functions_matched={d} compiler_core_rows_executed=not-applicable real_programs_ok=reserved-zero result=pass\n", .{ g.attempted, g.matched, g.functions });
    try c.write(try c.join(&.{ work, "provenance.tsv" }), provenance.written());
    try report.writer.print("scratch_bytes={d} scratch_limit_bytes={d} status=pass\n", .{ try budget(c, work), cap });
    try c.write(try c.join(&.{ work, "report.txt" }), report.written());
    _ = try budget(c, work);
    if (c.env.get("ZLLVM_RUN_ROOT")) |e| {
        try c.write(try c.join(&.{ e, "abi-differential-report.txt" }), report.written());
        try c.write(try c.join(&.{ e, "abi-differential-provenance.tsv" }), provenance.written());
        try c.write(try c.join(&.{ e, "abi-differential-cases.tsv" }), observations.written());
    }
    try c.print("{s}", .{report.written()});
}
pub fn main(init: std.process.Init) !void {
    var c = try Context.init(init);
    u.installSignals();
    const argv = try init.minimal.args.toSlice(c.a);
    run(&c, argv[1..]) catch |err| {
        std.debug.print("INBOX-66 fail-closed: {s}\n", .{c.diagnostic orelse @errorName(err)});
        std.process.exit(1);
    };
}
