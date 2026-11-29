//! Render this emitter's ELF64 object in one GNU assembler symbol scope with
//! the translation unit's module assembly. Machine bytes and RELA addends come
//! from the same encoder as ordinary object output.
const std = @import("std");
const elf = std.elf;
const E = elf.Elf64;
const W = std.Io.Writer;
const prefix = ".Lzllvm_tu_section_";
const ir = @import("../ir.zig");
const machine = @import("../codegen/x86_64/machine.zig");
const dwarf_lines = @import("dwarf_lines.zig");

pub const DefinitionSections = struct {
    functions: bool = false,
    data: bool = false,

    fn splits(self: DefinitionSections, section: E.Shdr) bool {
        if (!section.flags.shf.ALLOC) return false;
        return if (section.flags.shf.EXECINSTR) self.functions else self.data;
    }
};

fn part(bytes: []const u8, off: usize, len: usize) ![]const u8 {
    if (off > bytes.len or len > bytes.len - off) return error.InvalidGeneratedObject;
    return bytes[off..][0..len];
}

fn records(comptime T: type, bytes: []const u8) ![]align(1) const T {
    if (bytes.len % @sizeOf(T) != 0) return error.InvalidGeneratedObject;
    return std.mem.bytesAsSlice(T, bytes);
}

fn nameAt(strtab: []const u8, off: usize) ![]const u8 {
    if (off >= strtab.len) return error.InvalidGeneratedObject;
    const tail = strtab[off..];
    return tail[0 .. std.mem.indexOfScalar(u8, tail, 0) orelse return error.InvalidGeneratedObject];
}

fn safeName(name: []const u8) ![]const u8 {
    if (name.len == 0 or std.ascii.isDigit(name[0]) or std.mem.startsWith(u8, name, prefix)) return error.UnsupportedGnuAssemblySymbol;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.' and ch != '$') return error.UnsupportedGnuAssemblySymbol;
    return name;
}

fn sectionName(name: []const u8) ![]const u8 {
    if (name.len == 0) return error.UnsupportedGnuAssemblySection;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.' and ch != '-')
        return error.UnsupportedGnuAssemblySection;
    return name;
}

fn less(_: void, a: E.Sym, b: E.Sym) bool {
    if (a.shndx != b.shndx) return a.shndx < b.shndx;
    if (a.value != b.value) return a.value < b.value;
    return a.size < b.size;
}

fn binding(w: *W, sym: E.Sym, name: []const u8) !void {
    const bind = switch (sym.info.bind) {
        .LOCAL => ".local",
        .WEAK => ".weak",
        // Leave an unresolved C reference free to bind to a local asm
        // definition. GAS will make a genuinely external reference global.
        .GLOBAL => if (sym.shndx == elf.SHN_UNDEF) "" else ".globl",
        else => return error.UnsupportedGnuAssemblySymbol,
    };
    if (bind.len != 0) try w.print("{s} {s}\n", .{ bind, name });
    if (sym.other.unused != 0) return error.UnsupportedGnuAssemblySymbol;
    const visibility = switch (sym.other.visibility) {
        .DEFAULT => "",
        .HIDDEN => ".hidden",
        .PROTECTED => ".protected",
        .INTERNAL => ".internal",
    };
    if (visibility.len != 0) try w.print("{s} {s}\n", .{ visibility, name });
    const kind = switch (sym.info.type) {
        .NOTYPE => "",
        .OBJECT => "object",
        .FUNC => "function",
        .TLS => "tls_object",
        else => return error.UnsupportedGnuAssemblySymbol,
    };
    if (kind.len != 0) try w.print(".type {s},@{s}\n", .{ name, kind });
}

fn payload(w: *W, data: []const u8) !void {
    var start: usize = 0;
    while (start < data.len) {
        const count = @min(20, data.len - start);
        try w.writeAll(".byte ");
        for (data[start..][0..count], 0..) |byte, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{d}", .{byte});
        }
        try w.writeByte('\n');
        start += count;
    }
}

/// Module assembly shares the SDK's C dependency cache. Restrict assembler
/// directives to forms independent of additional files, macros or conditionals.
/// Instructions, labels and operands are checked by GNU as itself.
fn statement(text: []const u8) !void {
    var s = std.mem.trim(u8, text, " \t\r");
    while (s.len != 0) {
        const end = std.mem.indexOfAny(u8, s, " \t:\r") orelse s.len;
        if (end == 0) return error.UnsupportedFileAssemblyDirective;
        for (s[0..end]) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.' and ch != '$')
            return error.UnsupportedFileAssemblyDirective;
        const rest = std.mem.trimStart(u8, s[end..], " \t\r");
        if (rest.len != 0 and rest[0] == ':') {
            s = std.mem.trimStart(u8, rest[1..], " \t\r");
            continue;
        }
        const op = s[0..end];
        if (op[0] != '.') return;
        for ([_][]const u8{ ".text", ".data", ".bss", ".section", ".pushsection", ".popsection", ".previous", ".subsection", ".globl", ".global", ".local", ".weak", ".hidden", ".protected", ".internal", ".type", ".size", ".set", ".equ", ".equiv", ".align", ".balign", ".p2align", ".zero", ".space", ".fill", ".byte", ".short", ".word", ".long", ".int", ".quad", ".ascii", ".asciz", ".string" }) |allowed|
            if (std.mem.eql(u8, op, allowed)) return;
        return error.UnsupportedFileAssemblyDirective;
    }
}

fn validate(text: []const u8) !void {
    if (std.mem.indexOf(u8, text, prefix) != null or std.mem.indexOf(u8, text, "/*") != null)
        return error.UnsupportedFileAssemblyDirective;
    for (text) |ch| if (ch < 32 and ch != '\t') return error.UnsupportedFileAssemblyDirective;
    var quoted = false;
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) switch (text[i]) {
        0, '\n', '\r' => return error.UnsupportedFileAssemblyDirective,
        '"' => quoted = !quoted,
        '\\' => {
            if (!quoted or i + 1 == text.len) return error.UnsupportedFileAssemblyDirective;
            i += 1;
        },
        ';' => if (!quoted) {
            try statement(text[start..i]);
            start = i + 1;
        },
        '#' => if (!quoted) {
            try statement(text[start..i]);
            return;
        },
        else => {},
    };
    if (quoted) return error.UnsupportedFileAssemblyDirective;
    try statement(text[start..]);
}

fn moduleAssembly(a: std.mem.Allocator, lines: []const []const u8, w: *W, diagnostics: *W) !void {
    const head = "module asm \"";
    var decoded: std.ArrayList(u8) = .empty;
    defer decoded.deinit(a);
    for (lines) |line| {
        if (!std.mem.startsWith(u8, line, head) or !std.mem.endsWith(u8, line, "\"") or line.len <= head.len) return error.InvalidModuleAssembly;
        const str = line[head.len .. line.len - 1];
        decoded.clearRetainingCapacity();
        var i: usize = 0;
        while (i < str.len) : (i += 1) {
            var ch = str[i];
            if (ch == '\\') {
                if (str.len - i < 3) return error.InvalidModuleAssembly;
                ch = std.fmt.parseInt(u8, str[i + 1 ..][0..2], 16) catch return error.InvalidModuleAssembly;
                i += 2;
            } else if (ch == '"') return error.InvalidModuleAssembly;
            try decoded.append(a, ch);
        }
        var rows = std.mem.splitScalar(u8, decoded.items, '\n');
        while (rows.next()) |row| {
            validate(row) catch |err| {
                try diagnostics.print("unsupported GNU file-scope assembly: {s}\n", .{row});
                try diagnostics.flush();
                return err;
            };
            try w.print("{s}\n", .{row});
        }
    }
}

fn sectionDirective(w: *W, name: []const u8, suffix: []const u8, s: E.Shdr, nobits: bool) !void {
    try w.print(".section {s}{s},\"", .{ name, suffix });
    if (s.flags.shf.ALLOC) try w.writeByte('a');
    if (s.flags.shf.WRITE) try w.writeByte('w');
    if (s.flags.shf.EXECINSTR) try w.writeByte('x');
    if (s.flags.shf.TLS) try w.writeByte('T');
    try w.print("\",@{s}\n", .{if (nobits) "nobits" else "progbits"});
    if (s.addralign > 1) try w.print(".balign {d}\n", .{s.addralign});
}

const Relocations = struct {
    symbols: []align(1) const E.Sym,
    strtab: []const u8,

    fn write(self: Relocations, w: *W, r: E.Rela, anchor: []const u8, start: u64) !void {
        const kind: elf.R_X86_64 = @fromBackingInt(r.info.type);
        switch (kind) {
            .@"64", .PC32, .PLT32, .GOTPCREL, .@"32", .@"32S", .TPOFF32, .GOTTPOFF, .TLSGD, .GOTPCRELX, .REX_GOTPCRELX => {},
            else => return error.UnsupportedGnuAssemblyRelocation,
        }
        const target = self.symbols[r.info.sym];
        try w.print(".reloc {s}+{d},R_X86_64_{s},", .{ anchor, r.offset - start, @tagName(kind) });
        if (target.info.type == .SECTION)
            try w.print(prefix ++ "{d}", .{target.shndx})
        else
            try w.writeAll(try safeName(try nameAt(self.strtab, target.name)));
        if (r.addend >= 0) try w.writeByte('+');
        try w.print("{d}\n", .{r.addend});
    }
};

fn decodedName(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var decoded: std.ArrayList(u8) = .empty;
    try @import("symbol_names.zig").append(a, &decoded, raw);
    return safeName(decoded.items);
}

fn relocationLess(_: void, left: E.Rela, right: E.Rela) bool {
    return left.offset < right.offset;
}

const Globals = std.StringHashMapUnmanaged(ir.Global);

fn splitSection(a: std.mem.Allocator, w: *W, object: []const u8, section: E.Shdr, name: []const u8, defs: []const E.Sym, relocs: []const E.Rela, refs: Relocations, globals: *const Globals) !void {
    const bytes = if (section.type == .NOBITS) &.{} else try part(object, section.offset, section.size);
    var pos: u64 = 0;
    var next_reloc: usize = 0;
    for (defs) |sym| {
        if (sym.value < pos or sym.value > section.size or sym.size > section.size - sym.value) return error.InvalidDefinitionExtent;
        if (bytes.len != 0 and !std.mem.allEqual(u8, bytes[pos..sym.value], 0)) return error.UnownedSectionData;
        pos = sym.value + sym.size;
        const data = if (bytes.len != 0) bytes[sym.value..pos] else &.{};
        const first = next_reloc;
        while (next_reloc < relocs.len and relocs[next_reloc].offset < pos) : (next_reloc += 1) {
            if (relocs[next_reloc].offset < sym.value) return error.UnownedSectionRelocation;
        }
        const symbol = try safeName(try nameAt(refs.strtab, sym.name));
        var shdr = section;
        var section_name = name;
        var explicit = false;
        if (globals.get(symbol)) |global| {
            const properties = try @import("../codegen/x86_64/symbol_address.zig").globalProperties(global);
            explicit = properties.explicit_section;
            if (properties.alignment) |alignment| shdr.addralign = alignment;
            if (!explicit and !properties.tls and global.kind == .constant) {
                if (first == next_reloc) {
                    section_name = ".rodata";
                    shdr.flags.shf.WRITE = false;
                } else {
                    section_name = ".data.rel.ro";
                    shdr.flags.shf.WRITE = true;
                }
            }
        }
        const nobits = section.type == .NOBITS or
            (!explicit and shdr.flags.shf.WRITE and first == next_reloc and std.mem.allEqual(u8, data, 0));
        if (nobits and std.mem.eql(u8, section_name, ".data")) section_name = ".bss";
        if (nobits and std.mem.eql(u8, section_name, ".tdata")) section_name = ".tbss";
        const suffix = if (explicit) "" else try std.fmt.allocPrint(a, ".{s}", .{symbol});
        const anchor = try std.fmt.allocPrint(a, prefix ++ "def_{s}", .{symbol});
        try sectionDirective(w, section_name, suffix, shdr, nobits);
        try w.print("{s}:\n{s}:\n.size {s},{d}\n", .{ anchor, symbol, symbol, sym.size });
        if (nobits) {
            if (sym.size != 0) try w.print(".zero {d}\n", .{sym.size});
        } else try payload(w, data);
        for (relocs[first..next_reloc]) |r| try refs.write(w, r, anchor, sym.value);
        if (sym.info.type == .FUNC) try w.print(prefix ++ "end_{s}:\n", .{symbol});
    }
    if (next_reloc != relocs.len) return error.UnownedSectionRelocation;
    if (bytes.len != 0 and !std.mem.allEqual(u8, bytes[pos..], 0)) return error.UnownedSectionData;
}

pub fn write(a: std.mem.Allocator, object: []const u8, lines: []const []const u8, options: DefinitionSections, aliases: []const ir.GlobalAlias, globals: []const ir.Global, w: *W, diagnostics: *W) !void {
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var data_by_name: Globals = .empty;
    if (options.data) for (globals) |global| {
        var decoded: std.ArrayList(u8) = .empty;
        try @import("symbol_names.zig").append(arena, &decoded, global.name);
        try data_by_name.put(arena, decoded.items, global);
    };
    var alias_targets: std.StringHashMapUnmanaged([]const u8) = .empty;
    if (options.functions or options.data) for (aliases) |alias| {
        try alias_targets.put(arena, try decodedName(arena, alias.name), try decodedName(arena, alias.target));
    };
    const h = std.mem.bytesToValue(E.Ehdr, (try part(object, 0, @sizeOf(E.Ehdr)))[0..@sizeOf(E.Ehdr)]);
    if (h.type != .REL or h.machine != .X86_64 or h.shentsize != @sizeOf(E.Shdr)) return error.InvalidGeneratedObject;
    const sections = try records(E.Shdr, try part(object, h.shoff, @as(usize, h.shnum) * h.shentsize));
    const section_names = sections[h.shstrndx];
    const names = try part(object, section_names.offset, section_names.size);
    const symtab = for (sections) |s| {
        if (s.type == .SYMTAB) break s;
    } else return error.InvalidGeneratedObject;
    const strhdr = sections[symtab.link];
    const strtab = try part(object, strhdr.offset, strhdr.size);
    const symbols = try records(E.Sym, try part(object, symtab.offset, symtab.size));
    var definitions: std.ArrayList(E.Sym) = .empty;
    defer definitions.deinit(a);
    try moduleAssembly(a, lines, w, diagnostics);
    for (symbols[1..]) |sym| {
        if (sym.info.type == .SECTION) continue;
        const name = try safeName(try nameAt(strtab, sym.name));
        try binding(w, sym, name);
        if (sym.shndx != elf.SHN_UNDEF) {
            if (sym.shndx >= sections.len) return error.UnsupportedGnuAssemblySymbol;
            if (options.splits(sections[sym.shndx])) {
                if (alias_targets.get(name)) |target| {
                    try w.print(".set {s},{s}\n.size {s},{d}\n", .{ name, target, name, sym.size });
                    continue;
                }
            }
            try definitions.append(a, sym);
        }
    }
    std.mem.sort(E.Sym, definitions.items, {}, less);
    var def: usize = 0;
    for (sections, 0..) |s, sec_index| switch (s.type) {
        .NULL, .STRTAB, .SYMTAB, .RELA => {},
        .PROGBITS, .NOBITS => {
            const flags: u64 = @bitCast(s.flags);
            if (flags & ~@as(u64, elf.SHF_WRITE | elf.SHF_ALLOC | elf.SHF_EXECINSTR | elf.SHF_TLS) != 0 or s.entsize != 0) return error.UnsupportedGnuAssemblySection;
            const name = try sectionName(try nameAt(names, s.name));
            var relocs: std.ArrayList(E.Rela) = .empty;
            for (sections) |rs| {
                if (rs.type != .RELA or rs.info != sec_index) continue;
                for (try records(E.Rela, try part(object, rs.offset, rs.size))) |r| try relocs.append(arena, r);
            }
            const refs: Relocations = .{ .symbols = symbols, .strtab = strtab };
            if (options.splits(s) and def < definitions.items.len and definitions.items[def].shndx == sec_index) {
                const first = def;
                while (def < definitions.items.len and definitions.items[def].shndx == sec_index) def += 1;
                std.mem.sort(E.Rela, relocs.items, {}, relocationLess);
                try splitSection(arena, w, object, s, name, definitions.items[first..def], relocs.items, refs, &data_by_name);
                continue;
            }
            try sectionDirective(w, name, "", s, s.type == .NOBITS);
            try w.print(prefix ++ "{d}:\n", .{sec_index});
            var offset: usize = 0;
            while (true) {
                const sym: ?E.Sym = if (def < definitions.items.len and definitions.items[def].shndx == sec_index) definitions.items[def] else null;
                const end = if (sym) |v| v.value else s.size;
                if (end > s.size or end < offset) return error.InvalidGeneratedObject;
                if (s.type == .NOBITS) {
                    if (end != offset) try w.print(".zero {d}\n", .{end - offset});
                } else try payload(w, try part(object, s.offset + offset, end - offset));
                offset = end;
                if (sym) |v| {
                    const symbol_name = try nameAt(strtab, v.name);
                    try w.print("{s}:\n.size {s},{d}\n", .{ symbol_name, symbol_name, v.size });
                    def += 1;
                } else break;
            }
            const anchor = try std.fmt.allocPrint(arena, prefix ++ "{d}", .{sec_index});
            for (relocs.items) |r| try refs.write(w, r, anchor, 0);
        },
        else => return error.UnsupportedGnuAssemblySection,
    };
    if (def != definitions.items.len) return error.UnsupportedGnuAssemblySection;
}

/// The CU's address range can become discontiguous when the linker collects
/// or reorders text sections. Anchor every subprogram, line sequence and
/// ranges entry to the section that contains its actual machine code.
pub fn writeSplitDebug(a: std.mem.Allocator, metadata: []const []const u8, functions: []const machine.MachineFunction, w: *W) !void {
    var pool = std.heap.ArenaAllocator.init(a);
    defer pool.deinit();
    const arena = pool.allocator();
    const dw = try dwarf_lines.buildDiscontiguous(arena, metadata, functions);
    const names = try arena.alloc([]const u8, functions.len);
    try w.writeAll(".section .debug_ranges,\"\",@progbits\n" ++ prefix ++ "ranges:\n");
    for (functions, names) |function, *name| {
        name.* = try decodedName(arena, function.name);
        // A base-selection entry lets the linker discard any individual
        // function without turning its range into an early list terminator.
        try w.print(".quad -1," ++ prefix ++ "def_{s}\n.quad 0," ++ prefix ++ "end_{s}-" ++ prefix ++ "def_{s}\n", .{ name.*, name.*, name.* });
    }
    try w.writeAll(".quad 0,0\n");
    try w.writeAll(".section .debug_abbrev,\"\",@progbits\n" ++ prefix ++ "abbrev:\n");
    try payload(w, dw.abbrev);
    for ([_][]const u8{ "info", "line" }, [_][]const u8{ dw.info, dw.line }, [_][]const u8{ dw.rela_info, dw.rela_line }) |name, data, relocations| {
        try w.print(".section .debug_{s},\"\",@progbits\n" ++ prefix ++ "{s}:\n", .{ name, name });
        try payload(w, data);
        for (try records(E.Rela, relocations)) |r| {
            const target: dwarf_lines.SectionSymbol = @fromBackingInt(@intCast(r.info.sym));
            const kind = if (target == .text) "64" else "32";
            try w.print(".reloc " ++ prefix ++ "{s}+{d},R_X86_64_{s}," ++ prefix, .{ name, r.offset, kind });
            if (target == .text) {
                try w.print("def_{s}\n", .{names[@intCast(r.addend)]});
            } else try w.print("{s}\n", .{@tagName(target)});
        }
    }
}

test "file-scope assembly keeps quoted punctuation and checks directives after labels and semicolons" {
    try validate("1: local: addl $1, %eax; jne 1b # internal loop");
    try validate(".asciz \"semi; hash# and escaped \\\"quote\\\"\"");
    try validate(".weak name; .hidden name");
    try validate(".pushsection .data.extra,\"aw\",@progbits");
    for ([_][]const u8{
        ".incbin \"untracked.bin\"",
        "label: .include \"untracked.s\"",
        "nop ; 1: .include \"untracked.s\"",
        "\"spaced label\": .incbin \"data\"",
        ".macro inject",
        ".end",
        "jmp .Lzllvm_tu_section_1",
    }) |s| try std.testing.expectError(error.UnsupportedFileAssemblyDirective, validate(s));
}
