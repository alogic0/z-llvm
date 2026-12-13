//! Independent expectations for the optional upstream_programs route.
const std = @import("std");
const u = @import("validation/common.zig");
const canaries = @import("validation/native_canaries.zig");
const elf = @import("validation/object_contract.zig");
const reports = @import("validation/whole_compiler_report.zig");
const matches = @import("validation/input_program.zig").matches;
const Runner = @import("validation/runner.zig").Runner;
const S = []const u8;

// The manifests pin both the original source bytes and the expected results.
// Changes to the input set, mode list or oracle require a deliberate update.
const Pin = struct { name: S, sha256: S };
pub const zig_programs = [_]Pin{
    .{ .name = "hello_libc", .sha256 = "46dc052542722175d95f4bb91e082f62ba7459e1aa284204f3d2aaee0acd4f5b" },
    .{ .name = "recursive_fibonacci", .sha256 = "21bd150575f432aa005026f2db2ce765587f2eb9246cdc2457fec77a7d01a6ad" },
    .{ .name = "optionals", .sha256 = "65c424b0dc648041ec5781552aea18341353931dac668e37bd7f1356c41aed24" },
    .{ .name = "taking_pointer_of_global_tagged_union", .sha256 = "07d564db0173432a1f00b774fac6df169f36e80c56ae7853c959b6f70b20ab76" },
    .{ .name = "array_in_anon_struct", .sha256 = "a1c70dc1e3162a0f7a435c7ea3faa60e0a258e5972a70800f7a19c564661764c" },
    .{ .name = "while_loops", .sha256 = "ed79b9a73c75410c2d2939d6a87519961267e466cc330fe713ecb949fb103327" },
};
pub const test_c: Pin = .{ .name = "c_compiler", .sha256 = "8fd0573f052f02744da4f2adebd4bc832dc3a14b43cdcd9a99d34c7f30a7f250" };
pub const jsmn: Pin = .{ .name = "jsmn_jsondump", .sha256 = "7fdf2dad28e9682f3d22c081f9f1c54c5a772d6f5fc68ddfc917882536d85409" };

pub const Fixture = struct {
    pin: Pin,
    path: S,
    manifest: u.Value,
    source: S,

    pub fn load(c: *u.Context, root: S, pin: Pin) !Fixture {
        const path = try c.join(&.{ "test/real_programs", try c.fmt("{s}.json", .{pin.name}) });
        const bytes = try c.read(path);
        if (!std.mem.eql(u8, try u.digestBytes(c.a, bytes), pin.sha256)) return c.fail("unexpected upstream manifest digest for {s}", .{pin.name});
        const manifest = (try u.json.parse(c.a, bytes)).value;
        if (!u.json.is(try u.get(manifest, "target"), "x86_64-linux-gnu") or
            !u.json.eql(try u.get(manifest, "modes"), try u.strings(c.a, &u.modes))) return error.UnexpectedProgramTarget;
        const fixture: Fixture = .{ .pin = pin, .path = path, .manifest = manifest, .source = try c.join(&.{ root, try u.str(manifest, "source") }) };
        try fixture.verify(c);
        try c.print("upstream-input program={s} manifest_sha256={s} source_sha256={s}\n", .{ pin.name, pin.sha256, try c.digest(fixture.source) });
        return fixture;
    }

    pub fn verify(self: Fixture, c: *u.Context) !void {
        if (!std.mem.eql(u8, try c.digest(self.path), self.pin.sha256)) return error.InputCorpusChanged;
        if (self.manifest.object.get("source_files")) |files| {
            // Includes the JSON parser header and its license.
            for (try u.json.array(files)) |file| {
                const path = try c.join(&.{try u.str(file, "path")});
                if (!u.json.is(try u.get(file, "sha256"), try c.digest(path))) return c.fail("upstream source changed at {s}", .{path});
            }
        } else if (!u.json.is(try u.get(self.manifest, "source_sha256"), try c.digest(self.source))) {
            return c.fail("upstream source changed at {s}", .{self.source});
        }
    }
};

/// Cross-check the hook's own selection profile, owner sidecar and ELF symbols.
/// ReleaseSafe can have over 1,500 definitions. Free each pair of contracts
/// before loading the next candidate.
pub fn checkHook(context: *u.Context, capture: S, object: S, owners: S, hello: bool) !usize {
    var arena = std.heap.ArenaAllocator.init(context.gpa);
    defer arena.deinit();
    var c = context.*;
    c.a = arena.allocator();
    const hook = try elf.parse(c.a, try c.read(try c.join(&.{ capture, "local.o" })));
    if (!u.json.eql(hook, try elf.parse(c.a, try c.read(object)))) return error.HookObjectMismatch;
    const profile = try c.load(try c.join(&.{ capture, "profile.json" }));
    const functions = try u.json.arr(profile, "functions");
    const counters = try u.get(profile, "counters");
    if (!u.json.eql(try u.get(profile, "succeeded"), u.b(true)) or functions.len == 0 or
        try u.json.integer(try u.get(counters, "selected_functions")) != functions.len or
        try u.json.integer(try u.get(counters, "failed_functions")) != 0) return error.IncompleteObject;
    const names = try c.a.alloc(S, functions.len);
    for (functions, names) |function, *name| name.* = reports.ownershipName(try u.str(function, "name"));
    if (hello and (names.len != 1 or !std.mem.eql(u8, names[0], "hello_libc.main"))) return error.UnexpectedFixture;
    try canaries.owners(&c, try c.read(owners), names);
    try reports.validateObject(c.a, hook, profile);
    return functions.len;
}

pub fn observeJsmn(runner: *Runner, fixture: Fixture, exe: S, mode: S, scratch: S, env: *const std.process.Environ.Map) !usize {
    const c = runner.context;
    const cases = try u.json.arr(fixture.manifest, "cases");
    if (cases.len != 46) return error.IncompleteInputCorpus;
    var names = std.StringHashMap(void).init(c.a);
    var expected_errors: usize = 0;
    for (cases) |case| {
        const name = try u.str(case, "id");
        if (name.len == 0 or (try names.getOrPut(name)).found_existing) return error.InvalidInputName;
        for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return error.InvalidInputName;
        const stem = try c.fmt("{s}/jsmn-{s}-{s}", .{ runner.output, mode, name });
        const input = try c.fmt("{s}/jsmn-{s}-{s}.stdin", .{ scratch, mode, name });
        const stdin = try u.str(case, "stdin");
        try c.write(input, stdin);
        const result = try runner.run(&.{exe}, stem, env, .{ .stdin_file = input, .timeout_ms = 5000 });
        const stdout = try c.read(try c.fmt("{s}.stdout", .{stem}));
        const stderr = try c.read(try c.fmt("{s}.stderr", .{stem}));
        const status = try u.json.integer(try u.get(case, "exit_status"));
        if (!matches(result.completed, result.code, stdout, stderr, status, try u.str(case, "stdout"), try u.str(case, "stderr")) or
            !std.mem.eql(u8, stdin, try c.read(input))) return c.fail("JSMN {s}/{s} disagrees with the frozen manifest", .{ mode, name });
        if (status == 2) expected_errors += 1;
        // The existing input-program gate challenges all four comparisons.
        if (matches(false, status, stdout, stderr, status, stdout, stderr) or
            matches(true, status + 1, stdout, stderr, status, stdout, stderr) or
            matches(true, status, "wrong stdout", stderr, status, stdout, stderr) or
            matches(true, status, stdout, "wrong stderr", status, stdout, stderr)) return error.OracleAcceptedMutation;
    }
    if (expected_errors != 9) return error.MissingExpectedErrors;
    try c.print("upstream-row mode={s} program=jsmn_jsondump inputs={d} expected_errors={d} oracle_controls={d}\n", .{ mode, cases.len, expected_errors, cases.len * 4 });
    return cases.len;
}
