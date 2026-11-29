//! Render this emitter's ELF64 object in one GNU assembler symbol scope with
//! the translation unit's module assembly. Machine bytes and RELA addends come
//! from the same encoder as ordinary object output.
const std = @import("std");
const elf = std.elf;
const E = elf.Elf64;
const W = std.Io.Writer;
const prefix = ".Lzllvm_tu_section_";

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
    return a.shndx < b.shndx or (a.shndx == b.shndx and a.value < b.value);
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

pub fn write(a: std.mem.Allocator, object: []const u8, lines: []const []const u8, w: *W, diagnostics: *W) !void {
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
            try w.print(".section {s},\"", .{try sectionName(try nameAt(names, s.name))});
            if (s.flags.shf.ALLOC) try w.writeByte('a');
            if (s.flags.shf.WRITE) try w.writeByte('w');
            if (s.flags.shf.EXECINSTR) try w.writeByte('x');
            if (s.flags.shf.TLS) try w.writeByte('T');
            try w.print("\",@{s}\n", .{if (s.type == .NOBITS) "nobits" else "progbits"});
            if (s.addralign > 1) try w.print(".balign {d}\n", .{s.addralign});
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
                    const name = try nameAt(strtab, v.name);
                    try w.print("{s}:\n.size {s},{d}\n", .{ name, name, v.size });
                    def += 1;
                } else break;
            }
            for (sections) |rs| {
                if (rs.type != .RELA or rs.info != sec_index) continue;
                for (try records(E.Rela, try part(object, rs.offset, rs.size))) |r| {
                    const kind: elf.R_X86_64 = @fromBackingInt(r.info.type);
                    switch (kind) {
                        .@"64", .PC32, .PLT32, .GOTPCREL, .@"32", .@"32S", .TPOFF32, .GOTTPOFF, .TLSGD, .GOTPCRELX, .REX_GOTPCRELX => {},
                        else => return error.UnsupportedGnuAssemblyRelocation,
                    }
                    const target = symbols[r.info.sym];
                    try w.print(".reloc " ++ prefix ++ "{d}+{d},R_X86_64_{s},", .{ sec_index, r.offset, @tagName(kind) });
                    if (target.info.type == .SECTION)
                        try w.print(prefix ++ "{d}", .{target.shndx})
                    else
                        try w.writeAll(try safeName(try nameAt(strtab, target.name)));
                    if (r.addend >= 0) try w.writeByte('+');
                    try w.print("{d}\n", .{r.addend});
                }
            }
        },
        else => return error.UnsupportedGnuAssemblySection,
    };
    if (def != definitions.items.len) return error.UnsupportedGnuAssemblySection;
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
