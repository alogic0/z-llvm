//! Executable memory and ABI checks for x86-64 Linux. The checked-in drivers
//! compute their answers without compiling a second copy of the IR.
const std = @import("std");
const common = @import("tool_common.zig");
const workspace = @import("internal_workspace.zig");
const inputs = @import("internal_upstream.zig");
const u = @import("validation/common.zig");
const canaries = @import("validation/native_canaries.zig");
const program = @import("validation/program.zig");
const elf = @import("validation/object_contract.zig");
const Runner = @import("validation/runner.zig").Runner;
const S = []const u8;
const abi_root = "test/real_programs/";
const mem_root = "test/behavioral/";
const zig_challenge = "zig_debug_i128";
const upstream = "upstream_programs";
const aro = "aro_calendar";
const cat = "g2_cat";
const registry_case = "native_registry";

test {
    _ = @import("internal_cat.zig");
    _ = @import("internal_registry.zig");
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    u.installSignals();
    // The bounds controls intentionally terminate with SIGILL.
    try std.posix.setrlimit(.CORE, .{ .cur = 0, .max = 0 });
    const args = try u.Args.parse(c.a, (try init.minimal.args.toSlice(c.a))[1..], &.{ "case", "mode", "population" }, &.{});
    if (args.get("mode")) |mode| if (!u.contains(&u.modes, mode)) return error.InvalidMode;
    const filter = args.get("case");
    if (args.get("population") != null and !eq(filter orelse "", registry_case)) return error.PopulationRequiresRegistry;
    const zig_only = eq(filter orelse "", zig_challenge);
    if (zig_only and args.get("mode") != null) return error.FixedDebugMode;
    if (filter) |name| {
        if (eq(name, cat) and !eq(args.get("mode") orelse "ReleaseFast", "ReleaseFast")) return error.FixedReleaseFastMode;
        if (!u.contains(&.{ zig_challenge, upstream, aro, cat, registry_case }, name) and !u.contains(&abi_cases, name) and !u.contains(&memory_cases, name)) return error.UnknownNativeCase;
    }
    const compiler = if (zig_only) "" else try common.resolveZllvm(init);
    defer if (!zig_only) init.gpa.free(compiler);
    const temp = try workspace.initTemp(init, "internal_native");
    var success = false;
    defer if (success) temp.deinit(init.gpa, init.io) else {
        std.debug.print("internal native failure artifacts {s}\n", .{temp.path});
        init.gpa.free(temp.path);
    };
    const scratch = try c.join(&.{temp.path});
    const evidence = if (c.env.get("ZLLVM_RUN_ROOT")) |run|
        try c.newOutput(try c.join(&.{ run, std.fs.path.basename(scratch) }))
    else
        scratch;
    var runner = Runner.init(&c, evidence);
    var suite = Suite{
        .c = &c,
        .runner = &runner,
        .compiler = compiler,
        .scratch = scratch,
        .selected_mode = args.get("mode"),
        .env = try c.cleanEnvironment(),
    };
    suite.run(filter, args.get("population")) catch |err| {
        std.debug.print("{s} (commands in {s})\n", .{ c.diagnostic orelse @errorName(err), evidence });
        return err;
    };
    success = true;
}

const memory_cases = [_]S{ "memset", "memcpy", "byte_loops" };
const abi_cases = [_]S{ "variadic_integer", "narrow_abi_facts", "checked_multiply", "aligned_stack", "boolean_wide_arguments" };
const Memory = struct {
    label: S,
    observations: usize,
    members: usize,
    functions: []const S,
    second_trap: S = "huge",
};
const families = [_]Memory{
    .{ .label = "memset", .observations = 1442, .members = 3, .second_trap = "ssp", .functions = &.{
        "compiler_rt.__memset", "compiler_rt.memset", "compiler_rt.ssp.__memset_chk",
        "fill_offset",          "fill_pressure",      "fill_constants",
        "fill_twice",           "pointer_identity",   "pointer_null",
    } },
    .{ .label = "memcpy", .observations = 8967, .members = 2, .functions = &.{
        "compiler_rt.ssp.__memcpy_chk", "compiler_rt.memcpy.memcpyFast", "copy_plain", "copy_offset",
        "copy_pressure",                "copy_twice",                    "copy_byte",  "copy_vector",
        "copy_alignment",
    } },
    .{ .label = "byte-loops", .observations = 32648, .members = 3, .functions = &.{
        "compiler_rt.bcmp", "compiler_rt.memcmp", "compiler_rt.ssp.__strncpy_chk",
        "byte_copy_loop",   "byte_sum_loop",      "byte_find_zero",
        "byte_fill_loop",
    } },
};

const Suite = struct {
    c: *u.Context,
    runner: *Runner,
    compiler: S,
    scratch: S,
    selected_mode: ?S,
    env: std.process.Environ.Map,
    programs: usize = 0,
    observations: usize = 0,
    traps: usize = 0,
    faults: usize = 0,

    fn run(self: *Suite, filter: ?S, population: ?S) !void {
        const c = self.c;
        try self.env.put("LC_ALL", "C");
        if (eq(filter orelse "", zig_challenge)) return self.zigDebug();
        try c.print("internal-native target=x86_64-linux-gnu zllvm_sha256={s}\n", .{try c.digest(self.compiler)});
        if (eq(filter orelse "", cat)) return @import("internal_cat.zig").run(c, self.runner, self.scratch, self.compiler, &self.env);
        if (eq(filter orelse "", aro)) return self.calendar();
        if (filter == null or u.contains(&abi_cases, filter.?) or eq(filter.?, upstream) or eq(filter.?, registry_case)) {
            // Do not accept a host cc alias pointing to Clang.
            const stem = try self.log("gcc", "macros");
            try self.runner.require(&.{ "gcc", "-dM", "-E", "-x", "c", "/dev/null" }, stem, &self.env);
            const macros = try c.read(try c.fmt("{s}.stdout", .{stem}));
            if (std.mem.indexOf(u8, macros, "#define __GNUC__ ") == null or
                std.mem.indexOf(u8, macros, "#define __clang__ ") != null) return error.ExpectedGcc;
            if (eq(filter orelse "", upstream)) return self.upstreamPrograms();
            if (eq(filter orelse "", registry_case)) return @import("internal_registry.zig").run(
                c,
                self.runner.output,
                self.scratch,
                self.compiler,
                &self.env,
                self.selected_mode,
                population,
            );
            const registry = try canaries.load(c);
            for (abi_cases) |name| {
                if (filter) |selected| if (!eq(selected, name)) continue;
                try self.abi(name, try abiCase(c, name, registry));
            }
        }
        for (memory_cases, families) |name, family| {
            if (filter) |selected| if (!eq(selected, name)) continue;
            try self.memory(name, family);
        }
        if (filter == null and self.selected_mode == null and
            (self.programs != 35 or self.observations != 337212 or self.traps != 36 or self.faults != 30)) return error.IncompleteNativeCoverage;
        try c.print("summary internal-native programs_ok={d} observations={d} checked_traps={d} fault_controls={d} fallback_functions=0\n", .{ self.programs, self.observations, self.traps, self.faults });
    }

    /// Use only the standalone Aro frontend and a pinned musl source from the
    /// C SDK. The provider being tested owns optimization and object emission.
    fn calendar(self: *Suite) !void {
        const c = self.c;
        const sdk = c.env.get("ZLLVM_C_SDK") orelse return c.fail("aro_calendar requires ZLLVM_C_SDK pointing to C SDK preview 2", .{});
        const frontend = try c.join(&.{ sdk, "bin/aro-llvm" });
        const source = try c.join(&.{ sdk, "lib/zig/libc/musl/src/time/__month_to_secs.c" });
        const includes = try c.join(&.{ sdk, "lib/zig/compiler/aro/include" });
        if (!eq(try c.digest(frontend), "a6a5fa361e5878d6151ae08c740e3b57e188a0935542a2f703dffd5f6c5ccff0") or
            !eq(try c.digest(source), "ec626ffe4ac4521d7376b148b74cf6eecfe17142e4a1daefd18f9f68c4b01eae")) return error.WrongCalendarFixture;
        const expected = try calendarTranscript(c.a);
        var observations: usize = 0;
        for (u.modes, [_]S{ "-O3", "-O0", "-Os" }, [_]?S{ "--passes=release-o3", null, "--passes=release-oz" }) |mode, level, pipeline| {
            if (self.selected_mode) |selected| if (!eq(selected, mode)) continue;
            const id = try c.fmt("calendar-{s}", .{mode});
            const raw = try self.file(id, ".ll");
            try self.runner.require(&.{
                frontend,         "-x",  "c",   "-target", "x86_64-linux-gnu", "--zig-builtin-include", includes,
                "-mcpu=baseline", level, "-g0", "-o",      raw,                source,
            }, try self.log(id, "aro"), &self.env);
            if ((try c.read(try self.log(id, "aro.stdout"))).len != 0) return error.UnexpectedFrontendRequest;
            try self.runner.require(&.{ self.compiler, "--passes=verify", raw }, try self.log(id, "verify"), &self.env);
            const obj = try self.emit(id, raw, pipeline, &.{"__month_to_secs"});
            const exe = try self.file(id, ".exe");
            try self.runner.require(&.{
                "zig", "build-exe", "test/internal_native/calendar.zig", obj, "-O", mode, "-fno-llvm", "-fno-lld", "-fstrip", try c.fmt("-femit-bin={s}", .{exe}),
            }, try self.log(id, "link"), &self.env);
            try self.runner.observe(exe, &.{}, 0, expected, try self.log(id, "run"), &self.env);
            try c.print("calendar-row frontend=aro-llvm level={s} harness={s} observations=24\n", .{ level, mode });
            observations += 24;
        }
        try c.print("summary aro-calendar observations={d} fallback_functions=0\n", .{observations});
    }

    /// The pinned frontends still contain LLVM and Clang. Keep this path
    /// explicit and outside the standalone checks. Only the fixture manifests
    /// decide what the linked executables should print and return.
    fn upstreamPrograms(self: *Suite) !void {
        const c = self.c;
        const source = try c.join(&.{c.env.get("ZIG_SOURCE_DIR") orelse "../ziglang"});
        const zig = try c.join(&.{c.env.get("ZIG_EMITTER") orelse try c.join(&.{ source, "build/stage4/bin/zig" })});
        const pin = u.trim(try c.read("docs/evidence/ziglang_pin.txt"));
        const contract = try program.identity(c);
        const digest = try c.digest(zig);
        const provider = try c.digest(self.compiler);
        if (!eq(pin, contract.get("ABI_DIFF_SOURCE_REVISION") orelse "") or
            !eq(pin, u.trim(try c.capture(&.{ "git", "-C", source, "rev-parse", "HEAD" }))) or
            !eq(digest, contract.get("ABI_DIFF_REFERENCE_SHA256") orelse "") or
            !eq(u.trim(try c.capture(&.{ zig, "version" })), contract.get("ABI_DIFF_REFERENCE_VERSION") orelse "")) return error.WrongUpstreamToolchain;
        try c.print("upstream-programs pin={s} stage4_sha256={s} frontends=libLLVM,zig-cc linkers=gcc,zig-compiler-rt\n", .{ pin, digest });
        var programs: [inputs.zig_programs.len]inputs.Fixture = undefined;
        for (&programs, inputs.zig_programs) |*fixture, entry| fixture.* = try inputs.Fixture.load(c, source, entry);
        const test_c = try inputs.Fixture.load(c, source, inputs.test_c);
        const json = try inputs.Fixture.load(c, c.root, inputs.jsmn);
        const cases = try u.json.arr(test_c.manifest, "cases");
        if (cases.len != 2 or !eq(try u.str(cases[0], "id"), "quiet") or !eq(try u.str(cases[1], "id"), "show") or
            !eq(digest, try u.str(test_c.manifest, "zig_emitter_sha256"))) return error.UnexpectedFixture;
        const proxy = try self.file("capture", "-zllvm");
        try self.runner.require(&.{ "zig", "build-exe", "tools/run_real_program.zig", "-fstrip", "-fno-llvm", "-fno-lld", try c.fmt("-femit-bin={s}", .{proxy}) }, try self.log("capture", "build"), &self.env);
        try self.env.put("ZIG_LOCAL_CACHE_DIR", try self.file("stage4", "-cache"));
        try self.env.put("ZIG_GLOBAL_CACHE_DIR", try self.file("stage4", "-global-cache"));
        const raw = try self.cFrontend(zig, test_c);
        const json_ir = try self.cFrontend(zig, json);
        const memory_ir = try self.file("upstream-c", ".memory.ll");
        try self.runner.requireOutput(&.{ self.compiler, "--pipeline=memory-foundation", raw }, try self.log("upstream-c", "memory"), &self.env, memory_ir);
        var modes: usize = 0;
        var executions: usize = 0;
        var json_inputs: usize = 0;
        for (u.modes) |mode| {
            if (self.selected_mode) |selected| if (!eq(mode, selected)) continue;
            const dump = try self.jsonProgram(mode, json_ir, json);
            const matched = try inputs.observeJsmn(self.runner, json, dump, mode, self.scratch, &self.env);
            json_inputs += matched;
            executions += matched;
            const c_id = try c.fmt("upstream-c-{s}", .{mode});
            const native = try self.emit(c_id, memory_ir, try c.fmt("--pipeline={s}", .{try u.pipeline(mode)}), &.{ "getVal", "main" });
            const exe = try self.linkProgram(c_id, native);
            for (cases) |case| {
                try canaries.observation(self.runner, exe, case, try self.log(c_id, try u.str(case, "id")), &self.env);
                executions += 1;
            }
            try c.print("upstream-row mode={s} pipeline={s} program=c_compiler passed=quiet,show\n", .{ mode, try u.pipeline(mode) });
            for (programs) |fixture| {
                try self.zigProgram(mode, zig, fixture, proxy);
                executions += 1;
            }
            modes += 1;
        }
        if (modes == 0 or executions != 54 * modes or json_inputs != 46 * modes) return error.IncompleteUpstreamCoverage;
        for (programs) |fixture| try fixture.verify(c);
        try test_c.verify(c);
        try json.verify(c);
        if (!eq(digest, try c.digest(zig)) or !eq(provider, try c.digest(self.compiler)) or
            !eq(pin, u.trim(try c.capture(&.{ "git", "-C", source, "rev-parse", "HEAD" })))) return error.InputChanged;
        try c.print("summary upstream-internal programs={d} modes={d} executions={d} jsmn_inputs={d} oracle_controls={d} fallback_functions=0\n", .{
            programs.len + 2, modes, executions, json_inputs, json_inputs * 4,
        });
    }

    fn cFrontend(self: *Suite, zig: S, fixture: inputs.Fixture) !S {
        const raw = try self.file(fixture.pin.name, ".ll");
        try self.runner.require(&.{
            zig,                 "cc",                   "-target",                         "x86_64-linux-gnu", "-O0",          "-Xclang", "-disable-O0-optnone", "-S", "-emit-llvm", "-g0",
            "-fno-sanitize=all", "-fno-stack-protector", "-fno-asynchronous-unwind-tables", "-fno-builtin",     fixture.source, "-o",      raw,
        }, try self.log(fixture.pin.name, "frontend"), &self.env);
        return raw;
    }

    /// Match input-program's single compilation and independent owner replay.
    fn jsonProgram(self: *Suite, mode: S, raw: S, fixture: inputs.Fixture) !S {
        const c = self.c;
        const id = try c.fmt("jsmn-{s}", .{mode});
        const object = try self.file(id, ".o");
        const owners = try self.log(id, "owners.tsv");
        const passes = try c.fmt("--passes=memory-foundation,{s}", .{try u.pipeline(mode)});
        try self.runner.requireOutput(&.{
            self.compiler,                                        "--emit=obj",             "--generic-cfg-selector", "--report-all-codegen-failures",
            "--target=x86_64-unknown-linux-gnu",                  "--input-limit=67108864", passes,                   try c.fmt("--profile={s}", .{try self.log(id, "profile.json")}),
            try c.fmt("--selection-owner-output={s}", .{owners}), raw,
        }, try self.log(id, "object"), &self.env, object);
        const functions = try u.stringSlice(c.a, try u.get(fixture.manifest, "expected_functions"));
        const selected = try c.read(owners);
        try canaries.owners(c, selected, functions);
        try checkFunctions(try elf.parse(c.a, try c.read(object)), functions);
        try self.runner.require(&.{
            self.compiler, "--emit=selection-owner-manifest", "--generic-cfg-selector", "--target=x86_64-unknown-linux-gnu", passes, raw,
        }, try self.log(id, "owners-replay"), &self.env);
        if (!eq(selected, try c.read(try self.log(id, "owners-replay.stdout")))) return error.OwnershipReplayMismatch;
        try c.print("upstream-object case={s} pipeline={s} functions={d} object_sha256={s} ownership_replay=matched\n", .{ id, passes, functions.len, try c.digest(object) });
        return self.linkProgram(id, object);
    }

    fn linkProgram(self: *Suite, id: S, object: S) !S {
        const exe = try self.file(id, ".exe");
        try self.runner.require(&.{ "gcc", "-no-pie", "-Wl,-z,noexecstack", object, "-o", exe }, try self.log(id, "link"), &self.env);
        return exe;
    }

    fn zigProgram(self: *Suite, mode: S, zig: S, fixture: inputs.Fixture, proxy: S) !void {
        const c = self.c;
        const manifest = fixture.manifest;
        const id = try c.fmt("{s}-{s}", .{ fixture.pin.name, mode });
        const capture = try self.file(id, "-capture");
        try std.Io.Dir.cwd().createDir(c.io, capture, .fromMode(0o700));
        const marker = try self.log(id, "marker");
        const obj = try self.file(id, ".o");
        var local = try self.env.clone(c.a);
        try local.put("ZIG_USE_ZLLVM_OBJECT", "1");
        try local.put("ZLLVM_PIPELINE", "preopt");
        try local.put("ZLLVM_ZIG_MODE", mode);
        try local.put("ZLLVM_MARKER_PATH", marker);
        try local.put("ZLLVM_GENERIC_CFG_SELECTOR", "1");
        try local.put("ZLLVM_EXE", proxy);
        try local.put("ZLLVM_CAPTURE_DIR", capture);
        try local.put("ZLLVM_CAPTURE_EXE", self.compiler);
        // The standalone test cases enter through start.main. Emit its callees
        // too, just as the integrated real-program gate does for these cases.
        const hello = eq(fixture.pin.name, "hello_libc");
        if (!hello) try local.put("ZLLVM_CODEGEN_REACHABLE", "1");
        const extra: []const S = if (manifest.object.get("extra_compile_args")) |value| try u.stringSlice(c.a, value) else &.{};
        const command = try program.argv(c, &.{
            zig,        "build-obj",            fixture.source,       "-lc",         try c.fmt("-O{s}", .{mode}), "-target",                           "x86_64-linux-gnu", "-mcpu=baseline", "-fllvm", "-flibllvm",
            "-fno-lto", "-fno-stack-protector", "-fno-unwind-tables", "--cache-dir", try self.file(id, "-cache"), try c.fmt("-femit-bin={s}", .{obj}),
        }, extra);
        try self.runner.requireWithOptions(command, try self.log(id, "compile"), &local, .{ .timeout_ms = try program.compileTimeoutMs(manifest) });
        const fields = try program.markerFields(c, try c.read(marker));
        if (!eq(fields.get("pipeline") orelse "", "preopt") or !eq(fields.get("mode") orelse "", mode) or
            !eq(fields.get("zllvm_passes") orelse "", try u.pipeline(mode))) return error.WrongOptimizerRoute;
        const owners = try self.log(id, "owners.tsv");
        try c.copy(try c.join(&.{ capture, "owners.tsv" }), owners);
        const functions = try inputs.checkHook(c, capture, obj, owners, hello);
        const exe = if (hello) try self.linkProgram(id, obj) else blk: {
            if (!eq(try u.str(manifest, "link_driver"), "zig-compiler-rt")) return error.UnsupportedProgramLinkDriver;
            const path = try self.file(id, ".exe");
            try self.runner.require(&.{
                zig,                         "build-exe", obj,                "-lc",            "-fcompiler-rt", "-fllvm",                         "-flibllvm",                          "-fno-lto",
                try c.fmt("-O{s}", .{mode}), "-target",   "x86_64-linux-gnu", "-mcpu=baseline", "--cache-dir",   try self.file(id, "-link-cache"), try c.fmt("-femit-bin={s}", .{path}),
            }, try self.log(id, "link"), &self.env);
            break :blk path;
        };
        try self.runner.observe(exe, &.{}, try u.json.integer(try u.get(manifest, "exit_status")), try u.str(manifest, "stdout"), try self.log(id, "run"), &self.env);
        try c.print("upstream-row mode={s} pipeline={s} program={s} executions=1 functions={d} object_sha256={s}\n", .{
            mode, try u.pipeline(mode), fixture.pin.name, functions, try c.digest(obj),
        });
    }

    /// Historical toolchain regression. Never include this in z_llvm counts.
    fn zigDebug(self: *Suite) !void {
        const c = self.c;
        const exe = try self.file(zig_challenge, ".exe");
        try self.runner.require(&.{
            "zig",      "build-exe",        "docs/evidence/native_debug_i128_times10.zig", "-O",                                "Debug",
            "-target",  "x86_64-linux-gnu", "-mcpu",                                       "baseline",                          "-fno-llvm",
            "-fno-lld", "-fno-incremental", "-j1",                                         try c.fmt("-femit-bin={s}", .{exe}),
        }, try self.log(zig_challenge, "build"), &self.env);
        // Ten times the wide input equals 2^128 + 4. Both fields matter.
        const cases = [_]struct { name: S, low: S, high: S, expected: S }{
            .{ .name = "small", .low = "7", .high = "0", .expected = "flag=0 bits=00000000000000000000000000000046\n" },
            .{ .name = "row32", .low = "999999999999999a", .high = "1999999999999999", .expected = "flag=1 bits=00000000000000000000000000000004\n" },
        };
        for (cases) |case| {
            const label = try self.log(zig_challenge, case.name);
            try self.runner.requireWithOptions(&.{ exe, case.low, case.high }, label, &self.env, .{ .timeout_ms = 5000 });
            if ((try c.read(try c.fmt("{s}.stdout", .{label}))).len != 0) return error.UnexpectedZigOutput;
            const actual = try c.read(try c.fmt("{s}.stderr", .{label}));
            try c.print("zig-native-debug case={s} {s}", .{ case.name, actual });
            if (!eq(actual, case.expected)) return c.fail("Zig native Debug i128 case={s} expected {s}observed {s}", .{ case.name, case.expected, actual });
        }
        try c.print("summary zig-native-debug observations=2\n", .{});
    }

    fn log(self: *Suite, stem: S, suffix: S) !S {
        return self.c.fmt("{s}/{s}-{s}", .{ self.runner.output, stem, suffix });
    }

    fn file(self: *Suite, stem: S, suffix: S) !S {
        return self.c.fmt("{s}/{s}{s}", .{ self.scratch, stem, suffix });
    }

    fn emit(self: *Suite, stem: S, source: S, optimization: ?S, functions: []const S) !S {
        const c = self.c;
        const input = if (optimization) |option| blk: {
            const path = try self.file(stem, ".optimized.ll");
            try self.runner.requireOutput(&.{ self.compiler, option, source }, try self.log(stem, "opt"), &self.env, path);
            break :blk path;
        } else source;
        const object = try self.file(stem, ".o");
        const owners = try self.log(stem, "owners.tsv");
        try self.runner.requireOutput(&.{
            self.compiler,                                        "--emit=obj", "--generic-cfg-selector", "--target=x86_64-unknown-linux-gnu",
            try c.fmt("--selection-owner-output={s}", .{owners}), input,
        }, try self.log(stem, "object"), &self.env, object);
        try canaries.owners(c, try c.read(owners), functions);
        const bytes = try c.read(object);
        const contract = try elf.parse(c.a, bytes);
        try checkFunctions(contract, functions);
        try c.print("native-object case={s} pipeline={s} input_sha256={s} object_sha256={s} functions={d}\n", .{
            stem, optimization orelse "direct", try c.digest(input), try u.digestBytes(c.a, bytes), functions.len,
        });
        return object;
    }

    fn memory(self: *Suite, name: S, family: Memory) !void {
        const c = self.c;
        const members = try c.read(try c.fmt(mem_root ++ "{s}_family.ll", .{name}));
        const compositions = try c.read(try c.fmt(mem_root ++ "{s}_compositions.ll", .{name}));
        const definitions = std.mem.indexOf(u8, compositions, "define ") orelse return error.MissingDefinitions;
        const source = try self.file(name, ".ll");
        try c.write(source, try c.fmt("{s}\n{s}", .{ members, compositions[definitions..] }));
        const harness = try c.fmt(mem_root ++ "{s}_harness.zig", .{name});
        var first_digest: ?u64 = null;
        for ([_]S{ "direct", "release-o3" }, [_]?S{ null, "--passes=release-o3" }) |route, option| {
            const stem = try c.fmt("{s}-{s}", .{ name, route });
            const object = try self.emit(stem, source, option, family.functions);
            for (u.modes) |mode| {
                if (self.selected_mode) |selected| if (!eq(mode, selected)) continue;
                const id = try c.fmt("{s}-{s}", .{ stem, mode });
                const exe = try self.file(id, ".exe");
                try self.runner.require(&.{
                    "zig",                               "build-exe", harness, object, "-O", mode, "-fno-llvm", "-fno-lld",
                    try c.fmt("-femit-bin={s}", .{exe}),
                }, try self.log(id, "link"), &self.env);
                const output = try self.log(id, "run");
                try self.runner.requireWithOptions(&.{exe}, output, &self.env, .{ .timeout_ms = 30000 });
                const stdout = try c.read(try c.fmt("{s}.stdout", .{output}));
                const stderr = try c.read(try c.fmt("{s}.stderr", .{output}));
                if (stderr.len != 0) return error.UnexpectedMemoryDiagnostics;
                const digest = try memoryResult(family, stdout);
                if (first_digest) |expected| {
                    if (digest != expected) return error.MemoryDigestMismatch;
                } else first_digest = digest;
                for ([_]S{ "checked", family.second_trap }) |member| {
                    const trap = try self.log(id, member);
                    const result = try self.runner.run(&.{ exe, member }, trap, &self.env, .{ .timeout_ms = 5000 });
                    if (result.completed or result.code != -4 or
                        (try c.read(try c.fmt("{s}.stdout", .{trap}))).len != 0 or
                        (try c.read(try c.fmt("{s}.stderr", .{trap}))).len != 0) return error.ExpectedSigill;
                    self.traps += 1;
                }
                try c.print("native-run case={s} harness={s} observations={d} digest={x} checked_traps=2\n", .{ stem, mode, family.observations, digest });
                self.observations += family.observations;
                self.programs += 1;
            }
        }
    }

    fn abi(self: *Suite, name: S, spec: Abi) !void {
        const c = self.c;
        const source = try c.fmt(abi_root ++ "{s}.ll", .{name});
        const driver = try c.fmt(abi_root ++ "{s}_driver.c", .{name});
        const driver_obj = try self.file(name, ".driver.o");
        try self.runner.require(&.{ "gcc", "-O2", "-c", driver, "-o", driver_obj }, try self.log(name, "driver"), &self.env);
        if (eq(name, "variadic_integer")) {
            // Same pass list as the existing integer variadic canary.
            try self.candidate(name, spec, source, driver_obj, "--passes=verify,instcombine,dce,verify");
            return;
        }
        try self.candidate(try c.fmt("{s}-direct", .{name}), spec, source, driver_obj, null);
        for (u.modes) |mode| {
            if (self.selected_mode) |selected| if (!eq(mode, selected)) continue;
            try self.candidate(try c.fmt("{s}-{s}", .{ name, mode }), spec, source, driver_obj, try c.fmt("--pipeline={s}", .{try u.pipeline(mode)}));
        }
    }

    fn candidate(self: *Suite, stem: S, spec: Abi, source: S, driver: S, option: ?S) !void {
        const c = self.c;
        const obj = try self.emit(stem, source, option, spec.functions);
        const exe = try self.file(stem, ".exe");
        const varargs = eq(stem, "variadic_integer");
        if (varargs) try self.objectControls(obj, driver);
        const link = try self.log(stem, "link");
        if (varargs) {
            const argv = variadicLink(driver, obj, exe);
            try self.runner.require(&argv, link, &self.env);
        } else if (std.mem.startsWith(u8, stem, "aligned_stack-")) {
            const argv = stackLink(driver, obj, exe, "-UCLOBBER_RBX");
            try self.runner.require(&argv, link, &self.env);
            for ([_]S{ "CLOBBER_RBX", "CLOBBER_R12", "MISALIGN_STACK" }, [_]i64{ 71, 72, 73 }) |fault, status| {
                const label = try c.fmt("{s}-{s}", .{ stem, fault });
                const broken = try self.file(label, ".exe");
                const negative = stackLink(driver, obj, broken, try c.fmt("-D{s}", .{fault}));
                try self.runner.require(&negative, try self.log(label, "link"), &self.env);
                try self.runner.observe(broken, &.{}, status, "", try self.log(label, "run"), &self.env);
                try c.print("native-control case={s} fault={s} exit={d}\n", .{ stem, fault, status });
                self.faults += 1;
            }
        } else {
            try self.runner.require(&.{ "gcc", "-no-pie", "-Wl,-z,noexecstack", driver, obj, "-o", exe }, link, &self.env);
        }
        try self.runner.observe(exe, &.{}, 0, spec.stdout, try self.log(stem, "run"), &self.env);
        self.observations += spec.observations;
        self.programs += 1;
        try c.print("native-run case={s} harness=gcc observations={d}\n", .{ stem, spec.observations });

        if (std.mem.startsWith(u8, stem, "boolean_wide_arguments-")) {
            // Inject one bit into the output, the return value or the trailing guard.
            for ([_]S{ "1", "2", "3" }, [_]usize{ 2, 1, 6 }) |fault, observation| {
                const label = try self.log(stem, fault);
                const expected = try c.fmt("boolean-wide-arguments case=0 bits=65 seed=0 observation={d} fault={s}\n", .{ observation, fault });
                const result = try self.runner.run(&.{ exe, fault }, label, &self.env, .{ .timeout_ms = 5000 });
                if (!result.completed or result.code != 1 or
                    (try c.read(try c.fmt("{s}.stdout", .{label}))).len != 0 or
                    !eq(try c.read(try c.fmt("{s}.stderr", .{label})), expected)) return error.WrongFaultDiagnostic;
                self.faults += 1;
            }
        }
    }

    fn objectControls(self: *Suite, path: S, driver: S) !void {
        const c = self.c;
        const bytes = try c.read(path);
        const site = try checkCalls(c.a, bytes);
        const damaged = try c.a.dupe(u8, bytes);
        for ([_]usize{ site.addend, site.opcode, site.al }, [_]anyerror{ error.InvalidCallRelocation, error.ExpectedDirectCall, error.InvalidVariadicVectorCount }) |offset, expected| {
            damaged[offset] ^= 1;
            try std.testing.expectError(expected, checkCalls(c.a, damaged));
            damaged[offset] ^= 1;
            try c.print("native-control case=variadic_integer offset={d} diagnostic={s}\n", .{ offset, @errorName(expected) });
            self.faults += 1;
        }
        damaged[18] = 0; // EM_NONE in place of EM_X86_64.
        try std.testing.expectError(error.ExpectedX8664Relocatable, checkCalls(c.a, damaged));
        const renamed = try std.mem.replaceOwned(u8, c.a, bytes, "zllvm_varargs_two\x00", "zllvm_varargs_bad\x00");
        try std.testing.expectError(error.InvalidCallTarget, checkCalls(c.a, renamed));
        const wrong_obj = try self.file("wrong-symbol", ".o");
        try c.write(wrong_obj, renamed);
        const label = try self.log("wrong-symbol", "link");
        const argv = variadicLink(driver, wrong_obj, try self.file("wrong-symbol", ".exe"));
        const result = try self.runner.run(&argv, label, &self.env, .{});
        const diagnostics = try c.read(try c.fmt("{s}.stderr", .{label}));
        if (!result.completed or result.code != 1 or std.mem.indexOf(u8, diagnostics, "undefined reference") == null or
            std.mem.indexOf(u8, diagnostics, "zllvm_varargs_bad") == null) return error.WrongLinkFailure;
        self.faults += 3;
    }
};

const Abi = struct { functions: []const S, observations: usize, stdout: S };

fn calendarTranscript(a: std.mem.Allocator) !S {
    var out = std.Io.Writer.Allocating.init(a);
    defer out.deinit();
    for (0..2) |leap| {
        var days: usize = 0;
        for ([_]usize{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }, 0..) |length, month| {
            try out.writer.print("{d} {d} {d}\n", .{ leap, month, days * 86400 });
            days += length + if (month == 1) leap else 0;
        }
    }
    return out.toOwnedSlice();
}

test "calendar model adds leap day after February only" {
    const rows = try calendarTranscript(std.testing.allocator);
    defer std.testing.allocator.free(rows);
    try std.testing.expectEqual(24, std.mem.count(u8, rows, "\n"));
    try std.testing.expect(std.mem.indexOf(u8, rows, "0 1 2678400\n0 2 5097600\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, rows, "1 1 2678400\n1 2 5184000\n") != null);
}

fn abiCase(c: *u.Context, name: S, registry: []const u.Value) !Abi {
    if (eq(name, "variadic_integer")) return .{
        .functions = &.{ "exercise_one", "exercise_two", "exercise_immediate", "exercise_heap", "exercise_one_no_live", "exercise_heap_value" },
        .observations = 22,
        .stdout = "integer-call-canary varargs_cases=16 heap_cases=6 al=0 pointers=preserved live=preserved\n",
    };
    for (registry) |item| {
        if (!eq(try u.str(item, "population"), name)) continue;
        if (!eq(try u.str(item, "fixture"), name)) return error.UnexpectedFixture;
        return .{
            .functions = try u.stringSlice(c.a, try u.get(item, "functions")),
            .observations = @intCast(try u.json.integer(try u.get(item, "observations"))),
            .stdout = try u.str(item, "stdout"),
        };
    }
    return error.MissingNativeCase;
}

fn variadicLink(driver: S, object: S, exe: S) [8]S {
    return .{ "gcc", "-no-pie", "-Wl,-z,noexecstack", driver, abi_root ++ "variadic_integer_shim.S", object, "-o", exe };
}

fn stackLink(driver: S, object: S, exe: S, flag: S) [17]S {
    return .{
        "gcc",                                 "-no-pie",                       "-Wl,-z,noexecstack",            "-Wl,--gc-sections",
        "-Wl,--wrap=aligned_stack_32",         "-Wl,--wrap=aligned_stack_64",   "-Wl,--wrap=aligned_stack_128",  "-Wl,--wrap=aligned_stack_256",
        "-Wl,--wrap=aligned_stack_1024",       "-Wl,--wrap=aligned_stack_4096", "-Wl,--wrap=aligned_stack_fill", flag,
        "test/internal_native/stack_caller.S", driver,                          object,                          "-o",
        exe,
    };
}

fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn checkFunctions(contract: u.Value, functions: []const S) !void {
    for (functions) |expected| {
        var found = false;
        for (try u.json.array(try u.get(contract, "symbols"))) |symbol| {
            const fields = try u.json.array(symbol);
            if (!u.json.is(fields[0], expected)) continue;
            if (found or fields[1].integer & 15 != 2 or !u.json.is(fields[3], ".text") or fields[5].integer <= 0) return error.InvalidFunctionDefinition;
            found = true;
        }
        if (!found) return error.MissingFunctionDefinition;
    }
}

const CallSite = struct { opcode: usize, al: usize, addend: usize };

fn checkCalls(a: std.mem.Allocator, bytes: S) !CallSite {
    const contract = try elf.parse(a, bytes);
    const file: elf.Elf = .{ .data = bytes };
    const sections = try elf.sections(a, file);
    const names = try file.payload(sections[try file.read(u16, 62)]);
    var code: ?elf.Section = null;
    var relocations: ?elf.Section = null;
    for (sections) |section| {
        const name = try elf.string(names, section.name);
        if (eq(name, ".text")) {
            if (code != null or section.kind != 1) return error.InvalidText;
            code = section;
        } else if (eq(name, ".rela.text")) {
            if (relocations != null or section.kind != 4) return error.InvalidCallRelocation;
            relocations = section;
        }
    }
    const text = code orelse return error.InvalidText;
    const body = try file.payload(text);
    const rela = relocations orelse return error.MissingCallRelocation;
    if (sections[rela.info].offset != text.offset) return error.InvalidCallRelocation;
    var site: ?CallSite = null;
    const targets = [_]S{ "zllvm_varargs_one", "zllvm_varargs_two", "zllvm_alloc", "free" };
    var counts: [targets.len]usize = @splat(0);
    for (try u.json.array(try u.get(contract, "relocations"))) |rel| {
        const fields = try u.json.array(rel);
        if (!u.json.is(fields[0], ".text")) continue;
        // R_X86_64_PLT32 relative to the end of a four-byte displacement.
        if (fields[2].integer != 4 or fields[4].integer != -4) return error.InvalidCallRelocation;
        const at = std.math.cast(usize, try u.json.integer(fields[1])) orelse return error.InvalidCallRelocation;
        if (at < 1 or at > body.len or body.len - at < 4) return error.InvalidCallRelocation;
        if (body[at - 1] != 0xe8) return error.ExpectedDirectCall;
        for (targets, 0..) |target, i| {
            if (u.json.is(fields[3], target)) {
                // This fixture emits mov $0,%eax immediately before the two
                // integer-only variadic calls. Check all their call sites.
                if (i < 2) {
                    if (at < 6 or !eq(body[at - 6 .. at - 1], "\xb8\x00\x00\x00\x00")) return error.InvalidVariadicVectorCount;
                    if (site == null) {
                        var entry = rela.offset;
                        while (entry < rela.offset + rela.size) : (entry += 24) {
                            if (try file.read(u64, entry) != at) continue;
                            site = .{ .opcode = text.offset + at - 1, .al = text.offset + at - 5, .addend = entry + 16 };
                            break;
                        } else return error.InvalidCallRelocation;
                    }
                }
                counts[i] += 1;
                break;
            }
        } else return error.InvalidCallTarget;
    }
    if (!std.mem.eql(usize, &counts, &.{ 3, 1, 2, 2 })) return error.MissingCallRelocation;
    return site orelse error.MissingCallRelocation;
}

fn memoryResult(family: Memory, stdout: S) !u64 {
    var buffer: [160]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&buffer, "{s} observations={d} digest=", .{ family.label, family.observations });
    if (!std.mem.startsWith(u8, stdout, prefix)) return error.InvalidMemoryResult;
    const rest = stdout[prefix.len..];
    const end = std.mem.indexOfScalar(u8, rest, ' ') orelse return error.InvalidMemoryResult;
    const digest = std.fmt.parseInt(u64, rest[0..end], 16) catch return error.InvalidMemoryResult;
    const expected = try std.fmt.bufPrint(&buffer, "{s} observations={d} digest={x} family_members={d} composition_functions={d}\n", .{
        family.label, family.observations, digest, family.members, family.functions.len - family.members,
    });
    if (!eq(expected, stdout)) return error.InvalidMemoryResult;
    return digest;
}

test "memory transcript binds family, count, digest format and full output" {
    const record = "memset observations=1442 digest=1ff family_members=3 composition_functions=6\n";
    try std.testing.expectEqual(@as(u64, 0x1ff), try memoryResult(families[0], record));
    try std.testing.expectError(error.InvalidMemoryResult, memoryResult(families[1], record));
    try std.testing.expectError(error.InvalidMemoryResult, memoryResult(families[0], record ++ record));
    try std.testing.expectError(error.InvalidMemoryResult, memoryResult(families[0], "memset observations=1442 digest=x"));
}
