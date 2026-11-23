//! Inspect the bounded verifier used in the self-built provider comparison.
//! ELF payloads, symbol names and section names borrow the input file.
const std = @import("std");
const contract = @import("object_contract.zig");
const layout = std.elf.Elf64;

pub const Kind = enum { relocatable, executable };
pub const Function = struct { symbol: []const u8, address: u64, size: u64, file_offset: u64 };
pub const Incoming = struct { section: []const u8, offset: u64, type: u32, symbol: []const u8, addend: i64 };
pub const Record = struct { function: Function, raw: []const u8, relocation_offset: usize, incoming: []const Incoming };

pub const Elf = struct {
    file: contract.Elf,
    kind: Kind,
    table: []contract.Section,
    section_names: []const u8,
    text: usize,
    symtab: usize,
    symbol_names: []const u8,

    pub fn init(a: std.mem.Allocator, data: []const u8, kind: Kind) !Elf {
        const file: contract.Elf = .{ .data = data };
        const table = try contract.sections(a, file);
        errdefer a.free(table);
        const header = try file.read(layout.Ehdr, 0);
        const expected: std.elf.ET = if (kind == .relocatable) .REL else .EXEC;
        if (header.ident.version != 1 or header.version != 1 or header.machine != .X86_64 or header.type != expected)
            return error.UnexpectedElfFormat;
        if (header.shstrndx == 0 or header.shstrndx >= table.len) return error.InvalidElfStringTable;
        const shstrings = table[header.shstrndx];
        if (shstrings.kind != @backingInt(std.elf.SHT.STRTAB)) return error.InvalidElfStringTable;
        const names = try file.payload(shstrings);
        var text_index: ?usize = null;
        var symbol_index: ?usize = null;
        for (table, 0..) |section, i| {
            const name = try contract.string(names, section.name);
            if (std.mem.eql(u8, name, ".text")) {
                if (text_index != null) return error.DuplicateTextSection;
                text_index = i;
            }
            if (std.mem.eql(u8, name, ".symtab")) {
                if (symbol_index != null) return error.DuplicateSymbolTable;
                symbol_index = i;
            }
        }
        const ti = text_index orelse return error.MissingTextSection;
        const text = table[ti];
        const text_flags = std.elf.SHF_ALLOC | std.elf.SHF_EXECINSTR;
        if (text.kind != @backingInt(std.elf.SHT.PROGBITS) or (text.flags & text_flags) != text_flags)
            return error.InvalidTextSection;
        _ = try std.math.add(u64, text.address, text.size);
        if (kind == .relocatable and text.address != 0) return error.InvalidRelocatableTextAddress;
        const si = symbol_index orelse return error.MissingSymbolTable;
        const symbols = table[si];
        if (symbols.kind != @backingInt(std.elf.SHT.SYMTAB) or symbols.entry != @sizeOf(layout.Sym) or
            symbols.size % @sizeOf(layout.Sym) != 0 or symbols.link >= table.len or
            table[symbols.link].kind != @backingInt(std.elf.SHT.STRTAB)) return error.InvalidElfSymbolTable;
        return .{ .file = file, .kind = kind, .table = table, .section_names = names, .text = ti, .symtab = si, .symbol_names = try file.payload(table[symbols.link]) };
    }

    pub fn deinit(self: Elf, a: std.mem.Allocator) void {
        a.free(self.table);
    }

    fn symbol(self: Elf, index: usize) !layout.Sym {
        const symbols = self.table[self.symtab];
        if (index >= symbols.size / @sizeOf(layout.Sym)) return error.InvalidElfRelocationSymbol;
        const sym = try self.file.read(layout.Sym, symbols.offset + index * @sizeOf(layout.Sym));
        // SHN_XINDEX and processor-specific definitions cannot be attributed to
        // a section from this table alone. Never treat one as an external symbol.
        if (sym.shndx != std.elf.SHN_ABS and sym.shndx != std.elf.SHN_COMMON and
            (sym.shndx >= std.elf.SHN_LORESERVE or sym.shndx >= self.table.len))
            return error.UnsupportedSymbolSection;
        return sym;
    }

    pub fn function(self: Elf, name: []const u8) !Function {
        const text = self.table[self.text];
        var result: ?Function = null;
        for (0..@intCast(self.table[self.symtab].size / @sizeOf(layout.Sym))) |i| {
            const sym = try self.symbol(i);
            const symbol_name = try contract.string(self.symbol_names, sym.name);
            if (sym.info.type != .FUNC or sym.shndx != self.text or !std.mem.eql(u8, symbol_name, name)) continue;
            if (result != null) return error.AmbiguousFunction;
            if (sym.value < text.address or sym.size == 0) return error.InvalidFunctionSpan;
            const relative = sym.value - text.address;
            if (relative > text.size or sym.size > text.size - relative) return error.InvalidFunctionSpan;
            result = .{ .symbol = symbol_name, .address = sym.value, .size = sym.size, .file_offset = text.offset + relative };
        }
        return result orelse error.MissingFunction;
    }

    /// Exactly one outgoing PLT32 call with its explicit addend; no incoming
    /// references or additional symbol entries in the interior of the body.
    /// The caller owns only the incoming slice; all names and raw code borrow data.
    pub fn record(self: Elf, a: std.mem.Allocator, name: []const u8, callee: []const u8) !Record {
        if (self.kind != .relocatable) return error.ExpectedRelocatableObject;
        const fn_info = try self.function(name);
        const bytes = try self.file.bytes(fn_info.file_offset, fn_info.size);
        const end = fn_info.address + fn_info.size;
        for (0..@intCast(self.table[self.symtab].size / @sizeOf(layout.Sym))) |i| {
            const sym = try self.symbol(i);
            if (sym.shndx == self.text and sym.value > fn_info.address and sym.value < end)
                return error.InteriorSymbol;
        }

        var call_offset: ?usize = null;
        var incoming: std.ArrayList(Incoming) = .empty;
        errdefer incoming.deinit(a);
        for (self.table) |section| {
            if (section.kind == @backingInt(std.elf.SHT.REL) or section.kind == @backingInt(std.elf.SHT.RELR))
                return error.UnsupportedImplicitAddend;
            if (section.kind != @backingInt(std.elf.SHT.RELA)) continue;
            if (section.entry != @sizeOf(layout.Rela) or section.size % @sizeOf(layout.Rela) != 0 or
                section.link != self.symtab or section.info >= self.table.len) return error.InvalidElfRelocationTable;
            const target = self.table[section.info];
            const section_name = try contract.string(self.section_names, target.name);
            for (0..@intCast(section.size / @sizeOf(layout.Rela))) |i| {
                const rel = try self.file.read(layout.Rela, section.offset + i * @sizeOf(layout.Rela));
                const sym = try self.symbol(rel.info.sym);
                const field_size = try relocationSize(rel.info.type);
                if (rel.offset > target.size or field_size > target.size - rel.offset) return error.InvalidRelocationOffset;
                if (section.info == self.text and rel.offset < end and rel.offset + field_size > fn_info.address) {
                    if (rel.offset <= fn_info.address) return error.InvalidOutgoingRelocation;
                    const off: usize = @intCast(rel.offset - fn_info.address);
                    const symbol_name = try contract.string(self.symbol_names, sym.name);
                    try checkCall(bytes, off, callee, symbol_name, rel);
                    if (call_offset != null) return error.MultipleOutgoingCalls;
                    call_offset = off;
                }
                if (sym.shndx == self.text) {
                    // A RIP-relative call or reference uses the address following
                    // its four-byte field. A direct 64-bit reference uses S + A.
                    const bias: i128 = switch (@as(std.elf.R_X86_64, @fromBackingInt(rel.info.type))) {
                        .PC32, .PLT32 => 4,
                        .@"64" => 0,
                        else => return error.UnsupportedTextReference,
                    };
                    const effective = @as(i128, sym.value) + rel.addend + bias;
                    if (effective > fn_info.address and effective < end) return error.InteriorRelocation;
                    if (effective == fn_info.address) try incoming.append(a, .{
                        .section = section_name,
                        .offset = rel.offset,
                        .type = rel.info.type,
                        .symbol = try contract.string(self.symbol_names, sym.name),
                        .addend = rel.addend,
                    });
                }
            }
        }
        return .{
            .function = fn_info,
            .raw = bytes,
            .relocation_offset = call_offset orelse return error.MissingOutgoingCall,
            .incoming = try incoming.toOwnedSlice(a),
        };
    }
};

// These are the encodings present in the checked provider objects. Knowing the
// write width also excludes a field starting before the function and crossing into it.
fn relocationSize(kind: u32) !u64 {
    return switch (@as(std.elf.R_X86_64, @fromBackingInt(kind))) {
        .PLT32, .PC32, .TLSGD => 4,
        .@"64" => 8,
        else => error.UnsupportedRelocationEncoding,
    };
}

fn checkCall(raw: []const u8, off: usize, callee: []const u8, symbol: []const u8, rel: layout.Rela) !void {
    if (rel.info.type != @backingInt(std.elf.R_X86_64.PLT32) or rel.addend != -4 or
        !std.mem.eql(u8, callee, symbol) or off == 0 or off > raw.len or raw.len - off < 4 or
        raw[off - 1] != 0xe8 or std.mem.readInt(u32, raw[off..][0..4], .little) != 0)
        return error.InvalidOutgoingRelocation;
}

test "provider link requires a complete zero direct call field to the named callee" {
    const raw = "\xe8\x00\x00\x00\x00";
    const rel: layout.Rela = .{ .offset = 1, .info = .{ .type = @backingInt(std.elf.R_X86_64.PLT32), .sym = 0 }, .addend = -4 };
    try checkCall(raw, 1, "eq", "eq", rel);
    try std.testing.expectError(error.InvalidOutgoingRelocation, checkCall(raw, 0, "eq", "eq", rel));
    try std.testing.expectError(error.InvalidOutgoingRelocation, checkCall(raw, 2, "eq", "eq", rel));
    try std.testing.expectError(error.InvalidOutgoingRelocation, checkCall(raw, 1, "eq", "other", rel));
    try std.testing.expectError(error.InvalidOutgoingRelocation, checkCall("\xe9\x00\x00\x00\x00", 1, "eq", "eq", rel));
    try std.testing.expectError(error.InvalidOutgoingRelocation, checkCall("\xe8\x01\x00\x00\x00", 1, "eq", "eq", rel));
}

test "provider link checks both sides of a verifier's relocations and symbol bounds" {
    const a = std.testing.allocator;
    var data: [160]u8 = @splat(0);
    const sym = data[32..104];
    const rela = data[104..152];
    var table: [4]contract.Section = std.mem.zeroes([4]contract.Section);
    table[1].name = 1;
    table[1].size = 32;
    table[2].offset = 32;
    table[2].size = sym.len;
    table[3].kind = @backingInt(std.elf.SHT.RELA);
    table[3].offset = 104;
    table[3].size = rela.len;
    table[3].entry = @sizeOf(layout.Rela);
    table[3].info = 1;
    table[3].link = 2;
    const obj: Elf = .{ .kind = .relocatable, .file = .{ .data = &data }, .table = &table, .text = 1, .symtab = 2, .section_names = "\x00.text\x00", .symbol_names = "\x00check\x00eq\x00" };

    // Symbols 1 and 2 describe the verifier at [8,16) and its external callee.
    std.mem.writeInt(u32, sym[24..28], 1, .little);
    sym[28] = @backingInt(std.elf.STT.FUNC);
    std.mem.writeInt(u16, sym[30..32], 1, .little);
    std.mem.writeInt(u64, sym[32..40], 8, .little);
    std.mem.writeInt(u64, sym[40..48], 8, .little);
    std.mem.writeInt(u32, sym[48..52], 7, .little);
    // At 9, the verifier calls eq. At 20, another site calls the verifier.
    data[8] = 0xe8;
    std.mem.writeInt(u64, rela[0..8], 9, .little);
    std.mem.writeInt(u64, rela[8..16], (2 << 32) | @as(u64, @backingInt(std.elf.R_X86_64.PLT32)), .little);
    std.mem.writeInt(i64, rela[16..24], -4, .little);
    std.mem.writeInt(u64, rela[24..32], 20, .little);
    std.mem.writeInt(u64, rela[32..40], (1 << 32) | @as(u64, @backingInt(std.elf.R_X86_64.PLT32)), .little);
    std.mem.writeInt(i64, rela[40..48], -4, .little);
    const good = try obj.record(a, "check", "eq");
    defer a.free(good.incoming);
    try std.testing.expectEqual(@as(usize, 1), good.relocation_offset);
    try std.testing.expectEqual(@as(usize, 1), good.incoming.len);
    try std.testing.expectEqual(@as(u64, 20), good.incoming[0].offset);
    try std.testing.expectEqualStrings("check", good.incoming[0].symbol);
    try std.testing.expectEqualStrings(".text", good.incoming[0].section);

    std.mem.writeInt(i64, rela[40..48], -3, .little);
    try std.testing.expectError(error.InteriorRelocation, obj.record(a, "check", "eq"));
    std.mem.writeInt(i64, rela[40..48], -4, .little);
    std.mem.writeInt(u64, rela[24..32], 6, .little);
    try std.testing.expectError(error.InvalidOutgoingRelocation, obj.record(a, "check", "eq"));
    std.mem.writeInt(u64, rela[24..32], 20, .little);
    std.mem.writeInt(u16, sym[54..56], 1, .little);
    std.mem.writeInt(u64, sym[56..64], 10, .little);
    try std.testing.expectError(error.InteriorSymbol, obj.record(a, "check", "eq"));
    std.mem.writeInt(u16, sym[54..56], 0xffff, .little);
    try std.testing.expectError(error.UnsupportedSymbolSection, obj.record(a, "check", "eq"));
    std.mem.writeInt(u64, sym[40..48], 25, .little);
    try std.testing.expectError(error.InvalidFunctionSpan, obj.function("check"));
}
