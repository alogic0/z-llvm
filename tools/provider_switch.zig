const std = @import("std");
const val = @import("cohort_validation_support.zig");
const fixed_link = @import("validation/provider_switch_link.zig");
test {
    _ = @import("validation/provider_switch_elf.zig");
}
const u = val.common;
const Text = []const u8;

const perf = @import("validation/provider_switch_perf.zig");
const files = @import("validation/provider_switch_files.zig");

fn equal(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
const Work = struct {
    c: *u.Context,
    runner: *val.Runner,
    env: *const std.process.Environ.Map,
    out: Text,
    work: Text,
    executable: Text,
    binaries: [2]Text,

    fn checked(w: *Work, tag: Text, argv: []const Text, stdout: Text, timeout: u64) !u64 {
        const r = try w.runner.run(argv, try w.c.join(&.{ w.out, "commands", tag }), w.env, .{ .cwd = w.work, .timeout_ms = @intCast(timeout), .stdout_file = stdout });
        if (!r.completed or r.code != 0) return w.c.fail("failed command {s}, exit {d}", .{ tag, r.code });
        return r.wall_ns;
    }
    fn link(w: *Work) !void {
        const c = w.c;
        _ = try w.checked("prepare-link", &.{ w.executable, "prepare" }, "/dev/null", 30000);
        for ([_]Text{ "historical", "baseline", "candidate" }) |role| {
            const generated = try c.fmt("{s}/link/{s}.s", .{ w.work, role });
            const object = try c.fmt("{s}/link/{s}.o", .{ w.work, role });
            _ = try w.checked(try c.fmt("assemble-{s}", .{role}), &.{ "/usr/bin/as", "--64", "-I", try c.join(&.{ w.out, "link" }), "-o", object, generated }, "/dev/null", 10000);
            _ = try w.checked(try c.fmt("link-{s}", .{role}), &.{ "/usr/bin/ld", "-m", "elf_x86_64", "-T", try c.join(&.{ w.work, "link/fixed.ld" }), "--oformat=binary", "-o", try c.fmt("{s}/link/{s}.linked", .{ w.out, role }), object }, "/dev/null", 10000);
        }
        _ = try w.checked("verify-link", &.{ w.executable, "finish" }, "/dev/null", 30000);
    }
    fn extract(w: *Work) !void {
        const c = w.c;
        const extractor = "/usr/lib/llvm-22/bin/llvm-extract";
        const json = try c.read(try c.join(&.{ w.work, "extract.json" }));
        const args = (try std.json.parseFromSlice([]Text, c.a, json, .{})).value;
        if (args.len != 43 or !equal(args[0], extractor) or !equal(args[1], "-S") or !equal(args[2], "-o")) return error.CohortCommand;
        args[3] = try c.join(&.{ w.work, "cohort.ll" });
        _ = try w.checked("extract-original-cohort", args, "/dev/null", 180000);
        if (!equal(try files.digest(c, args[3]), "76f196afbfcf4d408b91e2f1650932de2c3c834a1344467752b25f032fa171b2")) return error.CohortHash;
        const current_header = try c.fmt("; ModuleID = '{s}'\n", .{args[3]});
        const original_header = try c.fmt("; ModuleID = '{s}'\n", .{c.env.get("SWITCH_HISTORICAL_COHORT").?});
        for (perf.cases) |case| {
            const fresh = try c.fmt("{s}/{s}.fresh.ll", .{ w.work, case.name });
            const dest = try c.fmt("{s}/{s}.ll", .{ w.work, case.name });
            _ = try w.checked(try c.fmt("extract-{s}", .{case.name}), &.{ extractor, "-S", try c.fmt("--func={s}", .{case.function}), "-o", fresh, args[3] }, "/dev/null", 30000);
            const raw = try c.read(fresh);
            if (!std.mem.startsWith(u8, raw, current_header)) return error.UnexpectedModuleId;
            const remainder = raw[current_header.len..];
            if (!std.mem.startsWith(u8, remainder, "source_filename = \"zig\"\n")) return error.UnexpectedSourceFilename;
            try c.write(dest, try std.mem.concat(c.a, u8, &.{ original_header, remainder }));
            if (!equal(try files.digest(c, dest), case.input)) return error.InputHash;
            try c.writeJson(try c.fmt("{s}/{s}-input.json", .{ w.out, case.name }), .{
                .fresh_sha256 = try files.digest(c, fresh),
                .historical_sha256 = case.input,
                .fresh_header = current_header,
                .historical_header = original_header,
                .unchanged_suffix_bytes = remainder.len,
            });
        }
    }
    fn measure(w: *Work, case: perf.Case) !void {
        const c = w.c;
        const ir = try c.fmt("{s}/{s}.ll", .{ w.work, case.name });
        const object = try c.join(&.{ w.work, "current.o" });
        const owner = try c.join(&.{ w.work, "current.owners" });
        const canon_obj = try c.fmt("{s}/products/{s}.o", .{ w.out, case.name });
        const canon_owner = try c.fmt("{s}/products/{s}.owners", .{ w.out, case.name });
        const limit = try c.fmt("--input-limit={d}", .{(try c.read(ir)).len + 1});
        var rows: std.ArrayList(perf.Row) = .empty;
        const modes = [_]Text{ "warm", "plain", "stat" };
        for (modes) |mode| {
            const rounds: usize = if (equal(mode, "warm")) 1 else 6;
            for (0..rounds) |round| {
                for (0..2) |pos| {
                    const k = (round + pos) % 2;
                    const role: Text = if (k == 0) "baseline" else "candidate";
                    const label = try c.fmt("{s}-{s}-{d}-{s}", .{ case.name, mode, round + 1, role });
                    const pmu_file = try c.fmt("{s}/pmu/{s}.csv", .{ w.out, label });
                    var argv: std.ArrayList(Text) = .empty;
                    if (equal(mode, "stat")) try argv.appendSlice(c.a, &.{ "/usr/bin/perf", "stat", "--no-big-num", "-x", ",", "-e", "{cycles:u,instructions:u}", "-o", pmu_file, "--" });
                    try argv.appendSlice(c.a, &.{ w.binaries[k], "--emit=obj", "--generic-cfg-selector", "--codegen-reachable", "--report-all-codegen-failures", "--target=x86_64-unknown-linux-gnu", limit, try c.fmt("--selection-owner-output={s}", .{owner}), ir });
                    const wall = try w.checked(label, argv.items, object, 30000);
                    const counts = if (equal(mode, "stat")) try perf.parseCounts(try c.read(pmu_file)) else null;
                    const object_hash = try files.digest(c, object);
                    const owner_hash = try files.digest(c, owner);
                    if (!equal(object_hash, case.object) or !equal(owner_hash, case.owner)) return c.fail("output identity for {s}", .{label});
                    if (rows.items.len == 0) {
                        try c.copy(object, canon_obj);
                        try c.copy(owner, canon_owner);
                    } else if (!equal(try c.read(object), try c.read(canon_obj)) or !equal(try c.read(owner), try c.read(canon_owner))) return error.OutputBytes;
                    try rows.append(c.a, .{ .label = label, .workload = case.name, .mode = mode, .round = round + 1, .position = pos, .role = role, .wall_ns = wall, .counts = counts, .input_sha256 = case.input, .object_sha256 = object_hash, .owners_sha256 = owner_hash });
                    try c.writeJson(try c.fmt("{s}/{s}-rows.json", .{ w.out, case.name }), rows.items);
                }
            }
        }
        try c.writeJson(try c.fmt("{s}/{s}-summary.json", .{ w.out, case.name }), try perf.summary(case, rows.items));
    }
};
fn recordInvocation(c: *u.Context, argv: []const Text) !void {
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const compiler = c.env.get("ZIG") orelse return error.MissingZig;
    const source = try c.join(&.{ c.root, "tools/provider_switch.zig" });
    const builder_hash = try files.digest(c, compiler);
    if (!equal(builder_hash, "7c61539af19fa4082c94848f1c2b57b89e76dc6cfd5bd4c57764c3caf8f82272")) return error.WrongZig;
    const Identity = struct { path: Text, resolved: Text, sha256: Text };
    var identities: std.ArrayList(Identity) = .empty;
    const paths = [_]Text{ argv[0], compiler, source, "tools/validation/provider_switch_run.sh", "tools/validation/provider_switch_link.zig", "tools/validation/provider_switch_files.zig", "tools/validation/provider_switch_elf.zig", "tools/validation/object_contract.zig", "tools/validation/provider_switch_perf.zig", "tools/validation/runner.zig" };
    const extra: []const Text = if (equal(argv[2], "report")) &.{} else if (equal(argv[2], "link")) &.{ "/usr/bin/as", "/usr/bin/ld" } else &.{ "/usr/bin/as", "/usr/bin/ld", "/usr/bin/perf", "/usr/bin/taskset", "/usr/lib/llvm-22/bin/llvm-extract" };
    for ([2][]const Text{ &paths, extra }) |group| {
        for (group) |path| {
            const resolved = try std.Io.Dir.cwd().realPathFileAlloc(c.io, try c.join(&.{path}), c.a);
            try identities.append(c.a, .{ .path = path, .resolved = resolved, .sha256 = try files.digest(c, resolved) });
        }
    }
    if (equal(argv[2], "measure")) {
        const batch = try c.join(&.{"local-state/validations/zig-object-emission-20261121/batch-01"});
        if (!equal(try files.digest(c, try c.join(&.{ batch, "provider-instruction-cost-01/measure-01/identities.txt" })), "2e49b842a5c0da05153c7442a5965d3ed3a144d98a03e1382905839967229571") or
            !equal(try files.digest(c, try c.join(&.{ batch, "provider-cost-screen-01/screen-02/commands.json" })), "1079118d41a84ec85035592df8279fcf42f57fedf1ae31e254bef028b3fb87eb")) return error.InvalidCohortProvenance;
    }
    try c.writeJson(try c.join(&.{ out, "native-invocation.json" }), .{
        .mode = argv[2],
        .input = argv[3],
        .input_sha256 = argv[4],
        .build_argv = [_]Text{ compiler, "build-exe", "-O", "ReleaseFast", source, try c.fmt("-femit-bin={s}", .{argv[0]}) },
        .tools = identities.items,
    });
}
pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    const argv = try init.minimal.args.toSlice(c.a);
    if (argv.len < 2) return error.ExpectedMode;
    if (equal(argv[1], "identity") and argv.len == 5) return recordInvocation(&c, argv);
    if (equal(argv[1], "report") and argv.len == 4)
        return perf.readback(&c, argv[2], argv[3], c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired);
    if (argv.len != 2) return error.InvalidArguments;
    const mode = std.meta.stringToEnum(enum { prepare, finish, link, measure }, argv[1]) orelse return error.InvalidMode;
    switch (mode) {
        .prepare => return fixed_link.prepare(&c),
        .finish => return fixed_link.finish(&c),
        .link, .measure => {},
    }
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    var r = val.Runner.init(&c, out);
    var env = try c.cleanEnvironment();
    try env.put("LC_ALL", "C");

    for ([_]Text{ "ZLLVM_RUN_ROOT", "ZLLVM_TEMP_ROOT", "SWITCH_ARCHIVED_PROVIDER", "SWITCH_ARCHIVED_OBJECT", "SWITCH_CANDIDATE_PROVIDER", "SWITCH_RANGE_INPUTS_SHA256" }) |key| try env.put(key, c.env.get(key).?);
    var w = Work{ .c = &c, .runner = &r, .env = &env, .out = out, .work = c.env.get("ZLLVM_TEMP_ROOT").?, .executable = argv[0], .binaries = .{ c.env.get("SWITCH_ARCHIVED_PROVIDER").?, c.env.get("SWITCH_CANDIDATE_PROVIDER").? } };
    try w.link();
    if (mode == .link) return;
    try w.extract();
    const pmu = try c.join(&.{ out, "pmu/control.csv" });
    _ = try w.checked("pmu-control", &.{ "/usr/bin/perf", "stat", "--no-big-num", "-x", ",", "-e", "{cycles:u,instructions:u}", "-o", pmu, "--", "/usr/bin/true" }, "/dev/null", 10000);
    _ = try perf.parseCounts(try c.read(pmu));
    for (perf.cases) |case| try w.measure(case);
    const proof = (try std.json.parseFromSlice(struct { baseline_executable_sha256: Text, candidate_executable_sha256: Text }, c.a, try c.read(try c.join(&.{ out, "link/proof.json" })), .{ .ignore_unknown_fields = true })).value;
    if (!equal(try files.digest(&c, w.binaries[0]), proof.baseline_executable_sha256) or !equal(try files.digest(&c, w.binaries[1]), proof.candidate_executable_sha256)) return error.FinalEmitterIdentity;
    try c.writeJson(try c.join(&.{ out, "completed.json" }), .{ .outcome = "verified", .warm = 4, .plain = 24, .grouped_pmu = 24, .baseline = proof.baseline_executable_sha256, .candidate = proof.candidate_executable_sha256, .link = try files.digest(&c, try c.join(&.{ out, "link/proof.json" })), .binop = try files.digest(&c, try c.join(&.{ out, "binop-summary.json" })), .unwind = try files.digest(&c, try c.join(&.{ out, "unwind-summary.json" })), .commands = try files.digest(&c, try c.join(&.{ out, "commands.json" })) });
}
