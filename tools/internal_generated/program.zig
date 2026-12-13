//! Generate defined integer programs and compute their answers before printing
//! IR. The neutral layers vary instruction order without changing the model.
const std = @import("std");
const Input = @import("driver.zig").Input;
const Allocator = std.mem.Allocator;

pub const Family = enum { signed, carry, split_low, split_high, stack_loop, pressure, narrow8, narrow16, alias, sext };
const retained_root = "test/behavioral/rejections/";

pub const Program = struct {
    seed: u32,
    family: Family,
    layers: u3 = 0b111,
    fault: bool = false,
    // Reduction only. The original answer does not depend on how control
    // flow is joined or whether the helper is inlined.
    compact: bool = false,

    pub fn generate(seed: u32) Program {
        const families = [_]Family{ .signed, .carry, .split_low, .split_high, .stack_loop, .pressure, .narrow8, .narrow16 };
        return .{ .seed = seed, .family = families[seed % families.len] };
    }

    pub fn retained(family: Family) Program {
        return .{ .seed = 0, .family = family, .layers = 0 };
    }

    pub fn fixture(self: Program) ?[]const u8 {
        return switch (self.family) {
            .alias => retained_root ++ "live_narrow_alias.ll",
            .sext => retained_root ++ "sext16.ll",
            else => null,
        };
    }

    pub fn calls(self: Program) bool {
        return !self.compact and (self.family == .split_low or self.family == .split_high or self.family == .pressure);
    }

    pub fn functions(self: Program) []const []const u8 {
        if (!self.calls()) return &.{"probe"};
        if (self.family == .split_high) return &.{ "extract", "helper", "probe" };
        return &.{ "helper", "probe" };
    }

    pub fn canCompact(self: Program) bool {
        return self.calls() or self.family == .signed or self.family == .carry;
    }

    fn salt(self: Program) i32 {
        return @bitCast(self.seed *% 1664525 +% 1013904223);
    }

    fn lanes(self: Program) usize {
        return 10 + (self.seed >> 3) % 5;
    }

    pub fn expected(self: Program, pair: Input) i32 {
        const x = pair.x;
        const y = pair.y;
        const key = self.salt();
        return switch (self.family) {
            .signed => if (x < y) (x ^ key) +% y else (y ^ key) -% x,
            .carry => blk: {
                const a: u32 = @bitCast(x);
                const b: u32 = @bitCast(y);
                const carry: i32 = @intCast((@as(u64, a) + b) >> 32);
                const sum = @as(i64, x) + y;
                const overflow: i32 = @intFromBool(sum > std.math.maxInt(i32) or sum < std.math.minInt(i32));
                break :blk (x +% y) ^ (if (carry == 1) key else y) ^ overflow;
            },
            .split_low, .split_high => (x +% key) ^ y,
            .stack_loop => blk: {
                var state = x;
                for (0..@as(usize, @intCast(y & 15))) |i| state = (state ^ @as(i32, @intCast(i))) +% key;
                break :blk state ^ (if (y & 1 == 0) x else y);
            },
            .pressure => blk: {
                var result = y ^ key;
                for (0..self.lanes()) |i| result ^= x +% @as(i32, @intCast(i + 1));
                break :blk result;
            },
            .narrow8 => ((x +% key) & 255) ^ y,
            .narrow16 => ((x +% key) & 65535) ^ y,
            .alias, .sext => blk: {
                const b = (x +% 1) ^ y;
                const q = @divTrunc(b, 8);
                const shift: i32 = @bitCast(@as(u32, @bitCast(b)) >> 3);
                const signed_low: i16 = @truncate(q);
                const left = if (self.family == .alias) (q & 65535) +% (q >> 2) else @as(i32, signed_low) >> 2;
                break :blk left ^ shift;
            },
        };
    }

    pub fn render(self: Program, a: Allocator) ![]u8 {
        if (self.fixture() != null) return error.UseRetainedFixture;
        var text = std.Io.Writer.Allocating.init(a);
        defer text.deinit();
        const w = &text.writer;
        const key = self.salt();
        if (self.calls()) {
            if (self.family == .split_high) {
                try w.writeAll("define i32 @extract(i32 %v) {\nentry:\n  %r = lshr i32 %v, 16\n  ret i32 %r\n}\n");
            }
            try w.writeAll("define i32 @helper(i32 %v) {\nentry:\n");
            switch (self.family) {
                .split_low => try w.writeAll("  %r = and i32 %v, 65535\n"),
                .split_high => try w.writeAll("  %r = call i32 @extract(i32 %v)\n"),
                .pressure => try w.print("  %r = xor i32 %v, {d}\n", .{key}),
                else => unreachable,
            }
            try w.writeAll("  ret i32 %r\n}\n");
        }
        try w.writeAll("define i32 @probe(i32 %x, i32 %y) {\nentry:\n");
        var prior: []const u8 = "%x";
        const names = [_][]const u8{ "%p0", "%p1", "%p2" };
        var random: u32 = @bitCast(key);
        for (names, 0..) |name, index| {
            random = random *% 22695477 +% 1;
            if ((self.layers & (@as(u3, 1) << @intCast(index))) == 0) continue;
            const use_xor = random & 0x8000 != 0;
            const operand: i32 = @bitCast(random);
            try w.print("  %t{d} = {s} i32 {s}, {d}\n", .{ index, if (use_xor) "xor" else "add", prior, operand });
            try w.print("  {s} = {s} i32 %t{d}, {d}\n", .{ name, if (use_xor) "xor" else "sub", index, operand });
            prior = name;
        }
        switch (self.family) {
            .signed => {
                try w.print("  %cond = icmp {s} i32 {s}, %y\n", .{ if (self.fault) "ult" else "slt", prior });
                try w.writeAll("  br i1 %cond, label %less, label %other\nless:\n");
                try w.print("  %mix = xor i32 {s}, {d}\n", .{ prior, key });
                try w.writeAll("  %a = add i32 %mix, %y\n");
                try w.writeAll(if (self.compact) "  ret i32 %a\nother:\n" else "  br label %join\nother:\n");
                try w.print("  %alt = xor i32 %y, {d}\n  %b = sub i32 %alt, {s}\n", .{ key, prior });
                if (self.compact) {
                    try w.writeAll("  ret i32 %b\n}\n");
                    return text.toOwnedSlice();
                }
                try w.writeAll("  br label %join\njoin:\n  %result = phi i32 [ %a, %less ], [ %b, %other ]\n");
            },
            .carry => {
                try w.print("  %sum = add i32 {s}, %y\n  %cond = icmp ult i32 %sum, {s}\n", .{ prior, prior });
                if (self.compact) {
                    try w.print("  %mask = select i1 %cond, i32 {d}, i32 %y\n", .{key});
                } else {
                    try w.writeAll("  br i1 %cond, label %wrapped, label %plain\nwrapped:\n  br label %join\nplain:\n  br label %join\njoin:\n");
                    try w.print("  %mask = phi i32 [ {d}, %wrapped ], [ %y, %plain ]\n", .{key});
                }
                try w.print("  %dx = xor i32 %sum, {s}\n", .{prior});
                try w.writeAll(
                    \\  %dy = xor i32 %sum, %y
                    \\  %changes = and i32 %dx, %dy
                    \\  %overflow = lshr i32 %changes, 31
                    \\  %selected = xor i32 %sum, %mask
                    \\  %result = xor i32 %selected, %overflow
                    \\
                );
            },
            .split_low, .split_high => {
                try w.print("  %word = add i32 {s}, {d}\n", .{ prior, key });
                if (self.compact) {
                    try w.writeAll("  %hi = lshr i32 %word, 16\n  %lo = and i32 %word, 65535\n");
                } else if (self.family == .split_low) {
                    try w.writeAll("  %hi = lshr i32 %word, 16\n  %lo = call i32 @helper(i32 %word)\n");
                } else {
                    try w.writeAll("  %lo = and i32 %word, 65535\n  %hi = call i32 @helper(i32 %word)\n");
                }
                try w.writeAll("  %upper = shl i32 %hi, 16\n  %whole = or i32 %upper, %lo\n  %result = xor i32 %whole, %y\n");
            },
            .stack_loop => {
                try w.print("  %slot = alloca [1 x i32], align 4\n  store i32 {s}, ptr %slot, align 4\n", .{prior});
                try w.writeAll(
                    \\  %limit = and i32 %y, 15
                    \\  br label %loop
                    \\loop:
                    \\  %i = phi i32 [ 0, %entry ], [ %next, %body ]
                    \\  %left = phi i32 [ %x, %entry ], [ %right, %body ]
                    \\  %right = phi i32 [ %y, %entry ], [ %left, %body ]
                    \\  %done = icmp eq i32 %i, %limit
                    \\  br i1 %done, label %exit, label %body
                    \\body:
                    \\  %old = load i32, ptr %slot, align 4
                    \\  %mixed = xor i32 %old, %i
                    \\
                );
                try w.print("  %new = add i32 %mixed, {d}\n", .{key});
                try w.writeAll("  store i32 %new, ptr %slot, align 4\n  %next = add i32 %i, 1\n  br label %loop\nexit:\n  %loaded = load i32, ptr %slot, align 4\n  %result = xor i32 %loaded, %left\n");
            },
            .pressure => {
                for (0..self.lanes()) |i| try w.print("  %v{d} = add i32 {s}, {d}\n", .{ i, prior, i + 1 });
                if (self.compact) {
                    try w.print("  %a0 = xor i32 %y, {d}\n", .{key});
                } else {
                    try w.writeAll("  %a0 = call i32 @helper(i32 %y)\n");
                }
                for (0..self.lanes()) |i| try w.print("  %a{d} = xor i32 %a{d}, %v{d}\n", .{ i + 1, i, i });
                try w.print("  ret i32 %a{d}\n}}\n", .{self.lanes()});
                return text.toOwnedSlice();
            },
            .narrow8, .narrow16 => {
                const width: u8 = if (self.family == .narrow8) 8 else 16;
                try w.print("  %a = add i32 {s}, {d}\n", .{ prior, key });
                try w.print("  %n = trunc i32 %a to i{d}\n  %wide = zext i{d} %n to i32\n", .{ width, width });
                try w.writeAll("  %result = xor i32 %wide, %y\n");
            },
            .alias, .sext => unreachable,
        }
        try w.writeAll("  ret i32 %result\n}\n");
        return text.toOwnedSlice();
    }
};
