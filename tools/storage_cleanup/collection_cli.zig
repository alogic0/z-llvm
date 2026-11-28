//! CLI acceptance through pending, locked, released, cached and trace-retirement states.
const std = @import("std");
const s = @import("cli_fixture.zig");
const F = s.Fixture;
const S = s.S;
const cwd = std.Io.Dir.cwd();
const common = "local-state/validations/cli/";
const source = common ++ "source/main.zig";
const build = common ++ "build";
const rel = common ++ "batch/released";
const trace = common ++ "batch/trace";
const trace_compiler = common ++ "batch/trace-compiler";
const policy = [_]S{ "--policy", "policy.json" };
const apply_args = [_]S{ "--minimal", "--apply", "--policy", "policy.json" };
const Binding = struct { path: S, sha256: S };
fn binding(f: *F, path: S) !Binding {
    return .{ .path = path, .sha256 = try f.digest(path) };
}
fn clean(f: *F, args: []const S, log: S) !void {
    _ = try f.clean(try std.mem.concat(f.c.a, S, &.{ args, &policy }), log, 0);
}
fn removed(f: *F, log: S, n: S) !void {
    try f.query((try f.receipt(log)) orelse return error.MissingReport, &.{ "--argjson", "n", n }, ".removed==$n");
}
fn last(bytes: S) S {
    const text = s.u.trim(bytes);
    return if (std.mem.lastIndexOfScalar(u8, text, '\n')) |pos| text[pos + 1 ..] else text;
}
fn buildReport(f: *F, dir: S, with_cache: bool) !void {
    const compiler = try f.fmt("{s}/z_llvm", .{dir});
    const out = try f.fmt("{s}/build.stdout", .{dir});
    const err = try f.fmt("{s}/build.stderr", .{dir});
    try f.write(out, "successful build log\n");
    try f.write(err, "");
    const cache: []const S = if (with_cache) &.{ "--cache-dir", try f.path(build ++ "/zig-local-cache") } else &.{};
    const argv = try std.mem.concat(f.c.a, S, &.{ &.{ "zig", "build-exe" }, cache, &.{ try f.fmt("-Mroot={s}", .{try f.path(source)}), try f.fmt("-femit-bin={s}", .{try f.path(compiler)}) } });
    try f.json(try f.fmt("{s}/report.json", .{dir}), .{ .status = "passed", .source_root = try f.path(common ++ "source"), .source_sha256 = .{ .@"main.zig" = try f.digest(source) }, .compiler = try f.path(compiler), .compiler_sha256 = try f.digest(compiler), .zig = try f.path("toolchain/zig"), .zig_sha256 = try f.digest("toolchain/zig"), .commands = .{.{ .outcome = "completed", .actual_returncode = 0, .argv = argv, .stdout = try f.path(out), .stderr = try f.path(err) }} });
}
fn initial(f: *F) !void {
    const pending = "local-state/storage-cleanup/pending.json";
    try f.write(pending, "{\"deliberately_interrupted\":true}\n");
    _ = try f.clean(&.{ "--apply", "--policy", "policy.json" }, "pending.log", null);
    try f.logContains("pending.log", "An interrupted cleanup needs review");
    try f.expectPath(pending, .file);
    try cwd.deleteFile(f.c.io, try f.path(pending));
    {
        const lock = try cwd.createFile(f.c.io, try f.path("local-state/storage-cleanup/cleanup.lock"), .{ .lock = .shared });
        defer lock.close(f.c.io);
        _ = try f.clean(&.{ "--apply", "--policy", "policy.json" }, "locked.log", null);
        try f.logContains("locked.log", "another collector or a reader/build holds");
    }
    try clean(f, &.{"--apply"}, "empty.log");
    try f.logContains("empty.log", "Cleanup complete:");
    const product = build ++ "/zig-local-cache/o/test.o";
    try f.write(product, "private generated object\n");
    try f.write(build ++ "/z_llvm", "retained compiler\n");
    try f.write(source, "pub fn main() void {}\n");
    try f.write("toolchain/zig", "toolchain\n");
    try buildReport(f, build, true);
    try clean(f, &.{"--apply"}, "recent.log");
    try f.expectPath(product, .file);
    _ = try f.expect(&.{ "zigrep", "--no-config", "-F", "TooRecent", "local-state/retirements" }, "recent-reason.log", 0);
    try f.write("current.sha256", try f.fmt("{s}  {s}\n", .{ "0000000000000000000000000000000000000000000000000000000000000000", try f.path(source) }));
    try f.json("bad-current-policy.json", .{ .schema = 1, .current_manifests = .{"current.sha256"} });
    _ = try f.clean(&.{ "--minimal", "--apply", "--policy", "bad-current-policy.json" }, "bad-current.log", null);
    try f.expectPath(product, .file);
    _ = try f.clean(&apply_args, "minimal.log", 0);
    try f.expectPath(build ++ "/zig-local-cache", .absent);
    try f.expectPath(build ++ "/z_llvm", .file);
    try f.expectPath(source, .file);
    try removed(f, "minimal.log", "1");
    _ = try f.clean(&apply_args, "repeat.log", 0);
    try removed(f, "repeat.log", "0");
}

fn maintenance(f: *F, launcher: S) !void {
    const c = f.c;
    try f.write("docs/storage_cleanup_policy.json", try f.read("policy.json"));
    const self = try cwd.realPathFileAlloc(c.io, "/proc/self/exe", c.a);
    _ = try f.expect(&.{ launcher, "maintain", "--", self, "--test-maintenance-lock", try f.path("local-state/storage-cleanup/cleanup.lock") }, "maintain-failure.log", 7);
    try f.logContains("maintain-failure.log", "Cleanup complete:");
    _ = try f.expect(&.{ launcher, "maintain", "--", "true" }, "maintain-success.log", 0);
    try f.logContains("maintain-success.log", "Cleanup complete:");
    for ([_]S{ "local-cache", "global-cache" }) |cache| try f.expectPath(try f.fmt("local-state/tmp/storage-cleanup-build/{s}", .{cache}), .directory);
    for ([_]S{ "tool-cache", "tool-global-cache" }) |cache| try f.expectPath(try f.fmt("local-state/storage-cleanup/{s}", .{cache}), .absent);
    _ = try f.expect(&.{ "test", "-x", "local-state/storage-cleanup/clean-storage" }, "executable.log", 0);
    const detail = rel ++ "/old.log";
    try f.write(detail, "obsolete diagnostic detail from a passed experiment\n");
    try f.json(rel ++ "/successor.json", .{ .status = "passed" });
    const old = try binding(f, detail);
    const src = try binding(f, source);
    const prod = try binding(f, build ++ "/report.json");
    try f.write("docs/historical.sha256", try f.fmt("{s}  {s}\n{s}  {s}\n", .{ old.sha256, detail, src.sha256, source }));
    const Kept = struct { path: S, sha256: S, role: S };
    var retained: [4]Kept = undefined;
    for ([_]Binding{ prod, prod, src, src }, [_]S{ "build", "result", "source", "input" }, &retained) |b, role, *item| item.* = .{ .path = b.path, .sha256 = b.sha256, .role = role };
    const request = "release request ; $.json";
    try f.json(request, .{ .schema = "zllvm-storage-release-v1", .state = "superseded", .run_root = rel, .reason = "Accepted successor; preserve inputs and results", .producer = prod, .successor = try binding(f, rel ++ "/successor.json"), .retained = retained, .artifacts = .{.{ .path = detail, .sha256 = old.sha256, .kind = "log" }}, .retired_pins = .{.{ .manifest = try binding(f, "docs/historical.sha256"), .reference = detail, .target = old, .reason = "Verified passed successor replaces this log only" }} });
    const maintain = [_]S{ launcher, "maintain", "--release-request", request, "--" };
    _ = try f.expect(try std.mem.concat(c.a, S, &.{ &maintain, &.{ self, "--exit-seven" } }), "failed-release.log", 7);
    try f.expectPath(rel ++ "/storage-release.json", .absent);
    try f.expectPath(detail, .file);
    _ = try f.expect(try std.mem.concat(c.a, S, &.{ &maintain, &.{ "test", "-d", try f.path(rel) } }), "completed-release.log", 0);
    try f.expectPath(rel ++ "/storage-release.json", .file);
    try f.expectPath(detail, .absent);
    try f.expectPath(source, .file);
    try f.expectPath("docs/historical.sha256", .file);
    try clean(f, &.{"inventory"}, "inventory.log");
    try f.logContains("inventory.log", "Inventory:");
    _ = try f.expect(&.{ "zigrep", "--no-config", "-F", "\"unresolved_bytes\"", "local-state/retirements" }, "inventory-field.log", 0);
    const rejected = try f.expect(&.{ launcher, "maintain", "--release-request", "nonexistent.json", "--", "true" }, "rejected-release.log", 1);
    if (std.mem.indexOf(u8, rejected.stdout, "Cleanup complete:") != null) return error.CollectedAfterFailedRelease;
    {
        const lock = try cwd.openFile(c.io, try f.path("local-state/storage-cleanup/cleanup.lock"), .{});
        defer lock.close(c.io);
        try lock.lock(c.io, .shared);
        _ = try f.expect(&.{ launcher, "__finish-job", "0" }, "busy-job.log", 0);
        try f.logContains("busy-job.log", "Storage cleanup deferred; completed job status is unchanged.");
        _ = try f.expect(&.{ launcher, "__finish", "7" }, "busy-command.log", 7);
        _ = try f.expect(&.{ launcher, "__finish", "0" }, "busy-cleanup-status.log", 1);
    }
    // Reader commands and completed job status survive an unavailable compiler.
    var no_compiler = f.*;
    no_compiler.env = try f.env.clone(c.a);
    try no_compiler.env.put("ZIG", try f.path("unavailable-zig"));
    _ = try no_compiler.expect(&.{ launcher, "exec", "--", self, "--exit-seven" }, "exec-no-compiler.log", 7);
    _ = try no_compiler.expect(&.{ launcher, "maintain", "--", self, "--exit-seven" }, "maintain-no-compiler.log", 7);
    _ = try no_compiler.expect(&.{ launcher, "__finish-job", "0" }, "job-no-compiler.log", 0);
    try f.logContains("job-no-compiler.log", "Storage cleanup deferred; completed job status is unchanged.");
    try no_compiler.env.put("PATH", try f.fmt("{s}:{s}", .{ f.root, f.env.get("PATH").? }));
    for ([_]S{ "-c", "--command" }) |name| {
        try cwd.symLink(c.io, "/usr/bin/printf", try f.path(name), .{});
        const literal = "exit 13; echo *";
        const printed = try no_compiler.expect(&.{ launcher, "exec", "--", name, literal }, "literal-exec.log", 0);
        if (!std.mem.eql(u8, printed.stdout, literal)) return error.CommandWasReparsed;
    }
}
fn products(f: *F) !void {
    const disposable = common ++ "batch/disposable";
    try f.write(disposable ++ "/z_llvm", "\x7fELFtemporary compiler fixture\n");
    try f.json(disposable ++ "/report.json", .{ .status = "passed", .compiler = try f.path(disposable ++ "/z_llvm"), .compiler_sha256 = try f.digest(disposable ++ "/z_llvm"), .source_root = "missing-old-sources" });
    try clean(f, &.{ "release-build", "--build", disposable ++ "/report.json", "--reason", "Temporary compiler requires no source reconstruction" }, "disposable-release.log");
    _ = try f.clean(&apply_args, "disposable-apply.log", 0);
    try f.expectPath(disposable ++ "/z_llvm", .absent);
    try f.expectPath(disposable ++ "/report.json", .file);
    const private = common ++ "batch/private-units";
    try f.write(private ++ "/.zigversion", "copied project marker\n");
    try f.write(private ++ "/src/main.zig", "retained test source\n");
    try f.write(private ++ "/evidence/zig-local-Debug-v1/o/test", "temporary test executable\n");
    try f.write(private ++ "/evidence/unit.log", "one failed test; retain this diagnostic\n");
    try f.json(private ++ "/evidence/unit.json", .{ .status = "finished", .outcome = "completed", .actual_returncode = 1, .started_ns = 1, .finished_ns = 2, .cwd = try f.path(private), .log = try f.path(private ++ "/evidence/unit.log"), .argv = .{ "zig", "test", "--cache-dir", "evidence/zig-local-Debug-v1", "-Mroot=src/tests.zig" } });
    try f.json("caches.json", .{ .schema = "zllvm-private-cache-plan-v1", .runs = .{.{ .producer = private ++ "/evidence/unit.json", .run_root = private, .working_directory = private }} });
    const plan = try f.clean(&.{ "prepare-caches", "--caches", "caches.json", "--reason", "Closed private test cache; diagnostics remain", "--policy", "policy.json" }, "cache-plan.log", 0);
    const req = try f.fmt("{s}/requests.json", .{std.fs.path.dirname(last(plan.stdout)).?});
    try f.expectPath(private ++ "/evidence/zig-local-Debug-v1/o/test", .file);
    const args = [_]S{ "--minimal", "--apply", "--requests", req, "--policy", "policy.json" };
    _ = try f.clean(&args, "cache-apply.log", 0);
    try f.expectPath(private ++ "/evidence/zig-local-Debug-v1", .absent);
    for ([_]S{ private ++ "/src/main.zig", private ++ "/evidence/unit.json", private ++ "/evidence/unit.log" }) |path| try f.expectPath(path, .file);
    try removed(f, "cache-apply.log", "1");
    _ = try f.clean(&args, "cache-repeat.log", 0);
    try removed(f, "cache-repeat.log", "0");
}
fn traces(f: *F) !void {
    const c = f.c;
    try f.write(trace_compiler ++ "/z_llvm", "\x7fELFretired compiler fixture\n");
    const sha = try f.digest(trace_compiler ++ "/z_llvm");
    try buildReport(f, trace_compiler, false);
    try clean(f, &.{ "release-build", "--build", trace_compiler ++ "/report.json", "--reason", "Closed compiler before trace compaction" }, "trace-build-release.log");
    _ = try f.clean(&apply_args, "trace-build-apply.log", 0);
    try f.expectPath(trace_compiler ++ "/z_llvm", .absent);
    const dir = std.fs.path.dirname((try f.receipt("trace-build-apply.log")).?).?;
    const listings = try f.expect(&.{ "zigrep", "--no-config", "--files", "--hidden", "--no-ignore", "-g", "record-*.json", dir }, "retirements.log", 0);
    var args: std.ArrayList(S) = .empty;
    try args.appendSlice(c.a, &.{ "jqz", "-er", "where(.status==\"complete\" and .action.kind==\"build_output\" and .action.status==\"removed\" and .action.path==\"local-state/validations/cli/batch/trace-compiler/z_llvm\") | input_filename()" });
    var ls = std.mem.tokenizeScalar(u8, listings.stdout, '\n');
    while (ls.next()) |path| try args.append(c.a, path);
    const retirement = s.u.trim((try f.expect(args.items, "retired-identity.log", 0)).stdout);
    try f.expectPath(retirement, .file);
    try f.write(trace ++ "/profile.events.jsonl", "audited raw fixture\n");
    try f.write(trace ++ "/input.ll", "original input\n");
    try f.write(trace ++ "/producer.log", "original failed compilation diagnostic\n");
    try f.json(trace ++ "/producer.json", .{ .status = "finished", .actual_returncode = 1, .log = try f.path(trace ++ "/producer.log") });
    try f.json(trace ++ "/report.json", .{ .backend = .{ .path = try f.path(trace_compiler ++ "/z_llvm"), .sha256 = sha } });
    try f.json(trace ++ "/backend.json", .{ .status = "failed", .diagnostic = "retained original failure" });
    const src_sha = try f.digest(source);
    try f.json(trace ++ "/audit.json", .{ .schema = "zllvm-native-event-audit-v1", .status = "verified", .path = trace ++ "/profile.events.jsonl", .sha256 = try f.digest(trace ++ "/profile.events.jsonl"), .whole_stream_read = true, .whole_stream_semantically_valid = true, .report_binding_verified = true, .complete = true, .stream_metadata_unchanged = true, .recorded_hash_matches = true, .producer = try binding(f, trace ++ "/producer.json"), .top_report = try binding(f, trace ++ "/report.json"), .backend_report = try binding(f, trace ++ "/backend.json"), .input = try binding(f, trace ++ "/input.ll"), .core_source = source, .core_sha256 = src_sha, .driver_source = source, .driver_sha256 = src_sha });
    try f.json("traces.json", .{ .schema = "zllvm-trace-retirement-plan-v1", .traces = .{.{ .audit = trace ++ "/audit.json", .build = trace_compiler ++ "/report.json", .compiler_retirement = retirement }} });
    const plan = try f.clean(&.{ "prepare-traces", "--traces", "traces.json", "--reason", "Complete audit retains retired compiler identity", "--policy", "policy.json" }, "trace-plan.log", 0);
    const prefix = "tools/clean-storage --requests ";
    const line = last(plan.stdout);
    if (!std.mem.startsWith(u8, line, prefix)) return error.MissingTracePlan;
    const apply = [_]S{ "--minimal", "--apply", "--requests", line[prefix.len..], "--policy", "policy.json" };
    try f.expectPath(trace ++ "/profile.events.jsonl", .file);
    _ = try f.clean(&apply, "trace-apply.log", 0);
    try f.expectPath(trace ++ "/profile.events.jsonl", .absent);
    for ([_]S{ trace ++ "/input.ll", trace ++ "/producer.log", trace ++ "/audit.json", source, retirement }) |path| try f.expectPath(path, .file);
    try removed(f, "trace-apply.log", "1");
    _ = try f.clean(&apply, "trace-repeat.log", 0);
    try removed(f, "trace-repeat.log", "0");
}
pub fn run(f: *F, launcher: S) !void {
    try initial(f);
    try maintenance(f, launcher);
    try products(f);
    try traces(f);
}
