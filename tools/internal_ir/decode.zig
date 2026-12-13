//! Independent decoder for the bounded, integer-only behavioral tests.
//! Names and temporary tables live in the caller's arena. After decoding, all
//! local references, branch targets and calls use checked indices.
const std = @import("std");
const S = []const u8;
const Allocator = std.mem.Allocator;

pub const max_slots = 256;
pub const max_arguments = 4;
pub const Width = u8; // 1..128, with 0 reserved for opaque pointers.
pub const Access = enum { readwrite, read, none, argmem };
pub const Global = struct {
    name: S,
    width: Width = 0,
    initial: ?u128 = null,
    immutable: bool = false,
    alignment: u8 = 0,
};
pub const Module = struct { functions: []const Function, globals: []const Global };

// The high half identifies the object. The low half holds the byte offset.
pub fn address(index: usize) u128 {
    return @as(u128, index) << 64;
}
pub const Alu = enum { add, sub, mul, @"and", @"or", xor, shl, lshr, ashr, udiv, sdiv, urem, srem };
pub const Predicate = enum { eq, ne, ult, ule, ugt, uge, slt, sle, sgt, sge };
pub const Cast = enum { trunc, zext, sext };
pub const Value = union(enum) {
    immediate: u128,
    local: usize,

    pub fn read(self: Value, locals: []const u128) u128 {
        return switch (self) {
            .immediate => |v| v,
            .local => |n| locals[n],
        };
    }
};
const zero: Value = .{ .immediate = 0 };
const Incoming = struct { value: Value, from: usize };
const Call = struct {
    name: S,
    index: usize = undefined,
    count: usize = 0,
    widths: [max_arguments]Width = undefined,
};
pub const Instruction = struct {
    kind: union(enum) {
        alu: Alu,
        cmp: Predicate,
        cast: Cast,
        select,
        phi: []const Incoming,
        call: Call,
        alloca: u8, // alignment in bytes
        gep: Width, // index width
        load: u8,
        store: u8,
        jump: struct { yes: usize, no: ?usize = null },
        ret,
    },
    args: [max_arguments]Value = @splat(zero),
    width: Width = 0, // width of integer inputs, or memory element
    result: ?usize = null,
};

const Block = struct {
    name: S,
    instructions: std.ArrayList(Instruction) = .empty,
    predecessors: u64 = 0,
    dominators: u64 = 0,
};
const Location = struct { block: usize, order: usize };
const Slot = struct { name: S, width: Width, defined: ?Location = null };

fn bit(i: usize) u64 {
    return @as(u64, 1) << @intCast(i);
}

pub const Function = struct {
    name: S,
    returns: Width,
    attribute_group: u64 = 0,
    norecurse: bool = false,
    access: Access = .readwrite,
    observer: bool = false,
    readonly: [max_arguments]bool = @splat(false),
    argc: usize = 0,
    blocks: std.ArrayList(Block) = .empty,
    slots: std.ArrayList(Slot) = .empty,

    fn block(self: *Function, a: Allocator, name: S) !usize {
        for (self.blocks.items, 0..) |b, i| if (std.mem.eql(u8, b.name, name)) return i;
        if (self.blocks.items.len == 64) return error.ResourceLimit;
        try self.blocks.append(a, .{ .name = name });
        return self.blocks.items.len - 1;
    }

    // PHI values and callees can refer forward. Track the first required type
    // and require one corresponding definition even in unexecuted branches.
    fn slot(self: *Function, a: Allocator, name: S, width: Width, defined: ?Location) !usize {
        for (self.slots.items, 0..) |*s, i| {
            if (!std.mem.eql(u8, name, s.name)) continue;
            if (s.width != width) return error.InvalidIR;
            if (defined) |loc| {
                if (s.defined != null) return error.InvalidIR;
                s.defined = loc;
            }
            return i;
        }
        if (self.slots.items.len == max_slots) return error.ResourceLimit;
        try self.slots.append(a, .{ .name = name, .width = width, .defined = defined });
        return self.slots.items.len - 1;
    }

    fn checkUse(self: Function, value: Value, at: Location) !void {
        if (value == .immediate) return;
        const def = self.slots.items[value.local].defined orelse return error.InvalidIR;
        if (def.block == at.block) {
            if (def.order >= at.order) return error.InvalidIR;
        } else if (self.blocks.items[at.block].dominators & bit(def.block) == 0) return error.InvalidIR;
    }

    fn validate(self: Function, functions: []const Function) !void {
        if (self.observer) return;
        const blocks = self.blocks.items;
        if (blocks.len == 0 or blocks[0].predecessors != 0) return error.InvalidIR;
        for (blocks) |*b| {
            if (b.instructions.items.len == 0) return error.InvalidIR;
            for (self.slots.items) |s| if (std.mem.eql(u8, b.name, s.name)) return error.InvalidIR;
        }
        // The supported CFG has a single entry and no unreachable components.
        var reachable: u64 = 1;
        for (0..blocks.len) |_| {
            const prev = reachable;
            for (blocks, 0..) |b, i| if (b.predecessors & reachable != 0) {
                reachable |= bit(i);
            };
            if (reachable == prev) break;
        }
        if (@popCount(reachable) != blocks.len) return error.UnsupportedIR;
        blocks[0].dominators = 1;
        for (blocks[1..]) |*b| b.dominators = reachable;
        var changed = true;
        while (changed) {
            changed = false;
            for (blocks[1..], 1..) |*b, i| {
                var common = reachable;
                var preds = b.predecessors;
                while (preds != 0) : (preds &= preds - 1) common &= blocks[@ctz(preds)].dominators;
                const next = common | bit(i);
                if (b.dominators != next) changed = true;
                b.dominators = next;
            }
        }
        for (blocks, 0..) |b, i| {
            for (b.instructions.items, 1..) |*ins, order| {
                for (ins.args) |arg| try self.checkUse(arg, .{ .block = i, .order = order });
                switch (ins.kind) {
                    .phi => |incoming| {
                        var missing = b.predecessors;
                        for (incoming) |v| {
                            if (missing & bit(v.from) == 0) return error.InvalidIR;
                            missing &= ~bit(v.from);
                            try self.checkUse(v.value, .{ .block = v.from, .order = blocks[v.from].instructions.items.len });
                        }
                        if (missing != 0) return error.InvalidIR;
                    },
                    .call => |*call| {
                        call.index = findFunction(functions, call.name) orelse return error.InvalidIR;
                        const callee = functions[call.index];
                        if (callee.returns != ins.width or callee.argc != call.count) return error.InvalidIR;
                        for (call.widths[0..call.count], 0..) |width, n| if (callee.slots.items[n].width != width) return error.InvalidIR;
                    },
                    else => {},
                }
            }
        }
    }
};

pub fn findFunction(functions: []const Function, name: S) ?usize {
    for (functions, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return i;
    return null;
}

pub fn mask(width: Width) u128 {
    return @as(u128, std.math.maxInt(u128)) >> @intCast(128 - width);
}

fn identifier(text: S) !S {
    if (text.len == 0) return error.InvalidIR;
    if (text[0] == '"') return error.UnsupportedIR;
    const numeric = std.ascii.isDigit(text[0]);
    for (text) |ch| {
        if (std.ascii.isDigit(ch)) continue;
        if (numeric or (!std.ascii.isAlphabetic(ch) and std.mem.indexOfScalar(u8, "-._$", ch) == null)) return error.InvalidIR;
    }
    // LLVM's numbered slots compare numerically, including leading zeroes.
    if (numeric) {
        _ = std.fmt.parseInt(u32, text, 10) catch return error.InvalidIR;
        const canonical = std.mem.trimStart(u8, text, "0");
        return if (canonical.len == 0) "0" else canonical;
    }
    return text;
}

fn unsigned(text: S) !u128 {
    for (text) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidIR;
    return std.fmt.parseInt(u128, text, 10) catch error.InvalidIR;
}

fn constant(width: Width, text: S) !u128 {
    if (width == 0) return error.InvalidIR;
    if (std.mem.eql(u8, text, "undef") or std.mem.eql(u8, text, "poison")) return error.UnsupportedIR;
    if (width == 1) {
        if (std.mem.eql(u8, text, "true")) return 1;
        if (std.mem.eql(u8, text, "false")) return 0;
    }
    if (text[0] == '-') {
        const magnitude = try unsigned(text[1..]);
        if (magnitude > (@as(u128, 1) << @intCast(width - 1))) return error.InvalidIR;
        return (0 -% magnitude) & mask(width);
    }
    const raw = try unsigned(text);
    return if (raw <= mask(width)) raw else error.InvalidIR;
}

const Decoder = struct {
    arena: Allocator,
    rest: S,
    function: Function = undefined,
    globals: std.ArrayList(Global) = .empty,

    fn next(self: *Decoder) ?S {
        const space = " \t\r\n";
        const punctuation = ",:{}()[]=";
        while (true) {
            self.rest = std.mem.trimStart(u8, self.rest, space);
            if (self.rest.len == 0) return null;
            if (self.rest[0] != ';') break;
            self.rest = self.rest[std.mem.indexOfScalar(u8, self.rest, '\n') orelse self.rest.len ..];
        }
        const len = @max(1, std.mem.indexOfAny(u8, self.rest, space ++ punctuation ++ ";") orelse self.rest.len);
        defer self.rest = self.rest[len..];
        return self.rest[0..len];
    }

    fn take(self: *Decoder) !S {
        return self.next() orelse error.InvalidIR;
    }

    fn eat(self: *Decoder, word: S) bool {
        const saved = self.rest;
        if (std.mem.eql(u8, self.next() orelse return false, word)) return true;
        self.rest = saved;
        return false;
    }

    fn expect(self: *Decoder, word: S) !void {
        if (!self.eat(word)) return error.InvalidIR;
    }

    fn name(self: *Decoder, prefix: u8) !S {
        const text = try self.take();
        if (text[0] != prefix) return error.InvalidIR;
        return identifier(text[1..]);
    }

    fn integer(self: *Decoder) !Width {
        const text = try self.take();
        if (text[0] != 'i' or (text.len > 1 and !std.ascii.isDigit(text[1]))) return error.UnsupportedIR;
        const width = try unsigned(text[1..]);
        if (width == 0) return error.InvalidIR;
        return if (width <= 128) @intCast(width) else error.UnsupportedIR;
    }

    fn scalar(self: *Decoder) !Width {
        return if (self.eat("ptr")) 0 else self.integer();
    }

    fn globalIndex(self: *Decoder, symbol: S) !usize {
        for (self.globals.items, 0..) |g, i| if (std.mem.eql(u8, g.name, symbol)) return i;
        if (self.globals.items.len == 32) return error.ResourceLimit;
        try self.globals.append(self.arena, .{ .name = symbol });
        return self.globals.items.len - 1;
    }

    fn global(self: *Decoder, symbol: S) !void {
        const index = try self.globalIndex(symbol);
        if (self.globals.items[index].initial != null) return error.InvalidIR;
        try self.expect("=");
        _ = self.eat("internal") or self.eat("private");
        const immutable = self.eat("constant");
        if (!immutable) try self.expect("global");
        const width = try self.scalar();
        // A pointer initializer can introduce a forward reference.
        const initial = if (width == 0)
            address(try self.globalIndex(try self.name('@')))
        else
            try constant(width, try self.take());
        self.globals.items[index] = .{
            .name = symbol,
            .width = width,
            .initial = initial,
            .immutable = immutable,
            .alignment = try self.alignment(width),
        };
    }

    fn value(self: *Decoder, width: Width) !Value {
        const text = try self.take();
        if (text[0] == '%') return .{ .local = try self.function.slot(self.arena, try identifier(text[1..]), width, null) };
        if (text[0] == '@' and width == 0) return .{ .immediate = address(try self.globalIndex(try identifier(text[1..]))) };
        return .{ .immediate = try constant(width, text) };
    }

    fn destination(self: *Decoder, from: usize) !usize {
        try self.expect("label");
        const id = try self.function.block(self.arena, try self.name('%'));
        const dest = &self.function.blocks.items[id];
        if (dest.predecessors & bit(from) != 0) return error.UnsupportedIR;
        dest.predecessors |= bit(from);
        return id;
    }

    fn alignment(self: *Decoder, width: Width) !u8 {
        if (width != 0 and width != 8 and width != 16 and width != 32 and width != 64 and width != 128) return error.UnsupportedIR;
        if (!self.eat(",")) return if (width == 0) 8 else width / 8;
        try self.expect("align");
        const n = try unsigned(try self.take());
        if (n == 0 or n & (n - 1) != 0) return error.InvalidIR;
        return if (n <= 128) @intCast(n) else error.UnsupportedIR;
    }

    fn instruction(self: *Decoder, at: Location) !Instruction {
        var ins: Instruction = .{ .kind = undefined };
        if (self.eat("ret")) {
            ins.kind = .ret;
            if (try self.integer() != self.function.returns) return error.InvalidIR;
            ins.args[0] = try self.value(self.function.returns);
            return ins;
        }
        if (self.eat("br")) {
            if (self.eat("i1")) {
                ins.args[0] = try self.value(1);
                try self.expect(",");
                const yes = try self.destination(at.block);
                try self.expect(",");
                ins.kind = .{ .jump = .{ .yes = yes, .no = try self.destination(at.block) } };
            } else ins.kind = .{ .jump = .{ .yes = try self.destination(at.block) } };
            return ins;
        }
        if (self.eat("store")) {
            ins.width = try self.scalar();
            ins.args[0] = try self.value(ins.width);
            try self.expect(",");
            try self.expect("ptr");
            ins.args[1] = try self.value(0);
            ins.kind = .{ .store = try self.alignment(ins.width) };
            return ins;
        }
        const dest = try self.name('%');
        try self.expect("=");
        const op = try self.take();
        var result_width: Width = undefined;
        if (std.meta.stringToEnum(Alu, op)) |alu| {
            ins.kind = .{ .alu = alu };
            ins.width = try self.integer();
            ins.args[0] = try self.value(ins.width);
            try self.expect(",");
            ins.args[1] = try self.value(ins.width);
            result_width = ins.width;
        } else if (std.mem.eql(u8, op, "icmp")) {
            ins.kind = .{ .cmp = std.meta.stringToEnum(Predicate, try self.take()) orelse return error.InvalidIR };
            ins.width = try self.integer();
            ins.args[0] = try self.value(ins.width);
            try self.expect(",");
            ins.args[1] = try self.value(ins.width);
            result_width = 1;
        } else if (std.meta.stringToEnum(Cast, op)) |cast| {
            ins.kind = .{ .cast = cast };
            ins.width = try self.integer();
            ins.args[0] = try self.value(ins.width);
            try self.expect("to");
            result_width = try self.integer();
            if (cast == .trunc and result_width >= ins.width) return error.InvalidIR;
            if (cast != .trunc and result_width <= ins.width) return error.InvalidIR;
        } else if (std.mem.eql(u8, op, "select")) {
            ins.kind = .select;
            try self.expect("i1");
            ins.args[0] = try self.value(1);
            try self.expect(",");
            result_width = try self.integer();
            ins.args[1] = try self.value(result_width);
            try self.expect(",");
            if (try self.integer() != result_width) return error.InvalidIR;
            ins.args[2] = try self.value(result_width);
        } else if (std.mem.eql(u8, op, "phi")) {
            result_width = try self.integer();
            var incoming: std.ArrayList(Incoming) = .empty;
            while (true) {
                try self.expect("[");
                const v = try self.value(result_width);
                try self.expect(",");
                const from = try self.function.block(self.arena, try self.name('%'));
                try self.expect("]");
                if (incoming.items.len == 64) return error.ResourceLimit;
                try incoming.append(self.arena, .{ .from = from, .value = v });
                if (!self.eat(",")) break;
            }
            ins.kind = .{ .phi = incoming.items };
        } else if (std.mem.eql(u8, op, "call")) {
            ins.width = try self.integer();
            var call: Call = .{ .name = try self.name('@') };
            try self.expect("(");
            if (!self.eat(")")) while (true) {
                if (call.count == max_arguments) return error.ResourceLimit;
                call.widths[call.count] = try self.integer();
                ins.args[call.count] = try self.value(call.widths[call.count]);
                call.count += 1;
                if (self.eat(")")) break;
                try self.expect(",");
            };
            ins.kind = .{ .call = call };
            result_width = ins.width;
        } else if (std.mem.eql(u8, op, "alloca")) {
            if (at.block != 0) return error.UnsupportedIR;
            const array = self.eat("[");
            if (array) {
                if (!self.eat("1")) return error.UnsupportedIR;
                try self.expect("x");
            }
            ins.width = try self.integer();
            if (array) try self.expect("]");
            ins.kind = .{ .alloca = try self.alignment(ins.width) };
            result_width = 0;
        } else if (std.mem.eql(u8, op, "getelementptr")) {
            ins.width = try self.integer();
            if (ins.width != 32) return error.UnsupportedIR;
            try self.expect(",");
            try self.expect("ptr");
            ins.args[0] = try self.value(0);
            try self.expect(",");
            const index_width = try self.integer();
            ins.args[1] = try self.value(index_width);
            ins.kind = .{ .gep = index_width };
            result_width = 0;
        } else if (std.mem.eql(u8, op, "load")) {
            result_width = try self.scalar();
            ins.width = result_width;
            try self.expect(",");
            try self.expect("ptr");
            ins.args[0] = try self.value(0);
            ins.kind = .{ .load = try self.alignment(ins.width) };
        } else return error.UnsupportedIR;
        ins.result = try self.function.slot(self.arena, dest, result_width, at);
        return ins;
    }

    fn body(self: *Decoder) !void {
        var total: usize = 0;
        while (!self.eat("}")) {
            const saved = self.rest;
            const first = try self.take();
            const label = if (self.eat(":")) try identifier(first) else blk: {
                if (total != 0) return error.InvalidIR;
                self.rest = saved;
                break :blk "";
            };
            const id = try self.function.block(self.arena, label);
            if (self.function.blocks.items[id].instructions.items.len != 0) return error.InvalidIR;
            var past_phi = false;
            while (true) {
                if (total == 512) return error.ResourceLimit;
                total += 1;
                const order = self.function.blocks.items[id].instructions.items.len + 1;
                const ins = try self.instruction(.{ .block = id, .order = order });
                // A branch or PHI may have grown the block table during decoding.
                if (ins.kind == .phi and past_phi) return error.InvalidIR;
                if (ins.kind != .phi) past_phi = true;
                try self.function.blocks.items[id].instructions.append(self.arena, ins);
                if (ins.kind == .jump or ins.kind == .ret) break;
            }
        }
    }

    fn group(self: *Decoder) !u64 {
        const ref = try self.take();
        if (ref[0] != '#') return error.InvalidIR;
        const id = try unsigned(ref[1..]);
        if (id >= 64) return error.ResourceLimit;
        return bit(@intCast(id));
    }

    // Accept the specific function properties emitted for these integer
    // probes. Unrecognized attributes could change the observable contract.
    const Properties = struct { norecurse: bool, access: Access };
    fn properties(self: *Decoder) !Properties {
        try self.expect("=");
        try self.expect("{");
        const Property = enum { mustprogress, nofree, norecurse, nosync, nounwind, willreturn, @"noinline", memory };
        var seen: std.EnumSet(Property) = .empty;
        var access = Access.readwrite;
        while (!self.eat("}")) {
            const attr = std.meta.stringToEnum(Property, try self.take()) orelse return error.UnsupportedIR;
            if (seen.contains(attr)) return error.UnsupportedIR;
            seen.insert(attr);
            if (attr == .memory) {
                try self.expect("(");
                access = std.meta.stringToEnum(Access, try self.take()) orelse return error.UnsupportedIR;
                if (access == .argmem) {
                    try self.expect(":");
                    try self.expect("readwrite");
                }
                try self.expect(")");
            }
        }
        if (seen.count() == 0) return error.InvalidIR;
        return .{ .norecurse = seen.contains(.norecurse), .access = access };
    }

    fn decode(self: *Decoder) !Module {
        var list: std.ArrayList(Function) = .empty;
        while (true) {
            const saved = self.rest;
            const token = self.next() orelse break;
            if (token[0] == '@') {
                try self.global(try identifier(token[1..]));
                continue;
            }
            const declaration = std.mem.eql(u8, token, "declare");
            if (!declaration and !std.mem.eql(u8, token, "define")) {
                self.rest = saved;
                break;
            }
            if (list.items.len == 32) return error.ResourceLimit;
            if (!declaration) _ = self.eat("internal") or self.eat("private");
            const returns = try self.integer();
            const symbol = try self.name('@');
            if (findFunction(list.items, symbol) != null) return error.InvalidIR;
            self.function = .{ .name = symbol, .returns = returns, .observer = declaration };
            try self.expect("(");
            if (declaration) {
                if (!std.mem.eql(u8, symbol, "optimizer_observe") or returns != 32) return error.UnsupportedIR;
                try self.expect("i32");
                try self.expect(",");
                try self.expect("i32");
                try self.expect(")");
                self.function.argc = 2;
                try self.function.slots.appendSlice(self.arena, &.{
                    .{ .name = "value", .width = 32 }, .{ .name = "bias", .width = 32 },
                });
                try list.append(self.arena, self.function);
                continue;
            }
            if (!self.eat(")")) while (true) {
                if (self.function.argc == max_arguments) return error.ResourceLimit;
                const width = try self.scalar();
                if (width == 0 and self.eat("readonly")) {
                    self.function.readonly[self.function.argc] = true;
                    try self.expect("captures");
                    try self.expect("(");
                    try self.expect("none");
                    try self.expect(")");
                }
                _ = try self.function.slot(self.arena, try self.name('%'), width, .{ .block = 0, .order = 0 });
                self.function.argc += 1;
                if (self.eat(")")) break;
                try self.expect(",");
            };
            if (!self.eat("{")) {
                self.function.attribute_group = try self.group();
                try self.expect("{");
            }
            try self.body();
            try list.append(self.arena, self.function);
        }
        var declared: u64 = 0;
        var groups: [64]Properties = undefined;
        while (self.eat("attributes")) {
            const id = try self.group();
            if (declared & id != 0) return error.InvalidIR;
            declared |= id;
            groups[@ctz(id)] = try self.properties();
        }
        if (self.next() != null) return error.UnsupportedIR;
        for (list.items) |*f| {
            if (f.attribute_group & ~declared != 0) return error.InvalidIR;
            if (f.attribute_group != 0) {
                const attrs = groups[@ctz(f.attribute_group)];
                f.norecurse = attrs.norecurse;
                f.access = attrs.access;
            }
            try f.validate(list.items);
        }
        for (self.globals.items) |g| {
            if (g.initial == null or findFunction(list.items, g.name) != null) return error.InvalidIR;
        }
        return .{ .functions = list.items, .globals = self.globals.items };
    }
};

pub fn decodeModule(arena: Allocator, source: S) !Module {
    if (source.len > 1024 * 1024) return error.ResourceLimit;
    var parser: Decoder = .{ .arena = arena, .rest = try arena.dupe(u8, source) };
    return parser.decode();
}
