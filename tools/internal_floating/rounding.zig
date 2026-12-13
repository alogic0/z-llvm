//! Finite binary values are sign * significand * 2^exponent. All arithmetic
//! here uses integers. In particular, the two steps of strict cancellation
//! round separately, including the value stored by fast_shared64.
const std = @import("std");

const Finite = struct {
    negative: bool,
    significand: u128,
    exponent: i32,

    // A full binary64 product needs at most 106 bits. Align the leading
    // one at bit 126, reserving one carry bit and at least 21 low bits.
    fn normalize(self: Finite) Finite {
        const shift: u7 = @intCast(@clz(self.significand) - 1);
        return .{ .negative = self.negative, .significand = self.significand << shift, .exponent = self.exponent - shift };
    }

    fn plus(lhs: Finite, rhs: Finite) Finite {
        if (lhs.significand == 0 and rhs.significand == 0)
            return .{ .negative = lhs.negative and rhs.negative, .significand = 0, .exponent = 0 };
        if (lhs.significand == 0) return rhs;
        if (rhs.significand == 0) return lhs;
        const x = lhs.normalize();
        const y = rhs.normalize();
        if (x.exponent < y.exponent or (x.exponent == y.exponent and x.significand < y.significand)) return rhs.plus(lhs);
        // For nearby operands alignment is exact even after cancellation.
        // Across larger gaps fold all discarded bits into one sticky bit so
        // a tiny addend can still break an exact tie in either direction.
        const gap: u7 = @intCast(@min(127, x.exponent - y.exponent));
        const shifted = y.significand >> gap;
        const aligned = shifted | @as(u128, @intFromBool(shifted << gap != y.significand));
        const sum = if (x.negative == y.negative) x.significand + aligned else x.significand - aligned;
        return .{ .negative = x.negative and sum != 0, .significand = sum, .exponent = x.exponent };
    }
};

/// Round the quotient to nearest, breaking ties towards even.
fn scale(value: u128, shift: i32) u128 {
    if (shift <= 0) return value << @intCast(-shift);
    if (shift >= 128) return @intFromBool(shift == 128 and value > (@as(u128, 1) << 127));
    const half = @as(u128, 1) << @intCast(shift - 1);
    const tail = value & (2 * half - 1);
    const kept = value >> @intCast(shift);
    return kept + @as(u128, @intFromBool(tail > half or (tail == half and kept & 1 == 1)));
}

pub fn Binary(comptime T: type) type {
    const fraction = if (T == u32) 23 else if (T == u64) 52 else @compileError("expected binary32 or binary64");
    const bias = if (T == u32) 127 else 1023;
    const sign = @as(T, 1) << (@bitSizeOf(T) - 1);
    const hidden = @as(T, 1) << fraction;
    return struct {
        pub const infinity: T = sign - hidden;

        fn decode(bits: T) Finite {
            std.debug.assert(bits & ~sign < infinity);
            const field: i32 = @intCast((bits & ~sign) >> fraction);
            return .{
                .negative = bits & sign != 0,
                .significand = (bits & (hidden - 1)) | (if (field == 0) @as(T, 0) else hidden),
                .exponent = @as(i32, @max(1, field)) - bias - fraction,
            };
        }

        fn encode(value: Finite) T {
            const prefix = if (value.negative) sign else 0;
            if (value.significand == 0) return prefix;
            const top = value.exponent + 127 - @as(i32, @clz(value.significand));
            if (top > bias) return prefix | infinity;
            const exponent = @max(top, 1 - bias);
            const rounded: T = @intCast(scale(value.significand, exponent - fraction - value.exponent));
            // Count the leading bit in rounded. A carry naturally advances
            // the exponent, including promotion from subnormal to normal.
            const base = @as(T, @intCast(exponent + bias - 1)) << fraction;
            return prefix | (base + rounded);
        }

        pub fn convert(bits: T, comptime To: type) To {
            if (bits & ~sign == infinity) return Binary(To).infinity | (if (bits & sign == 0) @as(To, 0) else @as(To, 1) << (@bitSizeOf(To) - 1));
            return Binary(To).encode(decode(bits));
        }

        pub fn fromSigned(value: i32) T {
            return encode(.{ .negative = value < 0, .significand = @abs(value), .exponent = 0 });
        }

        pub fn add(a: T, b: T) T {
            return encode(decode(a).plus(decode(b)));
        }

        fn product(a: T, b: T) Finite {
            const x = decode(a);
            const y = decode(b);
            return .{
                .negative = x.negative != y.negative,
                .significand = x.significand * y.significand,
                .exponent = x.exponent + y.exponent,
            };
        }

        pub fn fused(a: T, b: T, c: T) T {
            return encode(product(a, b).plus(decode(c)));
        }

        pub fn separate(a: T, b: T, c: T) T {
            const rounded = encode(product(a, b));
            return if (rounded & ~sign == infinity) rounded else add(rounded, c);
        }

        pub fn cancel(bits: T) struct { stored: T, result: T } {
            const offset: T = if (T == u32) 0x4b800000 else 0x4270000000000000;
            const stored = add(bits, offset);
            return .{ .stored = stored, .result = add(stored, sign | offset) };
        }
    };
}

test "fused cancellation, ties at zero and overflow" {
    const d = Binary(u64);
    const s = Binary(u32);
    try std.testing.expectEqual(0xbc90000000000000, d.fused(0x3ff0000002000000, 0x3feffffffc000000, 0xbff0000000000000));
    try std.testing.expectEqual(0xb2800000, s.fused(0x3f800400, 0x3f7ff800, 0xbf800000));
    try std.testing.expectEqual(0, d.separate(0x3ff0000002000000, 0x3feffffffc000000, 0xbff0000000000000));
    try std.testing.expectEqual(0, s.separate(0x3f800400, 0x3f7ff800, 0xbf800000));
    try std.testing.expectEqual(0, d.fused(1, 0x3fe0000000000000, 0));
    try std.testing.expectEqual(2, d.fused(1, 0x3fe0000000000000, 1));
    try std.testing.expectEqual(d.infinity, d.fused(0x7fefffffffffffff, 0x4000000000000000, 0));
}

test "a single subnormal bit breaks a product tie in either direction" {
    const d = Binary(u64);
    // (1 + 2^-52) * 1.5 is halfway between the first and second
    // representable successors of 1.5. The low bit of the addend matters.
    const x = 0x3ff0000000000001;
    const y = 0x3ff8000000000000;
    try std.testing.expectEqual(y + 1, d.fused(x, y, 0x8000000000000001));
    try std.testing.expectEqual(y + 2, d.fused(x, y, 1));
    try std.testing.expectEqual(y + 2, d.separate(x, y, 0x8000000000000001));
}

test "rounding is ties to even on both sides of a power of two" {
    const d = Binary(u64);
    const s = Binary(u32);
    try std.testing.expectEqual(0, d.cancel(0x3f20000000000000).result); // 2^-13
    try std.testing.expectEqual(0x3f40000000000000, d.cancel(0x3f38000000000000).result); // 3 * 2^-13
    try std.testing.expectEqual(0, s.cancel(0x3f800000).result);
    try std.testing.expectEqual(0x40800000, s.cancel(0x40400000).result);
    try std.testing.expectEqual(0xbf800000, s.cancel(0xbf800000).result);
    try std.testing.expectEqual(0, s.cancel(0x80000000).result);
    try std.testing.expectEqual(0x80000000, s.add(0x80000000, 0x80000000));
    try std.testing.expectEqual(0x0010000000000000, d.add(0x000fffffffffffff, 1));
    try std.testing.expectEqual(0x7fefffffffffffff, d.cancel(0x7fefffffffffffff).result);
}

test "conversion preserves signed zeros, rounds tiny values and carries to infinity" {
    const d = Binary(u64);
    const s = Binary(u32);
    try std.testing.expectEqual(0x8000000000000000, s.convert(0x80000000, u64));
    try std.testing.expectEqual(0x36a0000000000000, s.convert(1, u64));
    try std.testing.expectEqual(0, d.convert(0x3690000000000000, u32));
    try std.testing.expectEqual(1, d.convert(0x3690000000000001, u32));
    try std.testing.expectEqual(0x80000000, d.convert(0x8000000000000001, u32));
    try std.testing.expectEqual(0x7f800000, d.convert(0x47effffff0000000, u32));
    try std.testing.expectEqual(0x4b800002, s.fromSigned(16777219));
    try std.testing.expectEqual(0xcf000000, s.fromSigned(std.math.minInt(i32)));
}
