//! DWARF32 v4 source line tables for x86-64 ELF relocatable objects.
//! Section-relative addresses are resolved by the linker, including when
//! several independently compiled objects contribute to one debug section.
const std = @import("std");
const D = std.dwarf;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const machine = @import("../codegen/x86_64/machine.zig");
const encoding = @import("encoding.zig");
const syntax = @import("../ir/parser_syntax.zig");
const verifier = @import("../ir/verifier.zig");

pub const Payloads = struct {
    abbrev: []const u8,
    info: []const u8,
    line: []const u8,
    rela_info: []const u8,
    rela_line: []const u8,
};

// ELF places these local section symbols in this order after the null symbol.
pub const SectionSymbol = enum(u32) { text = 1, abbrev = 2, line = 3, ranges = 4 };

const File = struct { name: []const u8, directory: []const u8 };
const Location = struct { file: usize, line: u32, column: u32 };
const Index = struct {
    arena: Allocator,
    nodes: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    files: std.AutoArrayHashMapUnmanaged(u32, File) = .empty,
    unit: u32,
    main_file: u32,
    language: u16,

    fn init(a: Allocator, records: []const []const u8) !Index {
        var index: Index = .{ .arena = a, .unit = undefined, .main_file = undefined, .language = undefined };
        var unit: ?u32 = null;
        for (records) |record| {
            if (verifier.parseNumberedMetadata(record)) |node| {
                const entry = try index.nodes.getOrPut(a, node.id);
                if (entry.found_existing) return error.DuplicateMetadataId;
                entry.value_ptr.* = node.body;
                continue;
            }
            const eq = std.mem.indexOfScalar(u8, record, '=') orelse continue;
            if (!std.mem.eql(u8, trim(record[0..eq]), "!llvm.dbg.cu")) continue;
            if (unit != null) return error.UnsupportedDebugCompileUnits;
            const root = trim(record[eq + 1 ..]);
            if (!std.mem.startsWith(u8, root, "!{") or !std.mem.endsWith(u8, root, "}")) return error.InvalidDebugMetadata;
            unit = ref(trim(root[2 .. root.len - 1])) catch return error.UnsupportedDebugCompileUnits;
        }
        index.unit = unit orelse return error.MissingDebugCompileUnit;
        const cu = try index.fields(index.unit, "DICompileUnit");
        index.main_file = try ref(try required(cu, "file"));
        const lang = try required(cu, "language");
        index.language = inline for (.{ "C", "C89", "C99", "C11", "C17" }) |name| {
            if (std.mem.eql(u8, lang, "DW_LANG_" ++ name)) break @field(D.LANG, name);
        } else return error.UnsupportedDebugLanguage;
        _ = try index.registerFile(index.main_file);
        for (records) |record| {
            const node = verifier.parseNumberedMetadata(record) orelse continue;
            if (nodeFields(node.body, "DIFile") != null) _ = try index.registerFile(node.id);
        }
        return index;
    }

    fn fields(self: *const Index, id: u32, kind: []const u8) ![]const u8 {
        return nodeFields(self.nodes.get(id) orelse return error.UnknownMetadata, kind) orelse error.InvalidDebugMetadata;
    }

    fn registerFile(self: *Index, id: u32) !usize {
        if (self.files.getIndex(id)) |i| return i + 1;
        const fields_text = try self.fields(id, "DIFile");
        const name = try string(self.arena, try required(fields_text, "filename"));
        const dir = try string(self.arena, try required(fields_text, "directory"));
        if (name.len == 0) return error.InvalidDebugFilename;
        try self.files.put(self.arena, id, .{ .name = name, .directory = dir });
        return self.files.count();
    }

    fn location(self: *Index, id: u32, subprogram: u32) !Location {
        const loc = try self.fields(id, "DILocation");
        if (field(loc, "inlinedAt") != null) return error.UnsupportedInlinedDebugLocation;
        var scope = try ref(try required(loc, "scope"));
        var file: ?u32 = null;
        var remaining = self.nodes.count();
        while (scope != subprogram) {
            if (remaining == 0) return error.InvalidDebugScope;
            remaining -= 1;
            const body = self.nodes.get(scope) orelse return error.UnknownMetadata;
            const fields_text = nodeFields(body, "DILexicalBlock") orelse nodeFields(body, "DILexicalBlockFile") orelse return error.InvalidDebugScope;
            if (file == null) if (field(fields_text, "file")) |val| {
                file = try ref(val);
            };
            scope = try ref(try required(fields_text, "scope"));
        }
        const di_file = file orelse try ref(try required(try self.fields(scope, "DISubprogram"), "file"));
        return .{
            .file = (self.files.getIndex(di_file) orelse return error.InvalidDebugFilename) + 1,
            .line = try number(try required(loc, "line")),
            .column = try number(field(loc, "column") orelse "0"),
        };
    }
};

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t");
}

fn nodeFields(raw: []const u8, kind: []const u8) ?[]const u8 {
    var text = trim(raw);
    if (std.mem.startsWith(u8, text, "distinct ")) text = trim(text["distinct ".len..]);
    if (text.len < kind.len + 3 or text[0] != '!' or !std.mem.eql(u8, text[1..][0..kind.len], kind) or
        text[kind.len + 1] != '(' or text[text.len - 1] != ')') return null;
    return text[kind.len + 2 .. text.len - 1];
}

fn field(fields_text: []const u8, key: []const u8) ?[]const u8 {
    var rest = fields_text;
    while (rest.len != 0) {
        const end = syntax.findTopLevelComma(rest) orelse rest.len;
        const pair = rest[0..end];
        const colon = std.mem.indexOfScalar(u8, pair, ':') orelse return null;
        if (std.mem.eql(u8, trim(pair[0..colon]), key)) return trim(pair[colon + 1 ..]);
        if (end == rest.len) break;
        rest = rest[end + 1 ..];
    }
    return null;
}

fn required(fields_text: []const u8, key: []const u8) ![]const u8 {
    return field(fields_text, key) orelse error.InvalidDebugMetadata;
}

fn number(text: []const u8) !u32 {
    return std.fmt.parseUnsigned(u32, text, 10) catch error.InvalidDebugMetadata;
}

fn ref(text: []const u8) !u32 {
    if (text.len < 2 or text[0] != '!') return error.InvalidDebugMetadata;
    return number(text[1..]);
}

fn string(arena: Allocator, text: []const u8) ![]const u8 {
    if (std.mem.eql(u8, text, "\"\"")) return "";
    if (text.len < 2 or text[0] != '"' or text[text.len - 1] != '"') return error.InvalidDebugMetadata;
    var bytes: std.ArrayList(u8) = .empty;
    try @import("symbol_names.zig").append(arena, &bytes, text);
    return bytes.items;
}

const cu_header = [_]u8{
    1,             D.TAG.compile_unit, 1,              D.AT.name,         D.FORM.string, D.AT.comp_dir, D.FORM.string,
    D.AT.language, D.FORM.data2,       D.AT.stmt_list, D.FORM.sec_offset,
};
const cu_children = [_]u8{
    0,                0,              2,
    D.TAG.subprogram, 0,              D.AT.name,
    D.FORM.string,    D.AT.decl_file, D.FORM.udata,
    D.AT.decl_line,   D.FORM.udata,   D.AT.low_pc,
    D.FORM.addr,      D.AT.high_pc,   D.FORM.data8,
    0,                0,              0,
};
const abbrev_bytes = cu_header ++ [_]u8{ D.AT.low_pc, D.FORM.addr, D.AT.high_pc, D.FORM.data8 } ++ cu_children;
const split_abbrev_bytes = cu_header ++ [_]u8{ D.AT.ranges, D.FORM.sec_offset } ++ cu_children;

fn relocation(writer: *Writer, offset: usize, symbol: SectionSymbol, addend: u64) !void {
    const kind: u32 = if (symbol == .text) 1 else 10; // R_X86_64_64 or R_X86_64_32
    try writer.writeInt(u64, offset, .little);
    try writer.writeInt(u64, @as(u64, @backingInt(symbol)) << 32 | kind, .little);
    try writer.writeInt(u64, addend, .little);
}

fn cstring(writer: *Writer, text: []const u8) !void {
    try writer.writeAll(text);
    try writer.writeByte(0);
}

fn lengthField(bytes: []u8, offset: usize) !void {
    const len = std.math.cast(u32, bytes.len - (offset + 4)) orelse return error.DebugUnitTooLarge;
    if (len >= 0xfffffff0) return error.DebugUnitTooLarge;
    std.mem.writeInt(u32, bytes[offset..][0..4], len, .little);
}

fn lineHeader(arena: Allocator, index: Index, writer: *Writer.Allocating) !void {
    const w = &writer.writer;
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u16, 4, .little);
    const header_length = w.end;
    try w.writeInt(u32, 0, .little);
    // Unit minimum instruction length and maximum ops, default is_stmt,
    // line_base/line_range, opcode_base, then the twelve standard operand counts.
    try w.writeAll(&.{ 1, 1, 1, 0, 1, 13, 0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1 });
    try w.writeByte(0); // No include directory entries. Paths are relative to comp_dir or absolute.
    const comp_dir = index.files.get(index.main_file).?.directory;
    for (index.files.values()) |file| {
        const name = if (std.fs.path.isAbsolute(file.name) or file.directory.len == 0 or std.mem.eql(u8, file.directory, comp_dir))
            file.name
        else
            try std.fs.path.join(arena, &.{ file.directory, file.name });
        try cstring(w, name);
        try w.writeAll(&.{ 0, 0, 0 }); // comp_dir, unknown mtime and size
    }
    try w.writeByte(0);
    try lengthField(writer.written(), header_length);
}

const State = struct {
    pc: u64 = 0,
    location: Location = .{ .file = 1, .line = 1, .column = 0 },

    fn row(self: *State, w: *Writer, pc: u64, loc: Location) !void {
        try self.advance(w, pc);
        if (self.location.file != loc.file) {
            try w.writeByte(D.LNS.set_file);
            try w.writeUleb128(loc.file);
        }
        if (self.location.column != loc.column) {
            try w.writeByte(D.LNS.set_column);
            try w.writeUleb128(loc.column);
        }
        if (self.location.line != loc.line) {
            try w.writeByte(D.LNS.advance_line);
            try w.writeSleb128(@as(i64, loc.line) - self.location.line);
        }
        try w.writeByte(D.LNS.copy);
        self.location = loc;
    }

    fn advance(self: *State, w: *Writer, pc: u64) !void {
        if (self.pc != pc) {
            try w.writeByte(D.LNS.advance_pc);
            try w.writeUleb128(pc - self.pc);
            self.pc = pc;
        }
    }
};

pub fn build(arena: Allocator, records: []const []const u8, functions: []const machine.MachineFunction, offsets: []const u64, text_len: u64) !Payloads {
    return buildUnit(arena, records, functions, offsets, text_len);
}

/// In a split unit the text relocation addend identifies a function by index.
/// The assembler writer resolves it against that function's local start label.
pub fn buildDiscontiguous(arena: Allocator, records: []const []const u8, functions: []const machine.MachineFunction) !Payloads {
    return buildUnit(arena, records, functions, null, 0);
}

fn buildUnit(arena: Allocator, records: []const []const u8, functions: []const machine.MachineFunction, offsets: ?[]const u64, text_len: u64) !Payloads {
    var index = try Index.init(arena, records);
    const main_file = index.files.get(index.main_file).?;
    var info: Writer.Allocating = .init(arena);
    var line: Writer.Allocating = .init(arena);
    var rela_info: Writer.Allocating = .init(arena);
    var rela_line: Writer.Allocating = .init(arena);
    try lineHeader(arena, index, &line);
    const iw = &info.writer;
    const lw = &line.writer;
    try iw.writeInt(u32, 0, .little);
    try iw.writeInt(u16, 4, .little);
    try relocation(&rela_info.writer, iw.end, .abbrev, 0);
    try iw.writeInt(u32, 0, .little);
    try iw.writeAll(&.{ 8, 1 }); // Address size, CU abbreviation.
    try cstring(iw, main_file.name);
    try cstring(iw, main_file.directory);
    try iw.writeInt(u16, index.language, .little);
    try relocation(&rela_info.writer, iw.end, .line, 0);
    try iw.writeInt(u32, 0, .little);
    if (offsets != null) {
        try relocation(&rela_info.writer, iw.end, .text, 0);
        try iw.writeInt(u64, 0, .little);
        try iw.writeInt(u64, text_len, .little);
    } else {
        try relocation(&rela_info.writer, iw.end, .ranges, 0);
        try iw.writeInt(u32, 0, .little);
    }
    for (functions, 0..) |func, index_in_unit| {
        const offset = if (offsets) |values| values[index_in_unit] else index_in_unit;
        const subprogram = func.source_map.subprogram orelse return error.MissingDebugSubprogram;
        for (func.source_map.rows.items) |row| {
            if (row.location != null) break;
        } else return error.UnmappedDebugFunction;
        const sp = try index.fields(subprogram, "DISubprogram");
        if (field(sp, "unit")) |unit| if (try ref(unit) != index.unit) return error.InvalidDebugScope;
        const di_file = try ref(try required(sp, "file"));
        const decl: Location = .{
            .file = (index.files.getIndex(di_file) orelse return error.InvalidDebugFilename) + 1,
            .line = try number(field(sp, "line") orelse "0"),
            .column = 0,
        };
        try iw.writeByte(2);
        try cstring(iw, try string(arena, try required(sp, "name")));
        try iw.writeUleb128(decl.file);
        try iw.writeUleb128(decl.line);
        try relocation(&rela_info.writer, iw.end, .text, offset);
        try iw.writeInt(u64, 0, .little);
        try lw.writeAll(&.{ 0, 9, D.LNE.set_address });
        try relocation(&rela_line.writer, lw.end, .text, offset);
        try lw.writeInt(u64, 0, .little);
        var state: State = .{};
        var machine_index: usize = 0;
        var pc: u64 = 0;
        for (func.source_map.rows.items, 0..) |row, i| {
            if (row.instruction_index < machine_index or row.instruction_index >= func.instructions.items.len) return error.InvalidDebugInstruction;
            for (func.instructions.items[machine_index..row.instruction_index]) |inst| pc += encoding.instructionSize(inst);
            machine_index = row.instruction_index;
            if (i == 0 and pc != 0) try state.row(lw, 0, decl);
            const loc = if (row.location) |id| try index.location(id, subprogram) else Location{ .file = decl.file, .line = 0, .column = 0 };
            try state.row(lw, pc, loc);
        }
        for (func.instructions.items[machine_index..]) |inst| pc += encoding.instructionSize(inst);
        try iw.writeInt(u64, pc, .little);
        try state.advance(lw, pc);
        try lw.writeAll(&.{ 0, 1, D.LNE.end_sequence });
    }
    try iw.writeByte(0); // End of CU children.
    try lengthField(info.written(), 0);
    try lengthField(line.written(), 0);
    // For discontiguous code the CU describes a range list, and each
    // subprogram and line program still describes exactly one function.
    const abbrev: []const u8 = if (offsets != null) &abbrev_bytes else &split_abbrev_bytes;
    return .{ .abbrev = abbrev, .info = info.written(), .line = line.written(), .rela_info = rela_info.written(), .rela_line = rela_line.written() };
}

test "DWARF4 resolves selected x86 instructions to their original C statement and return" {
    const ir = @import("../ir.zig");
    const backend = @import("../codegen/x86_64.zig");
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, @embedFile("../testdata/sdk_c/debug-lines.ll"));
    defer module.deinit();
    try module.verify();
    const ctx: backend.ReadOnlyModuleContext = .{
        .globals = &.{},
        .named_types = &.{},
        .target_datalayout = null,
        .functions = module.functions.items,
        .debug_metadata = module.metadata.items,
    };
    var function = try backend.lowerFunctionWithOptions(a, module.target_triple.?, module.functions.items[0], .{
        .generic_cfg_selector = true,
        .module_context = &ctx,
    });
    defer function.deinit(a);
    var extent: u64 = 0;
    for (function.instructions.items) |inst| extent += encoding.instructionSize(inst);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dw = try build(arena.allocator(), module.metadata.items, &.{function}, &.{0}, extent);
    var dwarf: std.debug.Dwarf = .{};
    defer dwarf.deinit(a);
    dwarf.sections[@backingInt(std.debug.Dwarf.Section.Id.debug_info)] = .{ .data = dw.info, .owned = false };
    dwarf.sections[@backingInt(std.debug.Dwarf.Section.Id.debug_line)] = .{ .data = dw.line, .owned = false };
    dwarf.sections[@backingInt(std.debug.Dwarf.Section.Id.debug_abbrev)] = .{ .data = dw.abbrev, .owned = false };
    try dwarf.open(a, .little);
    var seen = [_]bool{ false, false, false };
    var previous_line: u64 = 0;
    for (0..extent) |pc| {
        const cu = try dwarf.findCompileUnit(.little, pc);
        const loc = try dwarf.getLineNumberInfo(a, arena.allocator(), .little, cu, pc);
        try std.testing.expectEqualStrings("/src/math.c", loc.file_name);
        try std.testing.expect(loc.line >= previous_line);
        previous_line = loc.line;
        if (loc.line >= 4 and loc.line <= 6) {
            seen[loc.line - 4] = true;
            try std.testing.expectEqual(@as(u32, if (loc.line == 6) 3 else 9), loc.column);
        }
    }
    try std.testing.expectEqual([_]bool{ true, true, true }, seen);
    try std.testing.expectEqual(6, previous_line);
    try std.testing.expectError(error.MissingDebugInfo, dwarf.findCompileUnit(.little, extent));
}

test "DWARF4 follows lexical files and diagnoses crossed, cyclic and inlined scopes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var index = try Index.init(arena.allocator(), &.{
        "!llvm.dbg.cu = !{!0}",
        "!0 = distinct !DICompileUnit(language: DW_LANG_C99, file: !1)",
        "!1 = !DIFile(filename: \"unit.c\", directory: \"/src\")",
        "!2 = !DIFile(filename: \"c,header.h\", directory: \"/headers\")",
        "!3 = distinct !DISubprogram(file: !1)",
        "!4 = distinct !DILexicalBlock(scope: !3, file: !2)",
        "!5 = !DILocation(line: 8, column: 12, scope: !4)",
        "!6 = !DILocation(line: 3, scope: !7)",
        "!7 = distinct !DILexicalBlock(scope: !7, file: !2)",
        "!8 = !DILocation(line: 8, scope: !4, inlinedAt: !5)",
        "!9 = distinct !DISubprogram(file: !1)",
    });
    try std.testing.expectEqual(Location{ .file = 2, .line = 8, .column = 12 }, try index.location(5, 3));
    try std.testing.expectEqualStrings("c,header.h", index.files.values()[1].name);
    try std.testing.expectError(error.InvalidDebugScope, index.location(5, 9));
    try std.testing.expectError(error.InvalidDebugScope, index.location(6, 3));
    try std.testing.expectError(error.UnsupportedInlinedDebugLocation, index.location(8, 3));
}

test "DWARF4 traps keep C source attachments through the IR verifier" {
    const ir = @import("../ir.zig");
    const parser_input =
        \\define void @trap() {
        \\entry:
        \\  unreachable, !dbg !1
        \\}
        \\!1 = !DILocation(line: 19, column: 2, scope: !2)
        \\!2 = distinct !DISubprogram(name: "trap", file: !3, type: !4)
        \\!3 = !DIFile(filename: "trap.c", directory: "/src")
        \\!4 = !DISubroutineType(types: !5)
        \\!5 = !{}
    ;
    var module = try ir.Module.parse(std.testing.allocator, parser_input);
    defer module.deinit();
    try module.verify();
    const term = module.functions.items[0].blocks.items[0].terminator.?;
    try std.testing.expectEqualStrings("!dbg !1", term.@"unreachable".?);
    try std.testing.expectEqual(@as(?u32, 1), try @import("../codegen/x86_64/debug_locations.zig").attachmentId(term.@"unreachable"));
}
