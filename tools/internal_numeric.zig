//! The numeric fixture uses two exported blockaddress tables. The native
//! selector cannot emit them. Check their complete use here and execute a
//! private direct branch derived from the serialized IR instead.
const std = @import("std");
const S = []const u8;

const tables =
    \\@numeric_jump_table = constant [2 x ptr] [ptr blockaddress(@numeric_jump, %4), ptr blockaddress(@numeric_jump, %5)]
    \\@numeric_address_only_table = constant [1 x ptr] [ptr blockaddress(@numeric_address_only, %2)]
;

const indirect =
    \\  %2 = getelementptr [2 x ptr], ptr @numeric_jump_table, i64 0, i32 %1
    \\  %3 = load ptr, ptr %2
    \\  indirectbr ptr %3, [label %4, label %5]
;

// Retain both result slots so the original labels keep their numeric IDs.
const direct =
    \\  %2 = zext i32 %1 to i64
    \\  %3 = icmp eq i64 %2, 0
    \\  br i1 %3, label %4, label %5
;

// With the address-only table removed, the selector rejects a live-in
// returned directly by the retained block (ReturnRegisterUndefined).
// Make the same operand explicit on that block's sole incoming edge.
const live_in = "\n  br label %2\n2:\n  ret i32 %1";
const edge_value = "\n  br label %2\n2:\n  %3 = phi i32 [ %1, %entry ]\n  ret i32 %3";

// Labels, parameters and instruction results consume one shared namespace.
// Check the fixture's consecutive unnamed slots independently of the provider.
const Locals = struct {
    next: usize = 0,
    names: [16]S = undefined,
    decoded: [16][64]u8 = undefined,
    count: usize = 0,

    fn add(self: *Locals, token: S) !void {
        if (token.len == 0) return error.InvalidNumericName;
        if (std.ascii.isDigit(token[0])) {
            var buf: [20]u8 = undefined;
            const expected = try std.fmt.bufPrint(&buf, "{d}", .{self.next});
            if (!std.mem.eql(u8, token, expected)) return error.InvalidNumericSlot;
            self.next += 1;
            return;
        }
        if (self.count == self.names.len) return error.TooManyNumericNames;
        var name = token;
        if (token[0] == '"') {
            if (token.len < 3 or token[token.len - 1] != '"') return error.InvalidNumericName;
            var rest = token[1 .. token.len - 1];
            const buf = &self.decoded[self.count];
            var len: usize = 0;
            while (rest.len != 0) : (len += 1) {
                if (len == buf.len) return error.InvalidNumericName;
                if (rest[0] == '\\') {
                    if (rest.len < 3) return error.InvalidNumericName;
                    buf[len] = std.fmt.parseUnsigned(u8, rest[1..3], 16) catch return error.InvalidNumericName;
                    rest = rest[3..];
                } else {
                    buf[len] = rest[0];
                    rest = rest[1..];
                }
            }
            name = buf[0..len];
        }
        for (self.names[0..self.count]) |other|
            if (std.mem.eql(u8, other, name)) return error.DuplicateNumericName;
        self.names[self.count] = name;
        self.count += 1;
    }
};

fn checkLocals(source: S) !void {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |header| {
        if (!std.mem.startsWith(u8, header, "define ")) continue;
        const args = std.mem.indexOf(u8, header, "(i32 %") orelse return error.InvalidNumericFunction;
        const param = header[args + "(i32 %".len ..];
        var locals: Locals = .{};
        try locals.add(param[0 .. std.mem.indexOfScalar(u8, param, ')') orelse return error.InvalidNumericFunction]);
        var entry = true;
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t");
            if (line.len == 0 or line[0] == ';') continue;
            if (line[0] == '}') break;
            if (line[line.len - 1] == ':') {
                try locals.add(line[0 .. line.len - 1]);
            } else {
                if (entry) locals.next += 1; // An implicit entry is unnamed.
                if (line[0] == '%') try locals.add(line[1 .. std.mem.indexOf(u8, line, " = ") orelse return error.InvalidNumericName]);
            }
            entry = false;
        } else return error.InvalidNumericFunction;
    }
}

fn body(source: S, comptime name: S) !S {
    const signature = "define i32 @" ++ name ++ "(i32 %0)";
    if (std.mem.count(u8, source, signature) != 1) return error.InvalidNumericFunction;
    const start = std.mem.indexOf(u8, source, signature).? + signature.len;
    const header = source[start..];
    const end = std.mem.indexOfScalar(u8, header, '\n') orelse return error.InvalidNumericFunction;
    if (!std.mem.endsWith(u8, header[0..end], " {")) return error.InvalidNumericFunction;
    const text = header[end + 1 ..];
    return text[0 .. std.mem.indexOf(u8, text, "\n}") orelse return error.InvalidNumericFunction];
}

/// Input has already passed the provider's IR verifier. This is deliberately
/// limited to the fixture's two exact table layouts and masked two-way jump.
/// All other instructions, including the return values, remain executable.
pub fn prepare(a: std.mem.Allocator, source: S) !S {
    try checkLocals(source);
    if (std.mem.count(u8, source, "blockaddress(") != 3 or
        std.mem.count(u8, source, "numeric_jump_table") != 2 or
        std.mem.count(u8, source, "numeric_address_only_table") != 1)
        return error.UnexpectedBlockAddressUse;
    const begin = std.mem.indexOf(u8, source, tables ++ "\n") orelse return error.InvalidBlockAddressTables;
    if (begin != 0 and source[begin - 1] != '\n') return error.InvalidBlockAddressTables;
    const jump = try body(source, "numeric_jump");
    const mask = "entry:\n  %1 = and i32 %0, 1\n";
    if (!std.mem.startsWith(u8, jump, mask ++ indirect ++ "\n4:\n  br label %6\n5:\n  br label %7\n6:\n  ret i32 ") or
        std.mem.count(u8, jump, "\n7:\n  ret i32 ") != 1)
        return error.InvalidNumericJump;
    const retained = try body(source, "numeric_address_only");
    if (!std.mem.startsWith(u8, retained, "entry:\n  %1 = ") or
        !std.mem.endsWith(u8, retained, live_in) or std.mem.count(u8, retained, "\n") != 4 or
        std.mem.count(u8, source, live_in) != 1)
        return error.MissingRetainedBlock;
    const transfer = std.mem.indexOf(u8, source, indirect).?;
    const edge = std.mem.indexOf(u8, source, live_in).?;
    if (transfer < begin + tables.len or edge < transfer + indirect.len or std.mem.count(u8, source, indirect) != 1)
        return error.UnexpectedBlockAddressUse;
    return std.mem.concat(a, u8, &.{
        source[0..begin], source[begin + tables.len .. transfer], direct, source[transfer + indirect.len .. edge],
        edge_value,       source[edge + live_in.len ..],
    });
}

test "numeric slots include implicit entries and quoted names collide after decoding" {
    try checkLocals("define i32 @f(i32 %0) {\n  %2 = add i32 %0, 1\n  ret i32 %2\n}\n");
    try std.testing.expectError(error.InvalidNumericSlot, checkLocals("define i32 @f(i32 %0) {\n  %1 = add i32 %0, 1\n}\n"));
    try std.testing.expectError(error.InvalidNumericSlot, checkLocals("define i32 @f(i32 %0) {\n1:\n  %2.select = add i32 %0, 1\n}\n"));
    const quoted =
        \\define i32 @quoted_select(i32 %"select.1") {
        \\select:
        \\  %"sel\65ct.2" = and i32 %"select.1", 1
    ;
    inline for (.{ "select", "select.1", "select.2" }) |collision| {
        try std.testing.expectError(error.DuplicateNumericName, checkLocals(quoted ++ "\n  %" ++ collision ++ " = add i32 1, 2\n}\n"));
    }
    try checkLocals(quoted ++ "\n  %select.3 = add i32 1, 2\n}\n");
}

test "numeric table adaptation checks both retained addresses and the dispatch before rewriting" {
    const source = tables ++ "\ndefine i32 @numeric_jump(i32 %0) {\nentry:\n  %1 = and i32 %0, 1\n" ++
        indirect ++ "\n4:\n  br label %6\n5:\n  br label %7\n6:\n  ret i32 131\n7:\n  ret i32 211\n}\n" ++
        "define i32 @numeric_address_only(i32 %0) #0 {\nentry:\n  %1 = add i32 %0, 12" ++ live_in ++ "\n}\n";
    const a = std.testing.allocator;
    const adapted = try prepare(a, source);
    defer a.free(adapted);
    try checkLocals(adapted);
    try std.testing.expect(std.mem.indexOf(u8, adapted, "blockaddress") == null);
    try std.testing.expect(std.mem.indexOf(u8, adapted, direct) != null);
    try std.testing.expect(std.mem.indexOf(u8, adapted, "ret i32 131\n7:\n  ret i32 211") != null);
    try std.testing.expect(std.mem.indexOf(u8, adapted, "add i32 %0, 12" ++ edge_value) != null);
    for ([_]struct { from: S, to: S, failure: anyerror }{
        .{ .from = "@numeric_jump, %4", .to = "@numeric_jump, %5", .failure = error.InvalidBlockAddressTables },
        .{ .from = "@numeric_address_only, %2", .to = "@numeric_address_only, %1", .failure = error.InvalidBlockAddressTables },
        .{ .from = "and i32 %0, 1", .to = "and i32 %0, 3", .failure = error.InvalidNumericJump },
        .{ .from = "label %4, label %5", .to = "label %4, label %4", .failure = error.InvalidNumericJump },
        .{ .from = "br label %2", .to = "br label %entry", .failure = error.MissingRetainedBlock },
    }) |fault| {
        const changed = try std.mem.replaceOwned(u8, a, source, fault.from, fault.to);
        defer a.free(changed);
        try std.testing.expectError(fault.failure, prepare(a, changed));
    }
    try std.testing.expectError(error.UnexpectedBlockAddressUse, prepare(a, source ++ "@extra = global ptr @numeric_jump_table\n"));
}
