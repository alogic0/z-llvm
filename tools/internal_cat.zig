//! Run the same upstream cat workload on any locally selected provider.
//! Keep the published G2 driver, application input and byte streams fixed.
const std = @import("std");
const u = @import("validation/common.zig");
const Runner = @import("validation/runner.zig").Runner;
const S = []const u8;

const driver_sha = "f8b24bfd4613325a9b25abd6d912c6174ae3d341a3d1722bdf835cd7f66f39f4";
const source_sha = "b7082f5387c65ba4df5638b4ed19ddec1228f76d1230260692e20d9df9f3be18";

pub fn run(c: *u.Context, runner: *Runner, scratch: S, compiler: S, env: *const std.process.Environ.Map) !void {
    const sdk = c.env.get("ZLLVM_G2_SDK") orelse return c.fail("g2_cat requires ZLLVM_G2_SDK pointing to an extracted G2 or G2.1 SDK", .{});
    const zig = try c.join(&.{ sdk, "bin/zig" });
    const source = try c.join(&.{ c.env.get("ZIG_SOURCE_DIR") orelse "../ziglang", "test/standalone/simple/cat/main.zig" });
    const provider = try c.join(&.{compiler});
    const provider_sha = try c.digest(provider);
    try checkInputs(c, zig, source, provider, provider_sha);
    const exe = try c.join(&.{ scratch, "cat" });
    // Use fresh caches for each generation, including compiler_rt.
    try runner.requireWithOptions(&.{
        zig,                                 "build-exe",                         source,        "--name",                           "cat",
        "-O",                                "ReleaseFast",                       "-target",     "x86_64-linux-gnu",                 "-mcpu=baseline",
        "-fllvm",                            "-fno-libllvm",                      "-fno-lld",    "--zllvm-object-provider",          provider,
        "--zig-lib-dir",                     try c.join(&.{ sdk, "lib/zig" }),    "--cache-dir", try c.join(&.{ scratch, "local" }), "--global-cache-dir",
        try c.join(&.{ scratch, "global" }), try c.fmt("-femit-bin={s}", .{exe}),
    }, try c.join(&.{ runner.output, "cat-build" }), env, .{ .timeout_ms = 1_800_000 });

    const data = try fixture(c.a);
    try c.write(try c.join(&.{ scratch, "a file" }), data.first);
    try c.write(try c.join(&.{ scratch, "empty" }), "");
    try c.write(try c.join(&.{ scratch, "z-file" }), data.last);
    for (data.cases) |case| {
        const stdin = try c.join(&.{ scratch, case.id });
        try c.write(stdin, case.stdin);
        const stem = try c.join(&.{ runner.output, case.id });
        const argv = try std.mem.concat(c.a, S, &.{ &.{exe}, case.args });
        const result = try runner.run(argv, stem, env, .{ .cwd = scratch, .stdin_file = stdin, .timeout_ms = 35_000 });
        const stdout = try c.read(try c.fmt("{s}.stdout", .{stem}));
        const stderr = try c.read(try c.fmt("{s}.stderr", .{stem}));
        if (!result.completed or result.code != 0 or stderr.len != 0 or !std.mem.eql(u8, stdout, case.expected))
            return c.fail("cat case {s} failed (exit {d}, stdout {d}/{d} bytes, stderr {d} bytes)", .{ case.id, result.code, stdout.len, case.expected.len, stderr.len });
        try c.print("cat-row case={s} bytes={d} stdout_sha256={s}\n", .{ case.id, stdout.len, try u.digestBytes(c.a, stdout) });
    }
    try checkInputs(c, zig, source, provider, provider_sha);
    try c.print("summary g2-cat mode=ReleaseFast executions={d} driver_sha256={s} provider_sha256={s} source_sha256={s} exe_sha256={s}\n", .{
        data.cases.len, driver_sha, provider_sha, source_sha, try c.digest(exe),
    });
}

fn checkInputs(c: *u.Context, zig: S, source: S, provider: S, provider_sha: S) !void {
    for ([_]S{ zig, source, provider }, [_]S{ driver_sha, source_sha, provider_sha }) |path, expected| {
        const actual = try c.digest(path);
        if (!std.mem.eql(u8, actual, expected)) return c.fail("unexpected SHA-256 for {s}, got {s}, expected {s}", .{ path, actual, expected });
    }
}

const Case = struct { id: S, args: []const S, stdin: S, expected: S };
const Fixture = struct { first: S, last: S, cases: [6]Case };

fn patterned(a: std.mem.Allocator, len: usize, seed: u8) !S {
    const bytes = try a.alloc(u8, len);
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i * 73 + seed);
    return bytes;
}

// Preserve the original G1/G2 I/O cases. Cross buffer boundaries and include
// embedded zeroes and invalid UTF-8. A second "-" reads the same stream at EOF.
fn fixture(a: std.mem.Allocator) !Fixture {
    const first = try std.mem.concat(a, u8, &.{ "first\x00\xff\n", try patterned(a, 4097, 17) });
    const last = try std.mem.concat(a, u8, &.{ try patterned(a, 8193, 93), "last\x00" });
    const stream = try std.mem.concat(a, u8, &.{ "\x00\n\xff\r", try patterned(a, 65539, 37) });
    return .{ .first = first, .last = last, .cases = .{
        .{ .id = "empty-stdin", .args = &.{}, .stdin = "", .expected = "" },
        .{ .id = "binary-stdin", .args = &.{}, .stdin = stream, .expected = stream },
        .{ .id = "one-dash", .args = &.{"-"}, .stdin = "a\x00b\n", .expected = "a\x00b\n" },
        .{ .id = "files-only", .args = &.{ "a file", "empty", "z-file" }, .stdin = "ignored", .expected = try std.mem.concat(a, u8, &.{ first, last }) },
        .{ .id = "files-and-stdin", .args = &.{ "a file", "-", "z-file" }, .stdin = stream, .expected = try std.mem.concat(a, u8, &.{ first, stream, last }) },
        .{ .id = "repeat-stdin-at-eof", .args = &.{ "-", "z-file", "-", "a file" }, .stdin = stream, .expected = try std.mem.concat(a, u8, &.{ stream, last, first }) },
    } };
}

test "upstream cat workload preserves the six published generation outputs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try fixture(a);
    const expected = [_]S{
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "3018fcef6ddc3ef4ef30caa76460738b10cada6cf3a55ffde7e8182b7cc9cede",
        "3a100994c4e38751871e6e8eef9adad2b20177fdeaf650daacdcd74f4c9421e3",
        "4db9fdef07b90ee84b2c23d61b6870fc5811d02ec98de291e8733434957ddac9",
        "3bd86b790e34d8d33d01dd508cded66137148a7c5f4aace28821ca3220e0ad66",
        "78a1bdb1a2d3164c577133e0dd22afa4518e46757d72eb8ddfdd38d0124beb2c",
    };
    for (data.cases, expected) |case, digest| try std.testing.expectEqualStrings(digest, try u.digestBytes(a, case.expected));
}
