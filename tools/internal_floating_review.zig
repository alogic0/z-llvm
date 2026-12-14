//! Standalone Linux qualification: zig test tools/internal_floating_review.zig -lc
//! Resolve libm explicitly so Zig cannot substitute its compiler_rt FMA.
const std = @import("std");
const Binary = @import("internal_floating/rounding.zig").Binary;
const vectors = @import("internal_floating/vectors.zig");

fn Fma(comptime F: type) type {
    return *const fn (F, F, F) callconv(.c) F;
}

fn resolve(lib: *std.DynLib, comptime F: type) !Fma(F) {
    if (!@import("builtin").link_libc) @compileError("link with -lc for dlopen");
    return lib.lookup(Fma(F), if (F == f64) "fma" else "fmaf") orelse error.MissingSystemFma;
}

// Compare the exact bit pattern, including the sign of zero. A quiet NaN
// row makes no promise about the payload or sign.
fn expectResult(comptime F: type, expected: u64, actual: F) !void {
    const U = @Int(.unsigned, @bitSizeOf(F));
    const bits: U = @bitCast(actual);
    const quiet: U = @bitCast(std.math.nan(F));
    if (expected == quiet) return std.testing.expectEqual(quiet, bits & quiet);
    try std.testing.expectEqual(expected, @as(u64, bits));
}

// Vector rows supply a fused result and sometimes a separately rounded
// result. Generated edges exercise the arithmetic directly with no goldens.
fn checkTriple(comptime F: type, fma: Fma(F), args: [3]u64, expected: []const u64) !void {
    @setFloatMode(.strict);
    const U = @Int(.unsigned, @bitSizeOf(F));
    const x: U = @intCast(args[0]);
    const y: U = @intCast(args[1]);
    const z: U = @intCast(args[2]);
    errdefer std.debug.print("{s} x={x} y={x} z={x}\n", .{ @typeName(F), x, y, z });
    const a: F = @bitCast(x);
    const b: F = @bitCast(y);
    const c: F = @bitCast(z);
    const fused = fma(a, b, c);
    const product = a * b;
    const separate = product + c;
    if (expected.len != 0) try expectResult(F, expected[0], fused);
    if (expected.len == 2) try expectResult(F, expected[1], separate);
    if (std.math.isFinite(a) and std.math.isFinite(b) and std.math.isFinite(c)) {
        try std.testing.expectEqual(@as(U, @bitCast(fused)), Binary(U).fused(x, y, z));
        try std.testing.expectEqual(@as(U, @bitCast(separate)), Binary(U).separate(x, y, z));
    }
}

test "system FMA agrees with the historical triples, guard boundaries and intrinsic vectors" {
    var lib = try std.DynLib.open("libm.so.6");
    defer lib.close();
    const fma = try resolve(&lib, f64);
    const fmaf = try resolve(&lib, f32);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]vectors.Vectors{ try vectors.frozen(a), try vectors.guardEdges(a) }, [_]usize{ 8193, 39 }) |v, n| {
        try std.testing.expectEqual(n, v.expected.items.len);
        try std.testing.expectEqual(n * 3, v.arguments.items.len);
        for (0..n) |i| {
            errdefer std.debug.print("frozen/guard row={d}\n", .{i});
            try checkTriple(f64, fma, v.arguments.items[i * 3 ..][0..3].*, v.expected.items[i..][0..1]);
        }
    }
    const v = try vectors.fma(a);
    try std.testing.expectEqual(8196 * 4, v.expected.items.len);
    try std.testing.expectEqual(8196 * 6, v.arguments.items.len);
    for (0..8196) |i| {
        errdefer std.debug.print("intrinsic row={d}\n", .{i});
        const args = v.arguments.items[i * 6 ..][0..6];
        const want = v.expected.items[i * 4 ..][0..4];
        try checkTriple(f64, fma, args[0..3].*, want[0..2]);
        try checkTriple(f32, fmaf, args[3..6].*, want[2..4]);
    }
}

test "signed edge products and sums agree with system FMA and strict two-step arithmetic" {
    var lib = try std.DynLib.open("libm.so.6");
    defer lib.close();
    inline for (.{ f32, f64 }) |F| {
        const fma = try resolve(&lib, F);
        const U = @Int(.unsigned, @bitSizeOf(F));
        const normal: U = @bitCast(std.math.floatMin(F));
        const one: U = @bitCast(@as(F, 1));
        const max: U = @bitCast(std.math.floatMax(F));
        // Cross both signs of zero, subnormals, the normal boundary,
        // factors of halfway products, and values near overflow.
        const magnitudes = [_]U{
            0,                     1,       2,   normal - 1, normal,                normal + 1,
            @bitCast(@as(F, 0.5)), one - 1, one, one + 1,    @bitCast(@as(F, 1.5)), @bitCast(@as(F, 2)),
            max - 1,               max,
        };
        var edges: [2 * magnitudes.len]U = undefined;
        for (magnitudes, 0..) |bits, i| {
            edges[i * 2] = bits;
            edges[i * 2 + 1] = bits | (@as(U, 1) << (@bitSizeOf(U) - 1));
        }
        for (edges) |x| for (edges) |y| for (edges) |z| {
            try checkTriple(F, fma, .{ x, y, z }, &.{});
        };
    }
}
