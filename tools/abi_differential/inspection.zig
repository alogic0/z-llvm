//! ELF tool output and linker-map checks for the audited ten compiler-rt functions.
const std = @import("std");
const u = @import("../validation/common.zig");
const Context = u.Context;
const S = []const u8;
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
pub const Row = struct { name: S, alias: S, owner: S };
pub const rows = [_]Row{
    .{ .name = "compiler_rt.__negsi2", .alias = "__negsi2", .owner = "composed_block" },
    .{ .name = "compiler_rt.shift.__ashlsi3", .alias = "__ashlsi3", .owner = "composed_cfg" },
    .{ .name = "compiler_rt.fabs.__fabsh", .alias = "__fabsh", .owner = "composed_block" },
    .{ .name = "compiler_rt.__neghf2", .alias = "__neghf2", .owner = "composed_block" },
    .{ .name = "compiler_rt.mulo.__mulosi4", .alias = "__mulosi4", .owner = "composed_block" },
    .{ .name = "compiler_rt.mulo.__mulodi4", .alias = "__mulodi4", .owner = "composed_cfg" },
    .{ .name = "compiler_rt.__negti2", .alias = "__negti2", .owner = "composed_block" },
    .{ .name = "compiler_rt.shift.__ashlti3", .alias = "__ashlti3", .owner = "composed_cfg" },
    .{ .name = "compiler_rt.fabs.fabs", .alias = "fabs", .owner = "composed_block" },
    .{ .name = "compiler_rt.fmin.fmin", .alias = "fmin", .owner = "composed_cfg" },
};

pub fn fields(c: *Context, line: S) ![]S {
    var out: std.ArrayList(S) = .empty;
    var it = std.mem.tokenizeAny(u8, line, " \t\r");
    while (it.next()) |t| try out.append(c.a, t);
    return out.items;
}

pub fn symbol(c: *Context, listing: S, name: S) ![]S {
    var found: ?[]S = null;
    var lines = std.mem.tokenizeScalar(u8, listing, '\n');
    while (lines.next()) |line| {
        if (!std.mem.endsWith(u8, line, name)) continue;
        const f = try fields(c, line);
        if (f.len != 8 or !eq(f[7], name)) continue;
        if (found != null) return c.fail("duplicate ELF symbol {s}", .{name});
        found = f;
    }
    return found orelse c.fail("missing ELF symbol {s}", .{name});
}

pub fn owners(c: *Context, tsv: S) !void {
    var lines = std.mem.tokenizeScalar(u8, tsv, '\n');
    if (!eq(lines.next() orelse "", "row_identity\tselection_owner")) return error.InvalidOwnersHeader;
    var seen: [rows.len]bool = @splat(false);
    while (lines.next()) |line| {
        var cols = std.mem.splitScalar(u8, line, '\t');
        const name = cols.next().?;
        const owner = cols.next() orelse return error.MissingOwner;
        for (rows, 0..) |row, i| {
            if (!eq(name, row.name)) continue;
            if (seen[i] or !eq(owner, row.owner) or cols.next() != null) return c.fail("invalid owner for {s}: {s}", .{ name, owner });
            seen[i] = true;
            break;
        } else return c.fail("unexpected owner row {s}", .{name});
    }
    if (std.mem.indexOfScalar(bool, &seen, false) != null) return error.MissingOwner;
}

fn textSection(c: *Context, sections: S) !S {
    var lines = std.mem.tokenizeScalar(u8, sections, '\n');
    while (lines.next()) |line| {
        const close = std.mem.indexOfScalar(u8, line, ']') orelse continue;
        const f = try fields(c, line[close + 1 ..]);
        if (f.len < 7 or !eq(f[0], ".text")) continue;
        if (!eq(f[1], "PROGBITS") or !eq(f[6], "AX")) return error.InvalidTextFlags;
        return std.mem.trim(u8, line[0..close], " [");
    }
    return error.MissingTextSection;
}

fn relocations(c: *Context, listing: S, start: u64, size: u64) !S {
    var in_text = false;
    var result: std.ArrayList(S) = .empty;
    var lines = std.mem.tokenizeScalar(u8, listing, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Relocation section ")) {
            in_text = std.mem.startsWith(u8, line, "Relocation section '.rela.text' ");
            continue;
        }
        if (!in_text) continue;
        const f = try fields(c, line);
        if (f.len == 0 or eq(f[0], "Offset")) continue;
        if (f.len < 5) return error.InvalidRelocation;
        const off = try std.fmt.parseInt(u64, f[0], 16);
        if (off < start or off - start >= size) continue;
        if (!std.mem.startsWith(u8, f[4], ".LCPI")) return c.fail("external relocation in audited function: {s}", .{line});
        try result.append(c.a, try c.fmt("{s}:{s}:{s}", .{ f[0], f[2], f[4] }));
    }
    return if (result.items.len == 0) "none" else std.mem.join(c.a, ",", result.items);
}

fn body(c: *Context, dump: S, start: u64, size: u64) !S {
    var bytes: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, dump, '\n');
    while (lines.next()) |line| {
        const f = try fields(c, line);
        if (f.len < 2 or !std.mem.endsWith(u8, f[0], ":")) continue;
        const off = std.fmt.parseInt(u64, f[0][0 .. f[0].len - 1], 16) catch continue;
        if (off < start or off - start >= size) continue;
        // llvm-objdump -dr interleaves relocation records with instructions.
        if (std.mem.startsWith(u8, f[1], "R_")) continue;
        if (off - start != bytes.items.len / 2) return error.DiscontiguousInstructions;
        for (f[1..]) |word| {
            if (word.len == 2 and std.ascii.isHex(word[0]) and std.ascii.isHex(word[1])) {
                try bytes.appendSlice(c.a, word);
            } else {
                if (eq(word, "call") or eq(word, "callq")) return error.CohortRowContainsCall;
                break;
            }
        }
    }
    if (size == 0 or bytes.items.len / 2 != size) return error.IncompleteFunctionBody;
    try bytes.append(c.a, '\n');
    return bytes.items;
}

pub const Tools = struct { nm: S, objdump: S, readelf: S };
pub fn inspect(c: *Context, tools: Tools, object: S, mode: S, kind: S, dir: S, provenance: *std.Io.Writer) !void {
    const nm = try c.capture(&.{ tools.nm, "-S", "--defined-only", object });
    const dump = try c.capture(&.{ tools.objdump, "-dr", object });
    const sections = try c.capture(&.{ tools.readelf, "-SW", object });
    const symbols = try c.capture(&.{ tools.readelf, "-Ws", object });
    const relocs = try c.capture(&.{ tools.readelf, "-r", object });
    for ([_]S{ "nm", "objdump", "sections", "symbols", "relocations" }, [_]S{ nm, dump, sections, symbols, relocs }) |suffix, bytes|
        try c.write(try c.fmt("{s}/{s}.{s}", .{ dir, kind, suffix }), bytes);
    const section = try textSection(c, sections);
    try c.mkdir(try c.join(&.{ dir, "bodies" }));
    for (rows, 0..) |row, i| {
        const r = try symbol(c, symbols, row.name);
        const a = try symbol(c, symbols, row.alias);
        if (!eq(r[3], "FUNC") or !eq(a[3], "FUNC") or !eq(r[6], section) or !eq(a[6], section) or !eq(r[1], a[1]) or !eq(r[2], a[2])) return c.fail("invalid alias {s} for {s}", .{ row.alias, row.name });
        const start = try std.fmt.parseInt(u64, r[1], 16);
        const size = try std.fmt.parseInt(u64, r[2], 10);
        const bytes = try body(c, dump, start, size);
        try c.write(try c.fmt("{s}/bodies/{s}.{d}.bytes", .{ dir, kind, i }), bytes);
        try provenance.print("{s}\t{s}\t{s}\t{s}\t{s}:{s}:{s}\t{s}:{s}:{s}\t.text:SHF_ALLOC|SHF_EXECINSTR\t{s}\t{s}\n", .{ mode, kind, row.name, row.alias, a[3], a[4], a[5], r[6], r[1], r[2], try u.digestBytes(c.a, bytes), try relocations(c, relocs, start, size) });
    }
}

pub fn mapOk(c: *Context, expected: S, supplied: S, map: S) !bool {
    const cwd = std.Io.Dir.cwd();
    if (!eq(try cwd.realPathFileAlloc(c.io, expected, c.a), try cwd.realPathFileAlloc(c.io, supplied, c.a))) return false;
    var start: ?u64 = null;
    var size: u64 = 0;
    var addresses: [rows.len]?u64 = @splat(null);
    var loaded = false;
    var lines = std.mem.tokenizeScalar(u8, map, '\n');
    while (lines.next()) |line| {
        const f = try fields(c, line);
        if (f.len == 2 and eq(f[0], "LOAD") and eq(f[1], supplied)) loaded = true;
        if (f.len == 4 and eq(f[0], ".text") and eq(f[3], supplied)) {
            if (start != null) return false;
            start = try std.fmt.parseInt(u64, f[1], 0);
            size = try std.fmt.parseInt(u64, f[2], 0);
        }
        if (f.len != 2) continue;
        for (rows, 0..) |row, i| if (eq(f[1], row.alias)) {
            if (addresses[i] != null) return false;
            addresses[i] = try std.fmt.parseInt(u64, f[0], 0);
        };
    }
    const first = start orelse return false;
    for (addresses) |a| {
        const address = a orelse return false;
        if (address < first or address - first >= size) return false;
    }
    return loaded;
}
