//! Build argument streams and expected results independently of the native
//! driver. Each word carries one bit pattern, zero extended to 64 bits.
const std = @import("std");
const Binary = @import("rounding.zig").Binary;
const D = Binary(u64);
const F = Binary(u32);
const S = []const u8;

pub const Vectors = struct {
    labels: []const S,
    nan_row: ?usize = null,
    arguments: std.ArrayList(u64) = .empty,
    expected: std.ArrayList(u64) = .empty,

    fn row(self: *Vectors, a: std.mem.Allocator, args: []const u64, answers: []const u64) !void {
        std.debug.assert(answers.len == self.labels.len);
        try self.arguments.appendSlice(a, args);
        try self.expected.appendSlice(a, answers);
    }

    pub fn inputs(self: Vectors) S {
        return std.mem.sliceAsBytes(self.arguments.items);
    }

    pub fn check(self: Vectors, case: S, pipeline: S, bytes: S) !void {
        if (bytes.len != self.expected.items.len * 8) return error.IncompleteFloatingResults;
        var mismatches: usize = 0;
        for (self.expected.items, 0..) |want, i| {
            const got = std.mem.readInt(u64, bytes[i * 8 ..][0..8], .little);
            const index = i / self.labels.len;
            if (got == want or (self.nan_row == index and matches(want, got))) continue;
            mismatches += 1;
            if (mismatches > 1) continue;
            const label = self.labels[i % self.labels.len];
            const width = self.arguments.items.len / (self.expected.items.len / self.labels.len);
            std.debug.print("floating-mismatch case={s} pipeline={s} function={s} input={d} expected={x:0>16} actual={x:0>16}", .{
                case, pipeline, label, index, want, got,
            });
            for (self.arguments.items[index * width ..][0..width], 0..) |arg, j| std.debug.print(" arg{d}={x:0>16}", .{ j, arg });
            std.debug.print("\n", .{});
        }
        if (mismatches != 0) {
            std.debug.print("floating-failures case={s} mismatches={d} observations={d}\n", .{ case, mismatches, self.expected.items.len });
            return error.FloatingMismatch;
        }
    }
};

// These two expected patterns denote the quiet NaN class. No payload or
// sign is promised by conversion or arithmetic. Negation uses its own exact
// byte checks, including the NaN payload.
const nan64 = 0x7ff8000000000000;
const nan32 = 0x7fc00000;
fn matches(want: u64, got: u64) bool {
    return switch (want) {
        nan64 => got & nan64 == nan64,
        nan32 => got <= std.math.maxInt(u32) and got & nan32 == nan32,
        else => want == got,
    };
}

pub fn cancellation(a: std.mem.Allocator) !Vectors {
    var v = Vectors{ .labels = &.{
        "fast_cancel64",   "fast_commute64", "fast_sub_add64",  "fast_shared64", "fast_shared64.snapshot",
        "strict_cancel64", "strict_inner64", "partial_outer64", "fast_cancel32", "strict_cancel32",
    } };
    // Keep the first 512 inputs in fast_math_cancellation_harness.c order.
    const edges64 = [_]u64{
        0,                  1,                  0x8000000000000000, 0x8000000000000001, 0x0010000000000000, 0x8010000000000000,
        0x3f50000000000000, 0x3f50624dd2f1a9fc, 0xbf50624dd2f1a9fc, 0x4270000000000000, 0xc270000000000000, 0x3ff0000000000000,
        0xbff0000000000000, 0x7fefffffffffffff, 0xffefffffffffffff, 0x001fffffffffffff,
    };
    const edges32 = [_]u32{
        0,          1,          0x80000000, 0x80000001, 0x00800000, 0x80800000, 0x3a800000, 0x3a83126f,
        0xba83126f, 0x4b800000, 0xcb800000, 0x3f800000, 0xbf800000, 0x7f7fffff, 0xff7fffff, 0x00ffffff,
    };
    var state: u64 = 0x5eed12349e3779b9;
    for (0..512) |i| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        var x = if (i < edges64.len) edges64[i] else state;
        var y: u32 = if (i < edges32.len) edges32[i] else @truncate(state ^ (state >> 32));
        if (x & D.infinity == D.infinity) x ^= 1 << 52;
        if (y & F.infinity == F.infinity) y ^= 1 << 23;
        try cancellationRow(&v, a, x, y);
    }
    // Halfway above an even and an odd significand, respectively.
    try cancellationRow(&v, a, 0x3f20000000000000, 0x3f800000);
    try cancellationRow(&v, a, 0x3f38000000000000, 0x40400000);
    return v;
}

fn cancellationRow(v: *Vectors, a: std.mem.Allocator, x: u64, y: u32) !void {
    const d = D.cancel(x);
    const f = F.cancel(y);
    // Only paired fast operations have the project's identity rewrite.
    // The store sees the rounded sum. Strict and partial flags round twice.
    try v.row(a, &.{ x, y }, &.{ x, x, x, x, d.stored, d.result, d.result, d.result, y, f.result });
}

pub fn conversions(a: std.mem.Allocator) !Vectors {
    var v = Vectors{ .labels = &.{ "narrow64", "widen32", "signed_to_float", "float_to_signed" } };
    const narrow = [_]u64{
        0,                  0x8000000000000000, 0x3690000000000000, 0x3690000000000001, 0x36a0000000000000,
        0x3ff0000010000000, 0x3ff0000030000000, 0x47effffff0000000, D.infinity,         0xfff0000000000000,
        nan64,
    };
    const widen = [_]u32{
        0, 0x80000000, 1, 0x80000001, 0x007fffff, 0x00800000, 0x3f800001, 0x7f7fffff, F.infinity, 0xff800000, nan32,
    };
    const integers = [_]i32{ 0, 1, -1, 16777215, 16777216, 16777217, 16777219, -16777217, -16777219, std.math.minInt(i32), std.math.maxInt(i32) };
    // Only finite in-range truncations have defined fptosi results.
    const truncate = [_]struct { u32, i32 }{
        .{ 0, 0 },          .{ 0x80000000, 0 },  .{ 1, 0 },                             .{ 0x80000001, 0 },          .{ 0x3f000000, 0 },  .{ 0xbf000000, 0 },
        .{ 0x3fc00000, 1 }, .{ 0xbfc00000, -1 }, .{ 0xcf000000, std.math.minInt(i32) }, .{ 0x4effffff, 2147483520 }, .{ 0xc0200000, -2 },
    };
    for (narrow, widen, integers, truncate) |x, y, i, t| {
        if (x == nan64) v.nan_row = v.expected.items.len / v.labels.len;
        try v.row(a, &.{ x, y, @as(u32, @bitCast(i)), t[0] }, &.{
            if (x == nan64) nan32 else D.convert(x, u32),
            if (y == nan32) nan64 else F.convert(y, u64),
            F.fromSigned(i),
            @as(u32, @bitCast(t[1])),
        });
    }
    return v;
}

const witness64 = [_]u64{ 0x3ff0000002000000, 0x3feffffffc000000, 0xbff0000000000000 };
const witness32 = [_]u64{ 0x3f800400, 0x3f7ff800, 0xbf800000 };
// 2^-600 * 2^-600 + 1 rounds to 1. Scaling the addend to the product's
// exponent, as in the historical frozen IR, can overflow before addition.
const tiny = [_]u64{ 0x1a70000000000000, 0x1a70000000000000, 0x3ff0000000000000 };

pub fn fma(a: std.mem.Allocator) !Vectors {
    var v = Vectors{ .labels = &.{ "fused64", "separate64", "fused32", "separate32" } };
    // (1 + e) * (1 - e) - 1 = -e² for e = 2^-27 and 2^-13.
    // The separately rounded products are both 1.
    try v.row(a, &(witness64 ++ witness32), &.{ 0xbc90000000000000, 0, 0xb2800000, 0 });
    try v.row(a, &(tiny ++ [_]u64{ 0x17800000, 0x17800000, 0x3f800000 }), &.{ tiny[2], tiny[2], 0x3f800000, 0x3f800000 });
    try v.row(a, &.{ D.infinity, 0x4000000000000000, 0, F.infinity, 0x40000000, 0 }, &.{ D.infinity, D.infinity, F.infinity, F.infinity });
    v.nan_row = v.expected.items.len / v.labels.len;
    try v.row(a, &.{ nan64, 0x4000000000000000, 0, nan32, 0x40000000, 0 }, &.{ nan64, nan64, nan32, nan32 });
    try seeded(a, &v, false);
    return v;
}

pub fn frozen(a: std.mem.Allocator) !Vectors {
    var v = Vectors{ .labels = &.{"compiler_rt.fma.fma"} };
    try v.row(a, &tiny, &.{tiny[2]});
    try seeded(a, &v, true);
    return v;
}

// These rows run separately so the historical and corrected cases consume
// identical 8,193-row inputs and use identical comparisons.
pub fn guardEdges(a: std.mem.Allocator) !Vectors {
    var v = Vectors{ .labels = &.{"compiler_rt.fma.fma"} };
    const sign: u64 = 1 << 63;
    const signs = [_]u64{ 0, sign };
    const one = tiny[2];
    const factor: u64 = 0x1fe0000000000000; // 2^-513
    // Spread -1025 overflows the original scale. At -1024 and -1023
    // the original path must still work. Cross all eight sign choices.
    for ([_]u64{ factor, factor + (1 << 52), factor + (2 << 52) }) |x| {
        for (signs) |sz| for (signs) |sy| for (signs) |sx| {
            try v.row(a, &.{ x | sx, factor | sy, one | sz }, &.{one | sz});
        };
    }
    const half: u64 = 0x3fe0000000000000;
    const max = D.infinity - 1;
    try v.row(a, &.{ half, half, max }, &.{max}); // scaled z exactly max
    try v.row(a, &.{ 0x3fd0000000000000, half, max }, &.{max});
    try v.row(a, &.{ 1, 1, sign | 1 }, &.{sign | 1}); // subnormal z
    // At spread -54 a negative product may still change the answer by one step.
    try v.row(a, &.{ 0xbc98000000000000, 0x3fe8000000000000, one }, &.{one - 1});
    try v.row(a, &witness64, &.{0xbc90000000000000});
    for (signs) |zero| {
        try v.row(a, &.{ zero, one, zero }, &.{zero});
        try v.row(a, &.{ one, zero, sign | one }, &.{sign | one});
        try v.row(a, &.{ sign | one, one, zero }, &.{sign | one});
    }
    try v.row(a, &.{ D.infinity, one, one }, &.{D.infinity});
    try v.row(a, &.{ one, sign | D.infinity, one }, &.{sign | D.infinity});
    try v.row(a, &.{ factor, factor, sign | D.infinity }, &.{sign | D.infinity});
    v.nan_row = v.expected.items.len;
    try v.row(a, &.{ factor, factor, nan64 }, &.{nan64});
    return v;
}

test "FMA guard finite edge goldens agree with exact rounding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const edges = try guardEdges(arena.allocator());
    try std.testing.expectEqual(39, edges.expected.items.len);
    for (edges.expected.items[0..35], 0..) |expected, i| {
        const x, const y, const z = edges.arguments.items[i * 3 ..][0..3].*;
        try std.testing.expectEqual(expected, D.fused(x, y, z));
    }
}

// Match the binary64 finite triples from compiler_rt_fma_diff.c. Derive
// another binary32 stream from the same generator's low words.
fn seeded(a: std.mem.Allocator, v: *Vectors, frozen_only: bool) !void {
    var state: u64 = 0x5eed1234f00dcafe;
    for (0..8192) |i| {
        var triple: [3]u64 = undefined;
        for (&triple) |*operand| {
            state = state *% 6364136223846793005 +% 1442695040888963407;
            operand.* = if (state & D.infinity == D.infinity) state ^ (1 << 52) else state;
        }
        if (i % 8 < 2) triple[i % 8] &= 0x800fffffffffffff;
        const x, const y, const z = triple;
        const fused = D.fused(x, y, z);
        if (frozen_only) {
            try v.row(a, &triple, &.{fused});
            continue;
        }
        var narrow: [3]u32 = undefined;
        for (triple, &narrow) |wide, *small| {
            small.* = @truncate(wide);
            if (small.* & F.infinity == F.infinity) small.* ^= 1 << 23;
        }
        const p, const q, const r = narrow;
        try v.row(a, &.{ x, y, z, p, q, r }, &.{ fused, D.separate(x, y, z), F.fused(p, q, r), F.separate(p, q, r) });
    }
}

test "NaN classification accepts payload variations but rejects infinities and wrong widths" {
    try std.testing.expect(matches(nan64, 0xfff8000000000123));
    try std.testing.expect(matches(nan32, 0xffc00123));
    try std.testing.expect(!matches(nan32, 0x7f800000));
    try std.testing.expect(!matches(nan64, 0x7ff0000000000000));
    try std.testing.expect(!matches(nan32, 0x1007fc00000));
}

test "fixed rows, finite streams and exact transcript boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cancel = try cancellation(a);
    try std.testing.expectEqual(514 * 2, cancel.arguments.items.len);
    try std.testing.expectEqual(514 * 10, cancel.expected.items.len);
    // Negative zero survives the project's fast identity. Strict subtraction
    // and the partial flags yield positive zero on this same input.
    try std.testing.expectEqualSlices(u64, &.{
        0x8000000000000000, 0x8000000000000000, 0x8000000000000000, 0x8000000000000000,
        0x4270000000000000, 0,                  0,                  0,
        0x80000000,         0,
    }, cancel.expected.items[20..30]);
    try std.testing.expectError(error.IncompleteFloatingResults, cancel.check("test", "direct", ""));
    try std.testing.expectEqual(44, (try conversions(a)).expected.items.len);
    const intrinsic = try fma(a);
    const historical = try frozen(a);
    try std.testing.expectEqual(8196 * 4, intrinsic.expected.items.len);
    try std.testing.expectEqual(8193, historical.expected.items.len);
    for (0..8192) |i| {
        try std.testing.expectEqualSlices(u64, historical.arguments.items[(i + 1) * 3 ..][0..3], intrinsic.arguments.items[(i + 4) * 6 ..][0..3]);
        try std.testing.expectEqual(historical.expected.items[i + 1], intrinsic.expected.items[(i + 4) * 4]);
    }
}
