const std = @import("std");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const storage_closure = @import("validation/storage_closure.zig");
const elf = @import("validation/object_contract.zig");
const native_faults = @import("validation/native_faults.zig");
const native_comparison = @import("validation/native_comparison.zig");

test "native fault oracle requires a completed failure, empty stdout and exact numbered marker" {
    const passed: Runner.Result = .{ .code = 1, .wall_ns = 0, .completed = true };
    try expect(native_faults.detected(passed, "", "mismatch function=0 fault=1\n", "fault=1"));
    for ([_][]const u8{ "", "fault=10\n", "notfault=1\n", "fault=1trailing\n", "mismatch fault=2\n" }) |stderr| try expect(!native_faults.detected(passed, "", stderr, "fault=1"));
    try expect(!native_faults.detected(passed, "unexpected output", "fault=1\n", "fault=1"));
    for ([_]Runner.Result{
        .{ .code = 0, .wall_ns = 0, .completed = true },
        .{ .code = 2, .wall_ns = 0, .completed = true },
        .{ .code = -11, .wall_ns = 0, .completed = false },
        .{ .code = 124, .wall_ns = 0, .completed = false },
        .{ .code = 1, .wall_ns = 0, .completed = false },
    }) |result| try expect(!native_faults.detected(result, "", "fault=1\n", "fault=1"));
}
test "native fault calibration rejects an always-failing executable before accepting any controls" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const input = try f.path("input");
    try f.c.mkdir(try f.c.join(&.{ input, "ReleaseFast" }));
    const executable = try f.write("input/ReleaseFast/oracle-reference", "#!/bin/sh\nprintf 'fault=1\\n' >&2\nexit 1\n");
    _ = try f.c.capture(&.{ "chmod", "+x", executable });
    var runner = Runner.init(&f.c, f.directory);
    var report = u.object(f.c.a);
    const canary = try u.toValue(f.c.a, .{ .population = "oracle", .prefix = "oracle", .stdout = "success\n" });
    try std.testing.expectError(error.ValidationFailed, native_faults.run(&runner, input, &.{"ReleaseFast"}, canary, "Debug", 5, &report));
    try std.testing.expectEqual(@as(usize, 0), (try u.json.array(try u.get(report, "records"))).len);
    try std.testing.expectEqual(@as(usize, 1), runner.commands.array.items.len);
}
test "native fault report comparison normalizes old labels and rejects duplicate or altered controls" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var prior = try u.toValue(f.c.a, .{ .status = "passed", .controls = 1, .records = .{.{
        .compiler_build = "fast",
        .mode = "ReleaseSafe",
        .route = "direct",
        .fault = 1,
        .returncode = 1,
        .stdout = "",
        .stderr = "mismatch fault=1\n",
        .executable_sha256 = "same executable",
    }} });
    var current = try u.toValue(f.c.a, .{ .controls = 1, .records = .{.{
        .build = "ReleaseFast",
        .population = "population",
        .mode = "ReleaseSafe",
        .route = "direct",
        .fault = 1,
        .returncode = 1,
        .stdout = "",
        .stderr = "mismatch fault=1\n",
        .executable_sha256 = "same executable",
        .detected = true,
    }} });
    try native_faults.compare(&f.c, prior, current, "population");
    const record = &current.object.getPtr("records").?.array.items[0];
    try u.put(f.c.a, record, "executable_sha256", u.s("changed executable"));
    try std.testing.expectError(error.ValidationFailed, native_faults.compare(&f.c, prior, current, "population"));
    try u.put(f.c.a, record, "executable_sha256", u.s("same executable"));
    const duplicate = prior.object.getPtr("records").?.array.items[0];
    try u.add(prior.object.getPtr("records").?, duplicate);
    try u.put(f.c.a, &prior, "controls", u.n(2));
    try u.add(current.object.getPtr("records").?, record.*);
    try u.put(f.c.a, &current, "controls", u.n(2));
    try std.testing.expectError(error.DuplicateFaultControl, native_faults.compare(&f.c, prior, current, "population"));
}
test "native comparison preserves duplicate argv occurrences and rejects changed artifacts and outcomes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const roots = [_][]const u8{ try f.path("before"), try f.path("after") };
    for (roots) |root| {
        try f.c.mkdir(root);
        try f.c.writeJson(try f.c.join(&.{ root, "report.json" }), .{ .status = "passed", .source_sha256 = "same source", .fixture_sha256 = u.object(f.c.a), .observations = 99 });
        var commands = u.array(f.c.a);
        for ([_][]const u8{ "first", "second" }) |name| {
            const stdout = try f.c.join(&.{ root, name });
            try f.c.write(stdout, name);
            try u.add(&commands, try u.toValue(f.c.a, .{
                .argv = &.{ try f.c.join(&.{ root, "bin/z_llvm" }), "--emit=obj", try f.c.join(&.{ root, "same.ll" }) },
                .returncode = 0,
                .actual_returncode = 0,
                .outcome = "completed",
                .timeout_ms = 1000,
                .stdout = stdout,
            }));
        }
        try f.c.writeJson(try f.c.join(&.{ root, "commands.json" }), commands);
    }
    var report = u.object(f.c.a);
    try native_comparison.compare(&f.c, roots[0], roots[1], &.{}, &report);
    try std.testing.expectEqual(@as(i64, 2), try u.json.integer(try u.get(report, "retained_command_outcomes")));
    try std.testing.expectEqual(@as(i64, 2), try u.json.integer(try u.get(try u.get(report, "byte_identical_prior_artifacts"), "--emit=obj")));
    const second = try f.c.join(&.{ roots[1], "second" });
    try f.c.write(second, "corrupted second occurrence");
    try std.testing.expectError(error.NativeArtifactsRequireReview, native_comparison.compare(&f.c, roots[0], roots[1], &.{}, &report));
    try f.c.write(second, "second");
    const path = try f.c.join(&.{ roots[1], "commands.json" });
    var commands = try f.c.load(path);
    try u.put(f.c.a, &commands.array.items[1], "actual_returncode", u.n(1));
    try f.c.writeJson(path, commands);
    try std.testing.expectError(error.ValidationFailed, native_comparison.compare(&f.c, roots[0], roots[1], &.{}, &report));
    try u.put(f.c.a, &commands.array.items[1], "actual_returncode", u.n(0));
    _ = commands.array.pop();
    try f.c.writeJson(path, commands);
    try std.testing.expectError(error.ValidationFailed, native_comparison.compare(&f.c, roots[0], roots[1], &.{}, &report));
}
test "native comparison rejects changed prior counts, fixtures and unrelated new commands" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const before = try f.path("before");
    const after = try f.path("after");
    for ([_][]const u8{ before, after }) |root| {
        try f.c.mkdir(root);
        try f.c.writeJson(try f.c.join(&.{ root, "commands.json" }), [_]u.Value{});
        try f.c.writeJson(try f.c.join(&.{ root, "report.json" }), .{ .status = "passed", .source_sha256 = "same", .fixture_sha256 = .{ .old = "old bytes" }, .observations = 99 });
    }
    const path = try f.c.join(&.{ after, "report.json" });
    var changed = try f.c.load(path);
    var report = u.object(f.c.a);
    try u.put(f.c.a, &changed, "observations", u.n(100));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.ValidationFailed, native_comparison.compare(&f.c, before, after, &.{}, &report));
    try u.put(f.c.a, &changed, "observations", u.n(99));
    try u.put(f.c.a, changed.object.getPtr("fixture_sha256").?, "old", u.s("changed bytes"));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.PriorFixtureChanged, native_comparison.compare(&f.c, before, after, &.{}, &report));
    try u.put(f.c.a, changed.object.getPtr("fixture_sha256").?, "old", u.s("old bytes"));
    try u.put(f.c.a, changed.object.getPtr("fixture_sha256").?, "extra.ll", u.s("new bytes"));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.UnexpectedNativeFixture, native_comparison.compare(&f.c, before, after, &.{}, &report));
    try u.put(f.c.a, &changed, "fixture_sha256", u.array(f.c.a));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.ExpectedFixtureObject, native_comparison.compare(&f.c, before, after, &.{}, &report));
    try u.put(f.c.a, &changed, "fixture_sha256", try u.toValue(f.c.a, .{ .old = "old bytes", .@"extra.ll" = "new bytes" }));
    _ = changed.object.getPtr("fixture_sha256").?.object.orderedRemove("extra.ll");
    try f.c.writeJson(path, changed);
    try f.c.writeJson(try f.c.join(&.{ after, "commands.json" }), .{.{ .argv = .{ "/bin/true", "unrelated" } }});
    try std.testing.expectError(error.ValidationFailed, native_comparison.compare(&f.c, before, after, &.{}, &report));
}
test "registry preservation rejects changed or missing prior entries and unapproved additions" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const old = try u.toValue(f.c.a, .{ .schema = 1, .canaries = .{.{ .population = "prior", .observations = 99 }} });
    const addition = try u.toValue(f.c.a, .{ .population = "added", .observations = 17 });
    var current = try u.toValue(f.c.a, .{ .schema = 1, .canaries = .{ .{ .population = "prior", .observations = 99 }, .{ .population = "added", .observations = 17 } } });
    _ = try native_comparison.registry(&f.c, old, current, &.{addition});
    try std.testing.expectError(error.NativeRegistryCountDiffers, native_comparison.registry(&f.c, old, current, &.{}));
    const entries = current.object.getPtr("canaries").?.array.items;
    try u.put(f.c.a, &entries[0], "observations", u.n(98));
    try std.testing.expectError(error.PriorRegistryEntryChanged, native_comparison.registry(&f.c, old, current, &.{addition}));
    try u.put(f.c.a, &entries[0], "observations", u.n(99));
    try u.put(f.c.a, &entries[1], "observations", u.n(18));
    try std.testing.expectError(error.RegistryAdditionChanged, native_comparison.registry(&f.c, old, current, &.{addition}));
}

test "native comparison inventories independent reference IR and source without waiving prior hashes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const before = try f.path("before");
    const after = try f.path("after");
    for ([_][]const u8{ before, after }) |root| {
        try f.c.mkdir(root);
        try f.c.writeJson(try f.c.join(&.{ root, "commands.json" }), [_]u.Value{});
        try f.c.writeJson(try f.c.join(&.{ root, "report.json" }), .{ .status = "passed", .source_sha256 = "same", .fixture_sha256 = .{ .old = "old bytes" } });
    }
    const path = try f.c.join(&.{ after, "report.json" });
    var changed = try f.c.load(path);
    const fixtures = changed.object.getPtr("fixture_sha256").?;
    const names = [_][]const u8{ "added.ll", "added_driver.c", "independent.ll", "independent.c", "provider.ll" };
    for (names) |name| try u.put(f.c.a, fixtures, name, u.s(name));
    const addition = try u.toValue(f.c.a, .{ .population = "added", .fixture = "added", .prefix = "added", .reference_fixture = "independent", .reference_source = "independent.c", .provider_fixture = "provider" });
    try f.c.writeJson(path, changed);
    var report = u.object(f.c.a);
    try native_comparison.compare(&f.c, before, after, &.{addition}, &report);
    _ = fixtures.object.orderedRemove("independent.c");
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.AddedNativeFixtureMissing, native_comparison.compare(&f.c, before, after, &.{addition}, &report));
    try u.put(f.c.a, fixtures, "independent.c", u.s("independent.c"));
    try u.put(f.c.a, fixtures, "old", u.s("changed prior file"));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.PriorFixtureChanged, native_comparison.compare(&f.c, before, after, &.{addition}, &report));
    try u.put(f.c.a, fixtures, "old", u.s("old bytes"));
    try u.put(f.c.a, fixtures, "unrelated.c", u.s("unrelated"));
    try f.c.writeJson(path, changed);
    try std.testing.expectError(error.UnexpectedNativeFixture, native_comparison.compare(&f.c, before, after, &.{addition}, &report));
}

test "native reference registration requires a paired safe fixture before execution" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var local = f.c;
    local.root = f.directory;
    try f.c.mkdir(try f.path("test/real_programs"));
    const path = try f.path("test/real_programs/native_canaries.json");
    var entry = try u.toValue(f.c.a, .{ .population = "one", .prefix = "one", .fixture = "one", .functions = .{"kernel"}, .observations = 1, .stdout = "ok\n", .reference_source = "reference.c" });
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.ReferenceSourceWithoutFixture, canaries.load(&local));
    try u.put(f.c.a, &entry, "reference_fixture", u.s("reference"));
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectEqual(@as(usize, 1), (try canaries.load(&local)).len);
    try u.put(f.c.a, &entry, "reference_fixture", u.s("../outside"));
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.InvalidReferenceFixture, canaries.load(&local));
}

test "native provider fixture registration rejects ambiguous sources and missing overlapping exports" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var local = f.c;
    local.root = f.directory;
    try f.c.mkdir(try f.path("test/real_programs"));
    const path = try f.path("test/real_programs/native_canaries.json");
    var entry = try u.toValue(f.c.a, .{ .population = "one", .prefix = "one", .fixture = "one", .functions = .{"kernel"}, .observations = 1, .stdout = "ok\n", .provider_fixture = "runtime", .provider_exports = .{"helper"} });
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectEqual(@as(usize, 1), (try canaries.load(&local)).len);
    try u.put(f.c.a, &entry, "provider_objects", u.array(f.c.a));
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.ConflictingNativeProviders, canaries.load(&local));
    _ = entry.object.orderedRemove("provider_objects");
    try u.put(f.c.a, &entry, "provider_exports", try u.toValue(f.c.a, .{"kernel"}));
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.InvalidNativeProviderExports, canaries.load(&local));
    try u.put(f.c.a, &entry, "provider_exports", u.array(f.c.a));
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.EmptyNativeProviderExports, canaries.load(&local));
    _ = entry.object.orderedRemove("provider_fixture");
    try f.c.writeJson(path, .{ .schema = 1, .canaries = .{entry} });
    try std.testing.expectError(error.NativeProviderExportsWithoutFixture, canaries.load(&local));
}

const candidates = @import("validation/candidates.zig");
const facts = candidates.facts;
const baseline = @import("validation/baseline.zig");
const canaries = @import("validation/native_canaries.zig");
const freeze = @import("validation/freeze_facts.zig");
const provenance = @import("validation/provenance.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqualStrings;
const io = std.testing.io;
const zero_hash = &@as([64]u8, @splat('0'));
test "nested validation propagates each independent toolchain selection without unsupported options" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const toolchain = @import("validation/toolchain.zig");
    for ([_]u3{ 0, 1, 2, 4, 7 }) |mask| {
        const selected: toolchain.Selection = .{
            .zllvm = if (mask & 1 != 0) "/selected compiler/bin/z_llvm" else "zig-out/bin/z_llvm",
            .emitter = if (mask & 2 != 0) "/selected emitter/zig" else "../ziglang/build/stage4/bin/zig",
            .source = if (mask & 4 != 0) "/selected source/ziglang" else "../ziglang",
        };
        for ([_]toolchain.Consumer{ .program, .upstream_c, .input_program }) |consumer| {
            const command = try selected.command(f.c.a, consumer, "/evidence with spaces", &.{});
            const args = try u.Args.parse(f.c.a, command[4..], if (consumer == .input_program) &.{ "output-root", "zllvm", "zig-emitter" } else &.{ "output-root", "zllvm", "zig-emitter", "zig-source" }, &.{});
            try equal(selected.zllvm, try args.require("zllvm"));
            try equal(selected.emitter, try args.require("zig-emitter"));
            try equal("/evidence with spaces", try args.require("output-root"));
            if (consumer == .input_program) try expect(args.get("zig-source") == null) else try equal(selected.source, try args.require("zig-source"));
        }
    }
}
test "compiler receipts cannot attribute a different or replaced compiler binary" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const toolchain = @import("validation/toolchain.zig");
    const compiler = try f.write("compiler", "original compiler");
    try equal("unrecorded", try u.str(try toolchain.compilerBuild(&f.c, compiler), "status"));
    const receipt = try f.c.fmt("{s}.build.json", .{compiler});
    try f.c.writeJson(receipt, .{ .schema = "zllvm-compiler-build-v1", .compiler_sha256 = try f.c.digest(compiler), .build_mode = "ReleaseFast" });
    const recorded = try toolchain.compilerBuild(&f.c, compiler);
    try equal("recorded", try u.str(recorded, "status"));
    try equal("ReleaseFast", try u.str(try u.get(recorded, "identity"), "build_mode"));
    const alias = try f.path("compiler-alias");
    _ = try f.c.capture(&.{ "ln", "-s", compiler, alias });
    try expect(u.json.eql(recorded, try toolchain.compilerBuild(&f.c, alias)));
    try f.c.write(compiler, "replacement compiler");
    try std.testing.expectError(error.CompilerBuildReceiptMismatch, toolchain.compilerBuild(&f.c, compiler));
    try f.c.write(receipt, "{truncated");
    if (toolchain.compilerBuild(&f.c, compiler)) |_| return error.AcceptedCorruptReceipt else |_| {}
}
test "toolchain provenance detects selected binary changes and retains requested paths" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const toolchain = @import("validation/toolchain.zig");
    const compiler = try f.write("compiler", "compiler");
    const emitter = try f.write("emitter", "emitter");
    const before = try toolchain.record(&f.c, compiler, emitter, f.c.root);
    try equal(compiler, try u.str(before, "zllvm"));
    try equal(emitter, try u.str(before, "zig_emitter"));
    try equal(f.c.root, try u.str(before, "zig_source"));
    try toolchain.verify(&f.c, before);
    try f.c.write(emitter, "changed emitter");
    try std.testing.expectError(error.SelectedToolchainChanged, toolchain.verify(&f.c, before));
}
test "command publications match legacy bytes after success failure timeout and launch failure" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    const commands = [_][]const []const u8{
        &.{ "/bin/sh", "-c", "printf 'a\\000b'; printf warning >&2" },
        &.{ "/bin/sh", "-c", "exit 7" },
        &.{ "/bin/sleep", "30" },
        &.{try f.path("missing-command")},
    };
    for (commands, [_]i64{ 0, 7, 124, 127 }, 0..) |command, expected, index| {
        const result = try runner.run(command, try f.path(try f.c.fmt("command-{d}", .{index})), &f.c.env, .{ .timeout_ms = if (index == 2) 20 else 5000 });
        try std.testing.expectEqual(expected, result.code);
        const legacy = try std.json.Stringify.valueAlloc(f.c.a, runner.commands, .{ .whitespace = .indent_2 });
        try equal(try f.c.fmt("{s}\n", .{legacy}), try f.c.read(try f.path("commands.json")));
    }
}
test "compiled harness reuse rejects missing corrupt and changed source artifacts" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const harnesses = @import("validation/linked_harness.zig");
    const source = try f.write("harness.zig", "unchanged harness source");
    const object = try f.write("harness.o", "compiled harness object");
    const emitter = try u.toValue(f.c.a, .{ .path = "/pinned/emitter", .target = "x86_64-linux-gnu" });
    const harness: harnesses.Compiled = .{
        .source = source,
        .source_sha256 = try f.c.digest(source),
        .object = object,
        .object_sha256 = try f.c.digest(object),
        .mode = "ReleaseSafe",
        .emitter = emitter,
        .producer_commands = .{ 0, 1 },
    };
    const command = try harness.linkCommand(&f.c, "/subject.o", "/executable");
    try equal("/pinned/emitter", command[0]);
    try expect(u.contains(command, "-fno-lld") and u.contains(command, "-fcompiler-rt") and u.contains(command, "-fno-lto") and u.contains(command, "-OReleaseSafe"));
    try expect(u.contains(command, object) and !u.contains(command, source));
    try f.c.write(object, "corrupt object");
    try std.testing.expectError(error.HarnessArtifactChanged, harness.linkCommand(&f.c, "/subject.o", "/executable"));
    try f.c.write(object, "compiled harness object");
    try f.c.write(source, "different harness source");
    try std.testing.expectError(error.HarnessSourceChanged, harness.linkCommand(&f.c, "/subject.o", "/executable"));
    try f.c.write(source, "unchanged harness source");
    try std.Io.Dir.cwd().deleteFile(io, object);
    try std.testing.expectError(error.FileNotFound, harness.linkCommand(&f.c, "/subject.o", "/executable"));
}
test "library identity includes content additions removals and rejects untracked symlink dependencies" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const toolchain = @import("validation/toolchain.zig");
    const file = try f.write("dependency", "first");
    const first = try toolchain.libraryIdentity(&f.c, f.directory);
    try f.c.write(file, "other");
    try expect(!u.json.eql(first, try toolchain.libraryIdentity(&f.c, f.directory)));
    try f.c.write(file, "first");
    _ = try f.write("added", "new dependency");
    try expect(!u.json.eql(first, try toolchain.libraryIdentity(&f.c, f.directory)));
    try std.Io.Dir.cwd().deleteFile(io, try f.path("added"));
    try expect(u.json.eql(first, try toolchain.libraryIdentity(&f.c, f.directory)));
    _ = try f.c.capture(&.{ "ln", "-s", file, try f.path("linked") });
    try std.testing.expectError(error.UnsupportedZigLibraryFileType, toolchain.libraryIdentity(&f.c, f.directory));
}
test "file corpus isolates working directories and checks files and error observations" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const cases = @import("validation/program_cases.zig");
    const manifest = try u.toValue(f.c.a, .{
        .output_directory = "out",
        .cases = .{
            .{ .id = "copy", .args = .{ "-c", "cat input > out/result; printf warning >&2; exit 3" }, .input_files = .{ .input = "a\x00b\n" }, .expected = .{ .completed = true, .exit_status = 3, .stdout = "", .stderr = "warning", .files = .{ .result = "a\x00b\n" } } },
            .{ .id = "empty", .args = .{ "-c", "test ! -e out/result && test ! -e input" }, .input_files = u.object(f.c.a), .expected = .{ .completed = true, .exit_status = 0, .stdout = "", .stderr = "", .files = u.object(f.c.a) } },
        },
    });
    try cases.validate(&f.c, manifest);
    var runner = Runner.init(&f.c, f.directory);
    var report = u.object(f.c.a);
    var row = u.object(f.c.a);
    try cases.observe(&f.c, &runner, manifest, "/bin/sh", f.directory, .reference, &f.c.env, &report, &row);
    try cases.observe(&f.c, &runner, manifest, "/bin/sh", f.directory, .local, &f.c.env, &report, &row);
    try std.testing.expectEqual(@as(i64, 2), (try u.get(report, "matched_inputs")).integer);
    try std.testing.expectEqual(@as(i64, 12), (try u.get(report, "negative_controls")).integer);
    for (runner.commands.array.items) |command| try expect(u.isWithin(f.directory, try u.str(command, "cwd")));
}
test "file corpus rejects traversal, overlapping inputs, duplicate cases and symlink outputs" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const cases = @import("validation/program_cases.zig");
    for ([_][]const u8{ "", "/tmp/file", "../file", "a/../b", "a//b", "./a", "a/", "a\\b", "a\x00b" }) |path| try std.testing.expectError(error.InvalidCasePath, cases.relativePath(path));
    try cases.relativePath("nested/input.html");
    var manifest = try u.toValue(f.c.a, .{ .output_directory = "out", .cases = .{.{ .id = "duplicate", .args = .{}, .input_files = .{ .@"out/file" = "" }, .expected = .{ .completed = true, .exit_status = 0, .stdout = "", .stderr = "", .files = u.object(f.c.a) } }} });
    try std.testing.expectError(error.OverlappingCasePaths, cases.validate(&f.c, manifest));
    try u.put(f.c.a, &manifest.object.getPtr("cases").?.array.items[0], "input_files", u.object(f.c.a));
    try u.add(manifest.object.getPtr("cases").?, (try u.get(manifest, "cases")).array.items[0]);
    try std.testing.expectError(error.InvalidCaseId, cases.validate(&f.c, manifest));
    const out = try f.path("out");
    try f.c.mkdir(out);
    _ = try f.c.capture(&.{ "ln", "-s", "/dev/null", try f.c.join(&.{ out, "escape" }) });
    try std.testing.expectError(error.UnexpectedOutputFileType, cases.fileTree(&f.c, out));
}
test "input corpus requires ordinary exit and exact stdout and stderr" {
    const matches = @import("validation/input_program.zig").matches;
    try expect(matches(true, 2, "", "incomplete\n", 2, "", "incomplete\n"));
    try expect(!matches(false, 124, "", "", 124, "", ""));
    try expect(!matches(true, 0, "ok", "", 2, "ok", ""));
    try expect(!matches(true, 0, "wrong", "", 0, "ok", ""));
    try expect(!matches(true, 0, "ok", "extra", 0, "ok", ""));
}
test "file stdin is replayed from the beginning and recorded by hash" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    const input = try f.path("input");
    try f.c.write(input, "a\x00b\n");
    for ([_][]const u8{ "first", "second" }) |name| {
        const result = try runner.run(&.{"/bin/cat"}, try f.path(name), &f.c.env, .{ .stdin_file = input });
        try expect(result.completed);
        try std.testing.expectEqual(@as(i64, 0), result.code);
        try equal("a\x00b\n", try f.c.read(try f.path(try f.c.fmt("{s}.stdout", .{name}))));
    }
    for (runner.commands.array.items) |record| {
        try equal(input, try u.str(record, "stdin"));
        try equal(try f.c.digest(input), try u.str(record, "stdin_sha256"));
    }
}
test "command logs preserve independent positional writers and final error trace" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const config = @import("test_options");
    var runner = Runner.init(&f.c, f.directory);
    const log_fixture = try f.c.join(&.{config.log_fixture});
    const direct = try runner.run(&.{log_fixture}, try f.path("direct"), &f.c.env, .{});
    try std.testing.expectEqual(@as(i64, 1), direct.code);
    try equal("before\x00out\nafter\n", try f.c.read(try f.path("direct.stdout")));
    const direct_err = try f.c.read(try f.path("direct.stderr"));
    try expect(std.mem.startsWith(u8, direct_err, "diagnostic\nerror: IntentionalLogFailure\n"));
    const merged = try runner.run(&.{ try f.c.join(&.{config.checked_runner}), "--output-root", f.directory, "merged", "--", log_fixture }, try f.path("checked"), &f.c.env, .{});
    try std.testing.expectEqual(@as(i64, 1), merged.code);
    const log = try f.c.read(try f.path("merged.log"));
    try expect(std.mem.startsWith(u8, log, "before\x00out\ndiagnostic\nafter\nerror: IntentionalLogFailure\n"));
}
test "real program JSON summary preserves the prior success and failure log contract" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const success = try u.toValue(f.c.a, .{ .local_executions = 3, .matched_program_modes = 3, .reference_executions = 3, .status = "passed" });
    try equal("{\"local_executions\": 3, \"matched_program_modes\": 3, \"reference_executions\": 3, \"status\": \"passed\"}", try @import("validation/program.zig").summaryJson(&f.c, success));
    const blocked = try u.toValue(f.c.a, .{ .local_executions = 0, .matched_program_modes = 0, .reference_executions = 1, .status = "blocked" });
    try equal("{\"local_executions\": 0, \"matched_program_modes\": 0, \"reference_executions\": 1, \"status\": \"blocked\"}", try @import("validation/program.zig").summaryJson(&f.c, blocked));
}
test "program runtime linking requires an explicit known manifest driver without a conflicting linker" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const program = @import("validation/program.zig");
    var args: u.Args = .{ .values = std.StringHashMap([]const u8).init(f.c.a) };
    var manifest = u.object(f.c.a);
    try expect(try program.linkDriver(args, manifest) == .system);
    try u.put(f.c.a, &manifest, "link_driver", u.s("zig-compiler-rt"));
    try expect(try program.linkDriver(args, manifest) == .zig_compiler_rt);
    try args.values.put("linker", "cc");
    try std.testing.expectError(error.ConflictingProgramLinker, program.linkDriver(args, manifest));
    try u.put(f.c.a, &manifest, "link_driver", u.s("system"));
    try expect(try program.linkDriver(args, manifest) == .system);
    try u.put(f.c.a, &manifest, "link_driver", u.s("unknown"));
    try std.testing.expectError(error.UnsupportedProgramLinkDriver, program.linkDriver(args, manifest));
}
test "native canary compiler accepts a positive decimal command deadline" {
    try std.testing.expectEqual(@as(u32, 120_000), try canaries.compileTimeoutMs(null));
    try std.testing.expectEqual(@as(u32, 900_000), try canaries.compileTimeoutMs("900000"));
    try std.testing.expectEqual(@as(u32, 7), try canaries.compileTimeoutMs("0007"));
    for ([_][]const u8{ "", "0", "-1", "+1", "1_000", " 7", "7s", "4294967296" }) |invalid| {
        try std.testing.expectError(error.InvalidNativeCanaryCompileTimeout, canaries.compileTimeoutMs(invalid));
    }
}

test "program compile budget is explicit and rejects invalid manifest values" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const program = @import("validation/program.zig");
    var manifest = u.object(f.c.a);
    try std.testing.expectEqual(@as(u32, 120_000), try program.compileTimeoutMs(manifest));
    try u.put(f.c.a, &manifest, "compile_timeout_ms", u.n(900_000));
    try std.testing.expectEqual(@as(u32, 900_000), try program.compileTimeoutMs(manifest));
    for ([_]u.Value{ u.n(0), u.n(-1), u.n(@as(i64, std.math.maxInt(u32)) + 1), u.s("900000"), u.b(true), .{ .float = 1.5 } }) |invalid| {
        try u.put(f.c.a, &manifest, "compile_timeout_ms", invalid);
        try std.testing.expectError(error.InvalidProgramCompileTimeout, program.compileTimeoutMs(manifest));
    }
}
test "program report distinguishes a silent timeout from an ordinary exit with the same code" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const program = @import("validation/program.zig");
    var runner = Runner.init(&f.c, f.directory);
    var row = u.object(f.c.a);
    try expect(!try program.runStage(&f.c, &runner, &row, "local-compile", &.{ "/bin/sh", "-c", "exec sleep 30" }, try f.path("timeout"), &f.c.env, .{ .timeout_ms = 20 }));
    try equal("local-compile", try u.str(row, "failure_stage"));
    try equal("", try u.json.text(try u.get(row, "diagnostic")));
    const timeout = try u.get(row, "failed_command");
    try equal("timed_out", try u.str(timeout, "outcome"));
    try std.testing.expectEqual(@as(i64, 124), try u.json.integer(try u.get(timeout, "returncode")));
    try std.testing.expectEqual(@as(i64, 20), try u.json.integer(try u.get(timeout, "timeout_ms")));
    try expect((try u.json.integer(try u.get(timeout, "actual_returncode"))) < 0);
    try expect(!try program.runStage(&f.c, &runner, &row, "selection-owner-manifest", &.{ "/bin/sh", "-c", "printf ordinary >&2; exit 124" }, try f.path("exit"), &f.c.env, .{}));
    const exited = try u.get(row, "failed_command");
    try equal("completed", try u.str(exited, "outcome"));
    try std.testing.expectEqual(@as(i64, 124), try u.json.integer(try u.get(exited, "actual_returncode")));
    try equal("ordinary", try u.str(row, "diagnostic"));
}
test "command wrapper preserves binary log, durable failure, cancellation and owned child cleanup" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const config = @import("test_options");
    const probe = try f.c.join(&.{config.checked_runner});
    var runner = Runner.init(&f.c, f.directory);
    const result = try runner.run(&.{ probe, "--output-root", f.directory, "nonzero", "--", "/bin/sh", "-c", "printf 'a\\000b'; printf error >&2; exit 7" }, try f.path("probe"), &f.c.env, .{});
    try std.testing.expectEqual(@as(i64, 7), result.code);
    try equal("a\x00berror", try f.c.read(try f.path("nonzero.log")));
    try equal("finished", try u.str(try f.c.load(try f.path("nonzero.json")), "status"));
    var broken_env = try f.c.cleanEnvironment();
    try broken_env.put("PATH", f.directory);
    try std.testing.expectEqual(@as(i64, 2), (try runner.run(&.{ probe, "--output-root", f.directory, "telemetry-failed", "--", "/bin/true" }, try f.path("broken"), &broken_env, .{})).code);
    try equal("failed", try u.str(try f.c.load(try f.path("telemetry-failed.json")), "status"));
    var child = try u.process.Child.spawn(f.c.gpa, io, .{ .argv = &.{ probe, "--output-root", f.directory, "canceled", "--", "/bin/sh", "-c", "trap '' TERM; sleep 30" }, .cwd = .{ .path = f.c.root }, .environ_map = &f.c.env });
    defer child.deinit();
    const record_path = try f.path("canceled.json");
    const deadline = std.Io.Clock.awake.now(io).addDuration(.fromMilliseconds(5000));
    while (!u.exists(io, record_path)) {
        if (std.Io.Clock.awake.now(io).nanoseconds > deadline.nanoseconds) return error.CommandDidNotStart;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    const running = try f.c.load(record_path);
    const command_pid = try u.json.integer(try u.get(running, "pid"));
    try std.testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.errno(std.os.linux.kill(child.pid.?, .TERM)));
    try std.testing.expectEqual(@as(i64, 143), u.returnCode(try child.waitUntil(std.Io.Clock.awake.now(io).addDuration(.fromMilliseconds(6000)), null)));
    const final = try f.c.load(record_path);
    try equal("canceled", try u.str(final, "outcome"));
    try std.testing.expectEqual(@as(i64, 143), try u.json.integer(try u.get(final, "returncode")));
    try std.testing.expectEqual(std.os.linux.E.SRCH, std.os.linux.errno(std.os.linux.kill(@intCast(command_pid), @fromBackingInt(@intCast(0)))));
}
test "AIR telemetry records raw and cache inode allocation without following unrelated directories" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const raw_root = try f.path("raw");
    const cache_root = try f.path("cache");
    try f.c.mkdir(try f.c.join(&.{ raw_root, "ReleaseFast/work-test" }));
    try f.c.mkdir(try f.c.join(&.{ cache_root, "ReleaseFast/export" }));
    try f.c.write(try f.c.join(&.{ raw_root, "ReleaseFast/work-test/compiler.air" }), "raw");
    try f.c.write(try f.c.join(&.{ cache_root, "ReleaseFast/export/probe.air" }), "cache");
    const sample = try @import("validation/telemetry.zig").airFiles(&f.c, raw_root, cache_root);
    try std.testing.expectEqual(@as(usize, 2), sample.array.items.len);
    try equal("raw", try u.str(sample.array.items[0], "role"));
    try std.testing.expectEqual(@as(i64, 3), try u.json.integer(try u.get(sample.array.items[0], "bytes")));
    try expect(try u.json.integer(try u.get(sample.array.items[0], "allocated_bytes")) > 0);
}
test "mode stability, defined results and effect maxima control deterministic rank" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const base: facts.Fact = .{ .signature = "fn () u32", .instructions = 2, .calls = 0, .global_refs = 0, .runtime_refs = 0, .undefined_result = false, .typed_sha256 = zero_hash };
    var modes: candidates.Modes = undefined;
    var classes = candidates.Inventory.init(f.c.a);
    for (&modes) |*mode| {
        mode.* = .{ .functions = std.StringHashMap(facts.Fact).init(f.c.a), .duplicates = &.{}, .descriptor_sha256 = zero_hash };
        for ([_][]const u8{ "defined", "undefined", "unstable", "global", "calls" }) |name| {
            try mode.functions.put(name, base);
            try classes.put(name, .{ .signature_class = "internal-callable", .harnessable_reason = "harnessable:leaf_no_refs_supported" });
        }
        mode.functions.getPtr("undefined").?.undefined_result = true;
        mode.functions.getPtr("undefined").?.instructions = 1;
    }
    modes[1].functions.getPtr("unstable").?.signature = "fn () u64";
    modes[2].functions.getPtr("global").?.global_refs = 3;
    modes[1].functions.getPtr("calls").?.calls = 1;
    const selection = try candidates.derive(f.c.a, modes, classes);
    try equal("unstable", selection.rejected[0]);
    for (selection.rows, [_][]const u8{ "defined", "calls", "global", "undefined" }) |row, name| try equal(name, row.function);
    try equal("proven_unharnessable:undefined-result", selection.rows[3].harnessable_reason);
    try std.testing.expectEqual(@as(i64, 3), selection.rows[2].global_refs);
    const first = try candidates.render(f.c.a, selection.rows);
    var reversed = std.StringHashMap(facts.Fact).init(f.c.a);
    for ([_][]const u8{ "calls", "global", "unstable", "undefined", "defined" }) |name| try reversed.put(name, modes[0].functions.get(name).?);
    modes[0].functions = reversed;
    try equal(first, try candidates.render(f.c.a, (try candidates.derive(f.c.a, modes, classes)).rows));
}
test "input authority, rejection digest and frozen manifest binding are checked" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var args: u.Args = .{ .values = std.StringHashMap([]const u8).init(f.c.a) };
    try std.testing.expectError(error.CompleteInputAuthorityRequired, candidates.checkInputAuthority(args));
    try args.values.put("facts-manifest", "unused");
    try candidates.checkInputAuthority(args);
    try args.values.put("releasefast-air", "unused");
    try std.testing.expectError(error.ConflictingInputAuthorities, candidates.checkInputAuthority(args));
    const names = [_][]const u8{ "empty", "unstable" };
    try std.testing.expectEqual(@as(i64, 2), try facts.rejectionCount(try u.toValue(f.c.a, .{ .unstable_signatures_or_empty_bodies_count = 2 })));
    try std.testing.expectEqual(@as(i64, 2), try facts.rejectionCount(try u.toValue(f.c.a, .{ .unstable_signatures_or_empty_bodies = names })));
    try expect(!std.mem.eql(u8, try facts.rejectionDigest(f.c.a, &names), try facts.rejectionDigest(f.c.a, &.{ "other", "unstable" })));
    const authority_path = try f.c.join(&.{"docs/evidence/real_candidates_release_v3_migration.json"});
    const authority = try f.c.load(authority_path);
    var manifest = try f.c.load(try f.c.join(&.{"docs/evidence/real_candidates_release_v3_facts_manifest.json"}));
    const pin = try u.str(authority, "source_pin");
    const inventory_hash = try u.str(manifest, "releasefast_inventory_sha256");
    try candidates.validateAuthority(&f.c, manifest, authority, pin, inventory_hash, try f.c.digest(authority_path));
    try u.put(f.c.a, &manifest, "rows", u.n(1));
    try std.testing.expectError(error.FrozenAuditMismatch, candidates.validateAuthority(&f.c, manifest, authority, pin, inventory_hash, try f.c.digest(authority_path)));
}
test "output policy rejects existing paths and symlink escapes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try std.testing.expectError(error.PathAlreadyExists, f.c.newOutput(f.directory));
    try std.testing.expectError(error.ValidationFailed, f.c.ownedPath("/tmp/outside-project-validation"));
    _ = try f.c.capture(&.{ "ln", "-s", "/tmp", try f.path("escape") });
    try std.testing.expectError(error.ValidationFailed, f.c.ownedPath(try f.path("escape/new")));
    try equal(try f.path("new/evidence"), try f.c.ownedPath(try f.path("new/evidence")));
}
test "ownership rejects missing, duplicate, foreign and fallback functions" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try canaries.owners(&f.c, "row_identity\tselection_owner\nf\tcomposed_cfg\n", &.{"f"});
    for ([_][]const u8{ "", "f\tcomposed_cfg\nf\tcomposed_cfg\n", "g\tcomposed_cfg\n", "f\tlegacy\n" }) |body| try std.testing.expectError(error.CanaryEscapedComposedLowering, canaries.owners(&f.c, try f.c.fmt("row_identity\tselection_owner\n{s}", .{body}), &.{"f"}));
    const names = try baseline.definedNames(f.c.a, "define i32 @plain() {\n}\ndefine i32 @\"quoted.name\"() {\n}\n");
    try expect(u.contains(names, "plain") and u.contains(names, "quoted.name"));
}
test "benchmark median and median absolute deviation" {
    const s = try baseline.stats(std.testing.allocator, &.{ 1, 5, 3, 100, 2 });
    try std.testing.expectEqual(@as(f64, 3), s.median);
    try std.testing.expectEqual(@as(f64, 2), s.mad);
    const even = try baseline.stats(std.testing.allocator, &.{ 1, 2, 4, 7 });
    try std.testing.expectEqual(@as(f64, 3), even.median);
    try std.testing.expectEqual(@as(f64, 1.5), even.mad);
    try std.testing.expectError(error.EmptySamples, baseline.stats(std.testing.allocator, &.{}));
}
test "freezer replays raw population and preserves original descriptors" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const pin = u.trim(try f.c.read(try f.c.join(&.{"docs/evidence/ziglang_pin.txt"})));
    var classes = candidates.Inventory.init(f.c.a);
    var bodies: std.ArrayList([]const u8) = .empty;
    var table: std.Io.Writer.Allocating = .init(f.c.a);
    try table.writer.writeAll("function\tsignature_class\tharnessable_reason\n");
    for (0..101) |i| {
        const name = if (i < 4) ([_][]const u8{ "link.MachO.CodeSignature.Requirements.size", "link.MachO.CodeSignature.Requirements.slotType", "link.MachO.CodeSignature.Signature.size", "link.MachO.CodeSignature.Signature.slotType" })[i] else try f.c.fmt("z-function-{d:0>3}", .{i});
        try bodies.append(f.c.a, try function(&f.c, name, 1));
        try classes.put(name, .{ .signature_class = "internal-callable", .harnessable_reason = "harnessable:leaf_no_refs_supported" });
        try table.writer.print("{s}\tinternal-callable\tharnessable:leaf_no_refs_supported\n", .{name});
    }
    const inventory_path = try f.write("inventory.tsv", table.written());
    var modes: candidates.Modes = undefined;
    var inputs = u.object(f.c.a);
    for (u.modes, 0..) |mode, i| {
        const path = try raw(&f, mode, pin, bodies.items);
        modes[i] = try facts.scan(&f.c, path, mode, pin);
        try u.put(f.c.a, &inputs, mode, try u.toValue(f.c.a, .{ .path = try provenance.relative(&f.c, path), .sha256 = modes[i].descriptor_sha256, .unambiguous_functions = modes[i].functions.count(), .ambiguous_symbols_excluded = modes[i].duplicates }));
    }
    const selection = try candidates.derive(f.c.a, modes, classes);
    const rendered = try candidates.render(f.c.a, selection.rows);
    const candidate_path = try f.write("candidates.tsv", rendered);
    const audit_path = try f.path("audit.json");
    try f.c.writeJson(audit_path, .{ .schema = "real-candidate-migration-v3", .source_pin = pin, .inputs = inputs, .releasefast_inventory = .{ .path = try provenance.relative(&f.c, inventory_path), .sha256 = try f.c.digest(inventory_path) }, .rows = selection.rows.len, .candidate_sha256 = try u.digestBytes(f.c.a, rendered), .selected = try candidates.selected(f.c.a, selection.rows, modes), .unstable_signatures_or_empty_bodies = selection.rejected });
    var args: u.Args = .{ .values = std.StringHashMap([]const u8).init(f.c.a) };
    for ([_][]const u8{ "audit", "candidates", "output-root", "manifest", "proof" }, [_][]const u8{ audit_path, candidate_path, try f.path("facts"), try f.path("manifest.json"), try f.path("proof.json") }) |key, val| try args.values.put(key, val);
    try freeze.freeze(&f.c, args);
    const proof = try f.c.load(try f.path("proof.json"));
    try expect((try u.get(proof, "all_function_facts_equal")).bool and (try u.get(proof, "every_selected_audit_field_equal")).bool);
    for (u.modes, modes) |mode, before| try equal(before.descriptor_sha256, try f.c.digest(try f.path(try f.c.fmt("{s}.air", .{mode}))));
    try std.testing.expectError(error.EvidenceAlreadyExists, freeze.freeze(&f.c, args));
}
const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    temporary: std.testing.TmpDir,
    c: u.Context,
    directory: []const u8,
    fn init(f: *Fixture) !void {
        f.arena = .init(std.testing.allocator);
        const a = f.arena.allocator();
        f.temporary = std.testing.tmpDir(.{});
        f.directory = try f.temporary.dir.realPathFileAlloc(io, ".", a);
        f.c = .{ .a = a, .gpa = std.testing.allocator, .io = io, .root = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", a), .env = try std.testing.environ.createMap(a), .quiet = true };
    }
    fn deinit(f: *Fixture) void {
        f.temporary.cleanup();
        f.arena.deinit();
    }
    fn path(f: *Fixture, name: []const u8) ![]const u8 {
        return f.c.join(&.{ f.directory, name });
    }
    fn write(f: *Fixture, name: []const u8, bytes: []const u8) ![]const u8 {
        const destination = try f.path(name);
        try f.c.write(destination, bytes);
        return destination;
    }
};
test "storage closure uses the agreed report path even with an identical sibling" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const native = .{ .mode = "apply", .status = "complete", .current_integrity_verified = true, .removed = 1, .reclaimed_allocated_file_bytes = 4096 };
    const report = try f.path("report.json");
    try f.c.writeJson(report, native);
    const report_bytes = try f.c.read(report);
    const report_sha = try f.c.digest(report);
    const log = try f.write("collector.log", "done\n");
    _ = try f.write("terminal.exit", "0\n");
    const storage = try f.path("storage.json");
    for ([_][]const u8{ "report.json", "absent-sibling.json" }, 0..) |name, index| {
        _ = try f.write("collection.path", try f.c.fmt("{s}\n", .{name}));
        const tx = .{ .phase = "after_all_consumers", .file = .{ .path = name, .bytes = report_bytes.len, .sha256 = report_sha }, .mode = native.mode, .status = native.status, .current_integrity_verified = native.current_integrity_verified, .removed = native.removed, .reclaimed_allocated_file_bytes = native.reclaimed_allocated_file_bytes };
        try f.c.writeJson(storage, .{ .state = "disposable", .lifetime = "validation", .comparison_consumers_closed = true, .physical = .{ .present = false }, .final_collector_exit = 0, .transactions = .{tx}, .final_log = .{ .path = log, .bytes = 5, .sha256 = try f.c.digest(log) } });
        const result = storage_closure.verify(f.c.a, io, f.directory, storage, f.directory);
        if (index == 0) {
            try std.testing.expectEqualStrings(try f.c.read(storage), try result);
        } else {
            try std.testing.expectError(error.TerminalReportNotFound, result);
            try std.testing.expectEqualStrings(report_sha, try f.c.digest(report));
        }
    }
}

test "quoted TSV preserves tabs, quotes, Unicode and multiline fields" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const text = "name\treason\n\"a\tb\"\t\"say \"\"yes\"\"\nnext\"\nλ\tx\n";
    const table = try candidates.tsv.parse(f.c.a, text);
    try equal("a\tb", table.rows[0][0]);
    try equal("say \"yes\"\nnext", table.rows[0][1]);
    var out: std.Io.Writer.Allocating = .init(f.c.a);
    try candidates.tsv.row(&out.writer, table.header);
    for (table.rows) |row| try candidates.tsv.row(&out.writer, row);
    try equal(text, out.written());
    try std.testing.expectError(error.UnterminatedQuotedField, candidates.tsv.parse(f.c.a, "a\n\"broken"));
    try std.testing.expectError(error.InvalidTableWidth, candidates.tsv.parse(f.c.a, "a\tb\n1\n"));
}
test "runner retains binary output, exit status, signals, timeout and launch failure" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    const binary = try f.path("binary");
    try std.testing.expectEqual(@as(i64, 7), (try runner.run(&.{ "/bin/sh", "-c", "printf 'a\\000b'; printf diagnostic >&2; exit 7" }, binary, &f.c.env, .{})).code);
    try equal("a\x00b", try f.c.read(try f.c.fmt("{s}.stdout", .{binary})));
    try equal("diagnostic", try f.c.read(try f.c.fmt("{s}.stderr", .{binary})));
    try std.testing.expectEqual(@as(i64, -15), (try runner.run(&.{ "/bin/sh", "-c", "kill -TERM $$" }, try f.path("signal"), &f.c.env, .{})).code);
    try std.testing.expectEqual(@as(i64, 124), (try runner.run(&.{ "/bin/sh", "-c", "sleep 30" }, try f.path("timeout"), &f.c.env, .{ .timeout_ms = 20 })).code);
    try equal("timed_out", try u.str(runner.commands.array.items[2], "outcome"));
    try std.testing.expectEqual(@as(i64, 127), (try runner.run(&.{try f.path("absent-command")}, try f.path("missing"), &f.c.env, .{})).code);
    const persisted = try f.c.load(try f.path("commands.json"));
    try std.testing.expectEqual(@as(usize, 4), persisted.array.items.len);
    try equal("launch_failed", try u.str(persisted.array.items[3], "outcome"));
}
test "measurement runner keeps its deadline when stdout uses an explicit output file" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    const output = try f.path("measurement.out");
    const result = try runner.run(&.{ "/bin/sh", "-c", "exec sleep 30" }, try f.path("measurement"), &f.c.env, .{ .stdout_file = output, .timeout_ms = 100 });
    try std.testing.expectEqual(@as(i64, 124), result.code);
    const persisted = try f.c.load(try f.path("commands.json"));
    try equal("timed_out", try u.str(persisted.array.items[0], "outcome"));
    try equal(output, try u.str(persisted.array.items[0], "stdout"));
    try expect((try u.json.integer(try u.get(persisted.array.items[0], "actual_returncode"))) < 0);
}

test "observations reject wrong output, nonzero status and stderr" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    try runner.observe("/bin/sh", &.{ "-c", "printf 'val=123\\n'" }, 0, "val=123\n", try f.path("matching"), &f.c.env);
    for ([_][]const u8{ "printf 'val=456\\n'", "exit 1", "printf 'val=123\\n'; printf failure >&2" }, 0..) |command, i| try std.testing.expectError(error.ValidationFailed, runner.observe("/bin/sh", &.{ "-c", command }, 0, "val=123\n", try f.path(try f.c.fmt("wrong-{d}", .{i})), &f.c.env));
}
test "owned group cleans descendants after leader exits" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var runner = Runner.init(&f.c, f.directory);
    _ = try runner.run(&.{ "/bin/sh", "-c", "sleep 30 & printf '%s\\n' \"$!\"" }, try f.path("descendant"), &f.c.env, .{});
    const pid = u.trim(try f.c.read(try f.path("descendant.stdout")));
    const status_path = try f.c.fmt("/proc/{s}/stat", .{pid});
    const deadline = std.Io.Clock.awake.now(io).addDuration(.fromSeconds(2));
    // The provider joins its leader and kills the group. Grandchildren still
    // need a kernel scheduling turn to observe SIGKILL; they are not our waitpid children.
    while (true) {
        const state = f.c.read(status_path) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        const end = std.mem.lastIndexOfScalar(u8, state, ')') orelse return error.InvalidProcStat;
        if (state[end + 2] == 'Z' or state[end + 2] == 'X') return;
        if (std.Io.Clock.awake.now(io).nanoseconds >= deadline.nanoseconds) return error.DescendantSurvivedGroupCleanup;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}
test "ELF repacking preserves contract while code and symbol mutations differ" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const source = try f.write("probe.s", ".text\n.globl probe\n.type probe,@function\nprobe:\n call external\n ret\n.size probe,.-probe\n.data\n.byte 7,8,9\n");
    const original = try f.path("probe.o");
    const repacked = try f.path("repacked.o");
    _ = try f.c.capture(&.{ "cc", "-c", source, "-o", original });
    _ = try f.c.capture(&.{ "ld", "-r", original, "-o", repacked });
    const bytes = try f.c.read(original);
    const contract = try elf.parse(f.c.a, bytes);
    try expect(u.json.eql(contract, try elf.parse(f.c.a, try f.c.read(repacked))));
    try expect((try u.get(contract, "relocations")).array.items.len > 0);
    const changed = try f.c.a.dupe(u8, bytes);
    const table = std.mem.readInt(u64, changed[40..48], .little);
    const count = std.mem.readInt(u16, changed[60..62], .little);
    for (0..count) |i| {
        const at = table + i * 64;
        if (std.mem.readInt(u64, changed[at + 8 ..][0..8], .little) & 4 != 0 and std.mem.readInt(u64, changed[at + 32 ..][0..8], .little) > 0) {
            changed[std.mem.readInt(u64, changed[at + 24 ..][0..8], .little)] ^= 1;
            break;
        }
    }
    try expect(!u.json.eql(contract, try elf.parse(f.c.a, changed)));
    try expect(!u.json.eql(contract, try elf.parse(f.c.a, try std.mem.replaceOwned(u8, f.c.a, bytes, "external\x00", "altered!\x00"))));
}
fn frame(c: *u.Context, key: []const u8, bytes: []const u8) ![]const u8 {
    return c.fmt("{s}={d}\n{s}\n", .{ key, bytes.len, bytes });
}
fn function(c: *u.Context, name: []const u8, count: usize) ![]const u8 {
    return c.fmt("function_begin\n{s}{s}instruction_count={d}\nmain_body_count=1\nliveness=present\n{s}{s}{s}function_end\n", .{
        try frame(c, "name_bytes", name),                                                                                           try frame(c, "type_bytes", "fn () u32"), count, try frame(c, "air_bytes", ""), try frame(c, "structured_air_bytes", ""),
        try frame(c, "structured_air_v2_bytes", "structured_air-v2\ntyped_inst|0|ret|8|noreturn|un_op|0\nstructured_air_v2_end\n"),
    });
}
fn descriptor(c: *u.Context, mode: []const u8, functions: []const []const u8) ![]const u8 {
    return c.fmt("zllvm-air-export-v1\ncontract_version=1\npayload=zig-air-print-v1\nproducer=test\nroot_source=main.zig\nwrapper=main.zig\nmode={s}\ntarget=x86_64-linux-gnu\nfunction_count={d}\nglobal_count=0\n{s}", .{ mode, functions.len, try std.mem.concat(c.a, u8, functions) });
}
fn raw(f: *Fixture, mode: []const u8, pin: []const u8, functions: []const []const u8) ![]const u8 {
    const data = try descriptor(&f.c, mode, functions);
    const path = try f.write(try f.c.fmt("{s}.air", .{mode}), data);
    _ = try f.write(try f.c.fmt("{s}.meta", .{mode}), try f.c.fmt("schema=3\nziglang_pin={s}\nmode={s}\ndescriptor_sha256={s}\n", .{ pin, mode, try u.digestBytes(f.c.a, data) }));
    return path;
}
test "raw scanner excludes ambiguities and rejects body, identity, hash and framing drift" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const path = try raw(&f, "ReleaseFast", "test", &.{ try function(&f.c, "overload", 1), try function(&f.c, "unique", 1), try function(&f.c, "overload", 1) });
    const scanned = try facts.scan(&f.c, path, "ReleaseFast", "test");
    try std.testing.expectEqual(@as(u32, 1), scanned.functions.count());
    try equal("overload", scanned.duplicates[0]);
    try expect(scanned.functions.contains("unique"));
    try std.testing.expectError(error.ValidationFailed, facts.scan(&f.c, path, "ReleaseSafe", "test"));
    const original = try f.c.read(path);
    try f.c.write(path, try f.c.fmt("{s}changed", .{original}));
    try std.testing.expectError(error.ValidationFailed, facts.scan(&f.c, path, "ReleaseFast", "test"));
    try std.testing.expectError(error.ValidationFailed, facts.scanBytes(&f.c, try descriptor(&f.c, "ReleaseFast", &.{try function(&f.c, "broken", 2)}), "ReleaseFast", zero_hash));
    try std.testing.expectError(error.ValidationFailed, facts.scanBytes(&f.c, try std.mem.replaceOwned(u8, f.c.a, original, "target=x86_64-linux-gnu", "target=aarch64-linux-gnu"), "ReleaseFast", zero_hash));
    try std.testing.expectError(error.UnexpectedExportTerminator, facts.scanBytes(&f.c, try f.c.fmt("{s}unexpected\n", .{original}), "ReleaseFast", zero_hash));
    var reader: facts.Descriptor = .{ .data = "abc\n" };
    try std.testing.expectError(error.InvalidDescriptorFrame, reader.frameSize(std.math.maxInt(usize)));
    reader = .{ .data = "truncated" };
    try std.testing.expectError(error.TruncatedDescriptorLine, reader.line());
}
test "compact facts roundtrip every field and reject tampering, duplicate keys and malformed counts" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const path = try raw(&f, "ReleaseFast", "test", &.{ try function(&f.c, "unique", 1), try function(&f.c, "duplicate", 1), try function(&f.c, "duplicate", 1) });
    const original = try facts.scan(&f.c, path, "ReleaseFast", "test");
    const output = try f.path("facts.json");
    const digest = try facts.write(&f.c, output, "ReleaseFast", "test", original);
    const reloaded = try facts.load(&f.c, output, "ReleaseFast", "test", digest, original.descriptor_sha256);
    try expect(u.json.eql(try original.functions.get("unique").?.value(f.c.a), try reloaded.functions.get("unique").?.value(f.c.a)));
    try equal("duplicate", reloaded.duplicates[0]);
    try std.testing.expectError(error.PathAlreadyExists, facts.write(&f.c, output, "ReleaseFast", "test", original));
    const bytes = try f.c.read(output);
    try f.c.write(output, try f.c.fmt("{s}changed", .{bytes}));
    try std.testing.expectError(error.ValidationFailed, facts.load(&f.c, output, "ReleaseFast", "test", digest, original.descriptor_sha256));
    const duplicate = try std.mem.replaceOwned(u8, f.c.a, bytes, "\"functions\":{", "\"functions\":{},\"functions\":{");
    try f.c.write(output, duplicate);
    try std.testing.expectError(error.DuplicateField, facts.load(&f.c, output, "ReleaseFast", "test", try u.digestBytes(f.c.a, duplicate), original.descriptor_sha256));
    for ([_][]const u8{ "schema", "source_pin", "mode", "target", "descriptor_sha256" }) |key| {
        var payload = (try u.json.parse(f.c.a, bytes)).value;
        try u.put(f.c.a, &payload, key, u.s("other"));
        try std.testing.expectError(error.ValidationFailed, facts.validate(&f.c, payload, "ReleaseFast", "test", original.descriptor_sha256));
    }
    const changes = [_]struct { key: []const u8, val: u.Value }{
        .{ .key = "instructions", .val = u.b(true) },       .{ .key = "calls", .val = u.n(-1) },                 .{ .key = "calls", .val = u.n(2) },
        .{ .key = "runtime_refs", .val = u.n(1) },          .{ .key = "global_refs", .val = .{ .float = 0.5 } }, .{ .key = "undefined_result", .val = u.n(0) },
        .{ .key = "typed_sha256", .val = u.s("unproved") },
    };
    for (changes) |change| {
        var payload = (try u.json.parse(f.c.a, bytes)).value;
        try u.put(f.c.a, payload.object.getPtr("functions").?.object.getPtr("unique").?, change.key, change.val);
        if (facts.validate(&f.c, payload, "ReleaseFast", "test", original.descriptor_sha256)) |_| return error.AcceptedMalformedFact else |_| {}
    }
    for (0..3) |i| {
        var payload = (try u.json.parse(f.c.a, bytes)).value;
        if (i == 0) try u.put(f.c.a, &payload, "unambiguous_functions", u.n(2)) else try u.put(f.c.a, &payload, "ambiguous_symbols_excluded", try u.strings(f.c.a, if (i == 1) &.{"unique"} else &.{ "duplicate", "duplicate" }));
        try std.testing.expectError(error.InvalidCandidateFactPopulation, facts.validate(&f.c, payload, "ReleaseFast", "test", original.descriptor_sha256));
    }
}
