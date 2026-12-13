//! Execute the local side of the native registry against the pinned C drivers.
//! Each population gets one GCC driver and, where needed, one provider object.
const std = @import("std");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const canaries = @import("validation/native_canaries.zig");
const elf = @import("validation/object_contract.zig");
const S = []const u8;
const root = "test/real_programs/";
const manifest = root ++ "native_canaries.json";
const manifest_sha = "4da9079c270eaa07e0429653375bf7c38ae4237426524887c280fd2c8cba8133";

const Counts = struct {
    populations: usize = 0,
    runs: usize = 0,
    owners: usize = 0,
    observations: u64 = 0,
    guards: usize = 0,

    fn check(self: Counts, modes: usize, filtered: bool) !void {
        if (self.populations != (if (filtered) @as(usize, 1) else 237) or self.runs != self.populations * 2 * modes)
            return error.IncompletePopulation;
        if (!filtered and (self.owners != 23_196 * modes or self.observations != 40_288_636 * modes or self.guards != 12 * modes))
            return error.IncompleteRegistryCoverage;
    }
};

pub fn run(c: *u.Context, evidence: S, scratch: S, compiler: S, env: *const std.process.Environ.Map, mode: ?S, population: ?S) !void {
    const provider_sha = try c.digest(compiler);
    if (!std.mem.eql(u8, try c.digest(manifest), manifest_sha)) return error.NativeRegistryChanged;
    const registry = try canaries.load(c);
    const modes: []const S = if (mode) |m| &.{m} else &u.modes;
    var count: Counts = .{};
    for (registry) |entry| {
        const name = try u.str(entry, "population");
        if (population) |id| if (!std.mem.eql(u8, id, name)) continue;
        // Avoid keeping hundreds of object and command descriptions alive.
        var arena = std.heap.ArenaAllocator.init(c.gpa);
        defer arena.deinit();
        var local = c.*;
        local.a = arena.allocator();
        const logs = try local.join(&.{ evidence, name });
        const work = try local.join(&.{ scratch, name });
        try local.mkdir(logs);
        try local.mkdir(work);
        var row = Row{ .c = &local, .runner = Runner.init(&local, logs), .work = work, .compiler = compiler, .env = env };
        row.exercise(name, entry, modes, &count) catch |err| {
            try c.print("registry-failure population={s} logs={s} reason={s}\n", .{ name, logs, local.diagnostic orelse @errorName(err) });
            return err;
        };
        count.populations += 1;
    }
    if (count.populations == 0) return error.UnknownNativePopulation;
    try count.check(modes.len, population != null);
    if (!std.mem.eql(u8, provider_sha, try c.digest(compiler)) or !std.mem.eql(u8, manifest_sha, try c.digest(manifest))) return error.InputChanged;
    try c.print("summary native-registry populations={d} modes={d} executions={d} ownership_rows={d} observations={d} guard_checks={d} manifest_sha256={s}\n", .{
        count.populations, modes.len, count.runs, count.owners, count.observations, count.guards, manifest_sha,
    });
}

const Row = struct {
    c: *u.Context,
    runner: Runner,
    work: S,
    compiler: S,
    env: *const std.process.Environ.Map,

    fn log(row: *Row, name: S) !S {
        return row.c.join(&.{ row.runner.output, name });
    }

    fn emit(row: *Row, name: S, ir: S, flags: []const S) !S {
        const c = row.c;
        const object = try c.fmt("{s}/{s}.o", .{ row.work, name });
        const argv = try std.mem.concat(c.a, S, &.{
            &.{ row.compiler, "--emit=obj", "--generic-cfg-selector", "--target=x86_64-unknown-linux-gnu" },
            flags,
            &.{ try c.fmt("--selection-owner-output={s}/{s}.tsv", .{ row.runner.output, name }), ir },
        });
        try row.runner.requireWithOptions(argv, try row.log(name), row.env, .{ .timeout_ms = 1_200_000, .stdout_file = object });
        return object;
    }

    // An auxiliary unit can supply named imports, never the kernel under test.
    fn dependency(row: *Row, entry: u.Value, kernels: []const S) !?S {
        const c = row.c;
        if (entry.object.contains("provider_objects")) return error.ExpectedSourceProvider;
        const fixture = entry.object.get("provider_fixture") orelse return null;
        const reachable = if (entry.object.get("provider_codegen_reachable")) |v| v.bool else true;
        const source = try c.fmt(root ++ "{s}.ll", .{fixture.string});
        const bytes = try c.read(source);
        const digest = try u.digestBytes(c.a, bytes);
        const flags = [_]S{ "--report-all-codegen-failures", try c.fmt("--input-limit={d}", .{bytes.len + 1}), "--codegen-reachable" };
        const object = try row.emit("provider", source, flags[0..if (reachable) flags.len else flags.len - 1]);
        if (!std.mem.eql(u8, digest, try c.digest(source))) return error.NativeProviderSourceChanged;
        const contract = try elf.parse(c.a, try c.read(object));
        var definitions = std.StringHashMap(void).init(c.a);
        for (try u.json.arr(contract, "symbols")) |symbol| {
            const fields = try u.json.array(symbol);
            if (fields[3] != .string or fields[3].string.len == 0) continue;
            if (u.contains(kernels, fields[0].string)) return error.NativeProviderDefinesKernel;
            if (fields[1].integer & 15 == 2) try definitions.put(fields[0].string, {});
        }
        for (try u.stringSlice(c.a, try u.get(entry, "provider_exports"))) |name|
            if (!definitions.contains(name)) return error.MissingNativeProviderExport;
        try c.print("registry-provider fixture={s} source_sha256={s} object_sha256={s}\n", .{ fixture.string, digest, try c.digest(object) });
        return object;
    }

    fn exercise(row: *Row, name: S, entry: u.Value, modes: []const S, count: *Counts) !void {
        const c = row.c;
        const fixture = try u.str(entry, "fixture");
        const source = try c.fmt(root ++ "{s}.ll", .{fixture});
        const driver = try c.fmt(root ++ "{s}_driver.c", .{fixture});
        const source_sha = try c.digest(source);
        const driver_sha = try c.digest(driver);
        const functions = try u.stringSlice(c.a, try u.get(entry, "functions"));
        const flags: []const S = if (entry.object.get("codegen_args")) |v| try u.stringSlice(c.a, v) else &.{};
        const observations: u64 = @intCast(try u.json.integer(try u.get(entry, "observations")));
        const shared = if (entry.object.get("shared_object")) |v| v.bool else false;
        const guard = if (entry.object.get("guard_probe")) |v| v.bool else false;
        const driver_obj = try c.join(&.{ row.work, "driver.o" });
        try row.runner.require(&.{ "gcc", "-O2", "-c", driver, "-o", driver_obj }, try row.log("driver"), row.env);
        var deps: std.ArrayList(S) = .empty;
        if (try row.dependency(entry, functions)) |object| try deps.append(c.a, object);
        if (entry.object.get("libraries")) |libs|
            for (try u.stringSlice(c.a, libs)) |lib| try deps.append(c.a, try c.fmt("-l{s}", .{lib}));
        for (modes) |mode| {
            const pipeline = try c.fmt("--pipeline={s}", .{try u.pipeline(mode)});
            const optimized = try c.fmt("{s}/{s}.ll", .{ row.work, mode });
            try row.runner.requireWithOptions(&.{ row.compiler, pipeline, source }, try row.log(mode), row.env, .{ .timeout_ms = 1_200_000, .stdout_file = optimized });
            for ([_]S{ source, optimized }, [_]S{ "direct", "release" }) |ir, route| {
                const id = try c.fmt("{s}-{s}", .{ mode, route });
                const obj = try row.emit(id, ir, flags);
                try canaries.owners(c, try c.read(try row.log(try c.fmt("{s}.tsv", .{id}))), functions);
                if (std.mem.eql(u8, name, "module_dependencies")) {
                    const diagnostic = try c.read(try row.log(try c.fmt("{s}.stderr", .{id})));
                    if (std.mem.indexOf(u8, diagnostic, "coverage=complete") == null) return error.IncompleteModuleCoverage;
                }
                const exe = try c.join(&.{ row.work, id });
                const unit = if (shared) blk: {
                    const library = try c.fmt("{s}.so", .{exe});
                    try row.runner.require(&.{ "gcc", "-shared", "-Wl,-z,noexecstack", obj, "-o", library }, try row.log(try c.fmt("{s}-dso", .{id})), row.env);
                    break :blk library;
                } else obj;
                const link = try std.mem.concat(c.a, S, &.{ &.{ "gcc", "-no-pie", "-Wl,-z,noexecstack", driver_obj, unit }, deps.items, &.{ "-o", exe } });
                try row.runner.require(link, try row.log(try c.fmt("{s}-link", .{id})), row.env);
                try row.runner.observe(exe, &.{}, 0, try u.str(entry, "stdout"), try row.log(try c.fmt("{s}-run", .{id})), row.env);
                if (guard) {
                    try row.runner.observe(exe, &.{"--guard-probe"}, 0, "bounded-storage guard_checks=3 accessible=small-frame=guard-fault=verified\n", try row.log(try c.fmt("{s}-guard", .{id})), row.env);
                    count.guards += 3;
                }
                count.runs += 1;
                count.owners += functions.len;
                count.observations += observations;
            }
            try c.print("registry-row population={s} mode={s} executions=2 observations={d} driver_sha256={s} source_sha256={s}\n", .{ name, mode, observations * 2, driver_sha, source_sha });
        }
        if (!std.mem.eql(u8, source_sha, try c.digest(source)) or !std.mem.eql(u8, driver_sha, try c.digest(driver))) return error.InputChanged;
    }
};

test "registry totals reject a missing route or guard check" {
    var count = Counts{ .populations = 237, .runs = 474, .owners = 23196, .observations = 40288636, .guards = 12 };
    try count.check(1, false);
    count.runs -= 1;
    try std.testing.expectError(error.IncompletePopulation, count.check(1, false));
    count.runs += 1;
    count.guards -= 3;
    try std.testing.expectError(error.IncompleteRegistryCoverage, count.check(1, false));
}
